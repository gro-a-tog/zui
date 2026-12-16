//! The state of one text field: where the caret stands, what is selected, and
//! what an input method is composing.
//!
//! The text belongs to the app, and a field keeps no pointer to it. A command
//! that only moves takes the bytes, a command that changes the text takes the
//! `std.ArrayList(u8)`, and a command that can grow the text takes an
//! allocator as well, as std's unmanaged containers do.
//!
//! An offset is a count of bytes from the start of the text. The caret and
//! the anchor stand on grapheme cluster boundaries, so that a caret is never
//! inside what a reader takes for one character. The app may change the text
//! between two commands, so every command first brings both offsets inside
//! the text and onto boundaries, and every command leaves them there. An
//! offset that a change leaves inside a cluster moves to the end of that
//! cluster.
//!
//! The model has no layout in it. `backward` and `forward` follow the order
//! of the bytes, which is right to left on screen in right-to-left text, and
//! a line is a logical line, which ends at a line terminator and not where a
//! row wraps. A text field that wraps its text, or that takes a click, finds
//! the offset itself and calls `moveTo`.

const Field = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const grapheme = @import("grapheme.zig");
const word = @import("word.zig");

/// Where typed text goes, and the end of the selection that moves.
caret: usize = 0,
/// The end of the selection that stays. Nothing is selected while it equals
/// `caret`.
anchor: usize = 0,
/// The part of the text that an input method is composing. The input method
/// owns it: only `setPreedit` and `clearPreedit` change it, and each replaces
/// or removes it whole.
preedit: ?Range = null,

/// A part of the text, from the offset `start` up to the offset `end`.
pub const Range = struct {
    start: usize,
    end: usize,

    pub fn len(range: Range) usize {
        return range.end - range.start;
    }
};

/// Where a command moves the caret to, or how far it deletes.
pub const Motion = enum {
    /// One grapheme cluster toward the start of the text. This is the left
    /// arrow key in left-to-right text.
    backward,
    /// One grapheme cluster toward the end of the text.
    forward,
    /// To the start of the word before the caret, as `word.previousStart`
    /// finds it.
    word_backward,
    /// To the end of the word after the caret, as `word.nextEnd` finds it.
    word_forward,
    /// To the start of the caret's line: just past the nearest line
    /// terminator before the caret.
    line_start,
    /// To the end of the caret's line: just before the nearest line
    /// terminator after the caret.
    line_end,
    /// To the offset 0.
    text_start,
    /// To the offset past the last byte.
    text_end,
};

/// What a move does to the selection.
pub const Mode = enum {
    /// The anchor follows the caret, so nothing stays selected.
    collapse,
    /// The anchor stays, so the selection reaches from it to the caret.
    extend,
};

/// Returns the selected part of the text, which is empty and at the caret
/// when nothing is selected.
pub fn selection(field: Field, text: []const u8) Range {
    const settled = field.settle(text);
    return .{
        .start = @min(settled.caret, settled.anchor),
        .end = @max(settled.caret, settled.anchor),
    };
}

/// Returns the selected bytes, for a copy. The result is a slice of `text`.
pub fn selected(field: Field, text: []const u8) []const u8 {
    const range = field.selection(text);
    return text[range.start..range.end];
}

/// Moves the caret by `motion`.
///
/// When text is selected, a collapsing move `backward` or `forward` puts the
/// caret at that end of the selection and goes no further. Every other move
/// starts from the caret.
pub fn move(field: *Field, text: []const u8, motion: Motion, mode: Mode) void {
    field.* = field.settle(text);
    const range = field.selection(text);
    field.caret = if (mode == .collapse and range.len() != 0) switch (motion) {
        .backward => range.start,
        .forward => range.end,
        else => field.destination(text, motion),
    } else field.destination(text, motion);
    if (mode == .collapse) field.anchor = field.caret;
}

/// Moves the caret to `offset`, as a click or a move between wrapped rows
/// does. An offset inside a cluster moves to the end of that cluster, and an
/// offset past the text moves to its end.
pub fn moveTo(field: *Field, text: []const u8, offset: usize, mode: Mode) void {
    field.* = field.settle(text);
    field.caret = grapheme.alignForward(text, offset);
    if (mode == .collapse) field.anchor = field.caret;
}

/// Selects the whole text, with the caret at its end.
pub fn selectAll(field: *Field, text: []const u8) void {
    field.* = field.settle(text);
    field.anchor = 0;
    field.caret = text.len;
}

/// Replaces the selection with `bytes`, or inserts them at the caret when
/// nothing is selected, and puts the caret after them. A preedit is cleared
/// first, which is how an input method commits text.
///
/// `bytes` must not be a slice of `text`, because growing the text may move
/// it. They need not be well-formed UTF-8. On an error, the text and the
/// field are as they were.
pub fn insert(field: *Field, gpa: Allocator, text: *std.ArrayList(u8), bytes: []const u8) Allocator.Error!void {
    try text.ensureUnusedCapacity(gpa, bytes.len);
    field.replaceSelection(.kept, text, bytes);
}

/// As `insert`, for a text that holds a secret, such as a password: the
/// bytes the text lets go are zeroed with `std.crypto.secureZero` before
/// they go. Those are the bytes a replacement shorter than the selection
/// leaves past the text's new end, and the whole buffer that the text
/// outgrows. The author zeroes the text itself before it frees it.
pub fn insertSecret(field: *Field, gpa: Allocator, text: *std.ArrayList(u8), bytes: []const u8) Allocator.Error!void {
    try reserveSecret(gpa, text, bytes.len);
    field.replaceSelection(.zeroed, text, bytes);
}

/// Removes the selection, or with nothing selected, the text between the
/// caret and where `motion` would move it. A preedit is cleared first.
/// Returns whether the text changed.
pub fn delete(field: *Field, text: *std.ArrayList(u8), motion: Motion) bool {
    return field.remove(.kept, text, motion);
}

/// As `delete`, for a text that holds a secret: the bytes the deletion
/// leaves past the text's new end are zeroed with `std.crypto.secureZero`.
pub fn deleteSecret(field: *Field, text: *std.ArrayList(u8), motion: Motion) bool {
    return field.remove(.zeroed, text, motion);
}

/// What an edit does with the bytes it takes out of the text.
const Leaving = enum {
    /// They stay where they were, past the text's end, as `std.ArrayList`
    /// leaves them.
    kept,
    /// They are zeroed before the edit returns.
    zeroed,
};

fn replaceSelection(field: *Field, comptime leaving: Leaving, text: *std.ArrayList(u8), bytes: []const u8) void {
    field.dropPreedit(leaving, text);
    const range = field.selection(text.items);
    replace(leaving, text, range.start, range.len(), bytes);
    field.caret = grapheme.alignForward(text.items, range.start + bytes.len);
    field.anchor = field.caret;
}

fn remove(field: *Field, comptime leaving: Leaving, text: *std.ArrayList(u8), motion: Motion) bool {
    const len = text.items.len;
    field.dropPreedit(leaving, text);
    var range = field.selection(text.items);
    if (range.len() == 0) {
        const end = field.destination(text.items, motion);
        range = .{ .start = @min(field.caret, end), .end = @max(field.caret, end) };
    }
    replace(leaving, text, range.start, range.len(), &.{});
    field.caret = grapheme.alignForward(text.items, range.start);
    field.anchor = field.caret;
    return text.items.len != len;
}

/// Replaces `len` bytes of `text` from `start` with `bytes`, which its
/// capacity has room for, as `std.ArrayList.replaceRangeAssumeCapacity`
/// does, and zeroes what that leaves past the text's new end when
/// `leaving` says so.
fn replace(comptime leaving: Leaving, text: *std.ArrayList(u8), start: usize, len: usize, bytes: []const u8) void {
    const before = text.items.len;
    text.replaceRangeAssumeCapacity(start, len, bytes);
    if (leaving == .zeroed and text.items.len < before) std.crypto.secureZero(u8, text.allocatedSlice()[text.items.len..before]);
}

/// Makes room in `text` for `additional` more bytes, by the growth of
/// `std.ArrayList.ensureUnusedCapacity`, and zeroes the buffer it leaves.
/// A resize in place leaves none. Else the text goes to a new buffer, as
/// `std.ArrayList.ensureTotalCapacityPrecise` moves it, but never through
/// `remap`: `std.heap.c_allocator` remaps with `realloc`, which frees the
/// old block as it was.
fn reserveSecret(gpa: Allocator, text: *std.ArrayList(u8), additional: usize) Allocator.Error!void {
    const needed = std.math.add(usize, text.items.len, additional) catch return error.OutOfMemory;
    if (text.capacity >= needed) return;
    const capacity = std.ArrayList(u8).growCapacity(needed);
    const old = text.allocatedSlice();
    if (gpa.resize(old, capacity)) {
        text.capacity = capacity;
        return;
    }
    const new = try gpa.alloc(u8, capacity);
    @memcpy(new[0..text.items.len], text.items);
    std.crypto.secureZero(u8, old);
    // `free` would mark the zeroed bytes undefined, which a safe build
    // writes over them, and a test could no longer see them zeroed.
    if (old.len != 0) gpa.rawFree(old, .of(u8), @returnAddress());
    text.items.ptr = new.ptr;
    text.capacity = new.len;
}

/// Replaces what the input method is composing with `bytes`. The first call
/// starts a composition: it replaces the selection, as `insert` does. Empty
/// `bytes` end the composition, as `clearPreedit` does.
///
/// `cursor` is where the input method puts the caret and the anchor, as
/// offsets into `bytes`: the anchor at `start` and the caret at `end`. Null
/// puts both after the preedit.
///
/// `bytes` must not be a slice of `text`. On an error, the text and the
/// field are as they were.
pub fn setPreedit(
    field: *Field,
    gpa: Allocator,
    text: *std.ArrayList(u8),
    bytes: []const u8,
    cursor: ?Range,
) Allocator.Error!void {
    try text.ensureUnusedCapacity(gpa, bytes.len);
    field.* = field.settle(text.items);
    const replaced = field.preedit orelse field.selection(text.items);
    text.replaceRangeAssumeCapacity(replaced.start, replaced.len(), bytes);
    field.preedit = if (bytes.len == 0) null else .{
        .start = replaced.start,
        .end = replaced.start + bytes.len,
    };
    const offsets: Range = cursor orelse .{ .start = bytes.len, .end = bytes.len };
    field.anchor = grapheme.alignForward(text.items, replaced.start + @min(offsets.start, bytes.len));
    field.caret = grapheme.alignForward(text.items, replaced.start + @min(offsets.end, bytes.len));
}

/// Removes what the input method is composing from the text. A caret or an
/// anchor inside the preedit moves to where it was.
pub fn clearPreedit(field: *Field, text: *std.ArrayList(u8)) void {
    field.dropPreedit(.kept, text);
}

fn dropPreedit(field: *Field, comptime leaving: Leaving, text: *std.ArrayList(u8)) void {
    field.* = field.settle(text.items);
    const removed = field.preedit orelse return;
    field.preedit = null;
    replace(leaving, text, removed.start, removed.len(), &.{});
    for ([_]*usize{ &field.caret, &field.anchor }) |offset| {
        if (offset.* >= removed.end) {
            offset.* -= removed.len();
        } else if (offset.* > removed.start) {
            offset.* = removed.start;
        }
        offset.* = grapheme.alignForward(text.items, offset.*);
    }
}

/// Returns the field as a command must find it. The app may have changed the
/// text since the last command, so the caret and the anchor come inside the
/// text and onto boundaries, and the preedit keeps the part of it that is
/// still inside the text.
fn settle(field: Field, text: []const u8) Field {
    return .{
        .caret = grapheme.alignForward(text, field.caret),
        .anchor = grapheme.alignForward(text, field.anchor),
        .preedit = if (field.preedit) |range| preedit: {
            const end = @min(range.end, text.len);
            break :preedit if (range.start < end) .{ .start = range.start, .end = end } else null;
        } else null,
    };
}

/// Returns where `motion` takes the caret.
fn destination(field: Field, text: []const u8, motion: Motion) usize {
    return switch (motion) {
        .backward => grapheme.previousBoundary(text, field.caret),
        .forward => grapheme.nextBoundary(text, field.caret),
        .word_backward => word.previousStart(text, field.caret),
        .word_forward => word.nextEnd(text, field.caret),
        .line_start => lineStart(text, field.caret),
        .line_end => lineEnd(text, field.caret),
        .text_start => 0,
        .text_end => text.len,
    };
}

/// The characters that end a line: those after which Unicode's line breaking
/// algorithm always starts a new line, so that a line here is a line on
/// screen. A carriage return and a line feed side by side end one line.
const line_terminators = [_][]const u8{ "\n", "\r", "\x0b", "\x0c", "\u{85}", "\u{2028}", "\u{2029}" };

/// The length of the line terminator that `text` starts with, or 0 when it
/// starts with none. A carriage return and a line feed side by side are one
/// terminator of two bytes.
pub fn terminatorLength(text: []const u8) usize {
    if (std.mem.startsWith(u8, text, "\r\n")) return 2;
    for (line_terminators) |terminator| {
        if (std.mem.startsWith(u8, text, terminator)) return terminator.len;
    }
    return 0;
}

/// Every terminator is a control, and a cluster boundary lies on both sides
/// of a control, except between a carriage return and a line feed. A search
/// from a boundary reaches the outer side of that pair first, so the two
/// functions below return boundaries.
fn lineStart(text: []const u8, index: usize) usize {
    var start = index;
    while (start > 0) : (start -= 1) {
        for (line_terminators) |terminator| {
            if (std.mem.endsWith(u8, text[0..start], terminator)) return start;
        }
    }
    return 0;
}

fn lineEnd(text: []const u8, index: usize) usize {
    var end = index;
    while (end < text.len) : (end += 1) {
        for (line_terminators) |terminator| {
            if (std.mem.startsWith(u8, text[end..], terminator)) return end;
        }
    }
    return text.len;
}

/// A field and its text, written as one string for a test. `|` is the caret,
/// `^` is the anchor where it is not at the caret, and `{` and `}` enclose
/// the preedit.
const Fixture = struct {
    field: Field,
    text: std.ArrayList(u8),

    const gpa = std.testing.allocator;

    fn init(marked: []const u8) !Fixture {
        var fixture: Fixture = .{ .field = .{}, .text = .empty };
        errdefer fixture.deinit();
        var caret: ?usize = null;
        var anchor: ?usize = null;
        var preedit_start: ?usize = null;
        for (marked) |byte| {
            const offset = fixture.text.items.len;
            switch (byte) {
                '|' => caret = offset,
                '^' => anchor = offset,
                '{' => preedit_start = offset,
                '}' => fixture.field.preedit = .{ .start = preedit_start.?, .end = offset },
                else => try fixture.text.append(gpa, byte),
            }
        }
        fixture.field.caret = caret.?;
        fixture.field.anchor = anchor orelse caret.?;
        return fixture;
    }

    fn deinit(fixture: *Fixture) void {
        fixture.text.deinit(gpa);
    }

    /// Checks the text and the field against `marked`, and that the field is
    /// as every command must leave it.
    fn expect(fixture: Fixture, marked: []const u8) !void {
        const field = fixture.field;
        try expectSettled(field, fixture.text.items);
        var actual: std.ArrayList(u8) = .empty;
        defer actual.deinit(gpa);
        for (0..fixture.text.items.len + 1) |offset| {
            if (field.preedit) |range| {
                if (range.start == offset) try actual.append(gpa, '{');
            }
            if (field.anchor == offset and field.anchor != field.caret) try actual.append(gpa, '^');
            if (field.caret == offset) try actual.append(gpa, '|');
            if (field.preedit) |range| {
                if (range.end == offset) try actual.append(gpa, '}');
            }
            if (offset < fixture.text.items.len) try actual.append(gpa, fixture.text.items[offset]);
        }
        try std.testing.expectEqualStrings(marked, actual.items);
    }
};

fn expectMove(before: []const u8, motion: Motion, mode: Mode, after: []const u8) !void {
    var fixture: Fixture = try .init(before);
    defer fixture.deinit();
    fixture.field.move(fixture.text.items, motion, mode);
    try fixture.expect(after);
}

fn expectMoveTo(before: []const u8, offset: usize, mode: Mode, after: []const u8) !void {
    var fixture: Fixture = try .init(before);
    defer fixture.deinit();
    fixture.field.moveTo(fixture.text.items, offset, mode);
    try fixture.expect(after);
}

fn expectInsert(before: []const u8, bytes: []const u8, after: []const u8) !void {
    var fixture: Fixture = try .init(before);
    defer fixture.deinit();
    try fixture.field.insert(Fixture.gpa, &fixture.text, bytes);
    try fixture.expect(after);
}

/// Also checks that `delete` reports a change exactly when it made one.
fn expectDelete(before: []const u8, motion: Motion, after: []const u8) !void {
    var fixture: Fixture = try .init(before);
    defer fixture.deinit();
    const len = fixture.text.items.len;
    const changed = fixture.field.delete(&fixture.text, motion);
    try fixture.expect(after);
    try std.testing.expectEqual(fixture.text.items.len != len, changed);
}

fn expectSetPreedit(before: []const u8, bytes: []const u8, cursor: ?Range, after: []const u8) !void {
    var fixture: Fixture = try .init(before);
    defer fixture.deinit();
    try fixture.field.setPreedit(Fixture.gpa, &fixture.text, bytes, cursor);
    try fixture.expect(after);
}

fn expectClearPreedit(before: []const u8, after: []const u8) !void {
    var fixture: Fixture = try .init(before);
    defer fixture.deinit();
    fixture.field.clearPreedit(&fixture.text);
    try fixture.expect(after);
}

fn expectSelected(marked: []const u8, bytes: []const u8) !void {
    var fixture: Fixture = try .init(marked);
    defer fixture.deinit();
    try std.testing.expectEqualStrings(bytes, fixture.field.selected(fixture.text.items));
}

// The emoji in these tests: a waving hand with a skin tone, which is two code
// points, and a family of three joined by zero width joiners, which is five.
const wave = "👋🏽";
const family = "👩‍👩‍👧";
// An `e` with an acute accent and a dot below, as three code points.
const accented = "e\u{301}\u{323}";

test "move by cluster" {
    try expectMove("a|bc", .forward, .collapse, "ab|c");
    try expectMove("a|bc", .backward, .collapse, "|abc");
    try expectMove("|abc", .backward, .collapse, "|abc");
    try expectMove("abc|", .forward, .collapse, "abc|");
    try expectMove("|", .forward, .collapse, "|");
    try expectMove("|", .backward, .collapse, "|");

    try expectMove("|" ++ accented ++ "x", .forward, .collapse, accented ++ "|x");
    try expectMove(accented ++ "|x", .backward, .collapse, "|" ++ accented ++ "x");
    try expectMove("a|" ++ wave ++ "b", .forward, .collapse, "a" ++ wave ++ "|b");
    try expectMove("a" ++ wave ++ "|b", .backward, .collapse, "a|" ++ wave ++ "b");
    try expectMove("|" ++ family, .forward, .collapse, family ++ "|");
    try expectMove(family ++ "|", .backward, .collapse, "|" ++ family);
    try expectMove("a|\r\nb", .forward, .collapse, "a\r\n|b");
    try expectMove("a\r\n|b", .backward, .collapse, "a|\r\nb");
}

test "a collapsing move by cluster stops at the end of the selection" {
    try expectMove("a^bc|d", .backward, .collapse, "a|bcd");
    try expectMove("a^bc|d", .forward, .collapse, "abc|d");
    try expectMove("a|bc^d", .backward, .collapse, "a|bcd");
    try expectMove("a|bc^d", .forward, .collapse, "abc|d");
    try expectMove("^" ++ wave ++ "|", .backward, .collapse, "|" ++ wave);
    try expectMove("^" ++ accented ++ "|", .forward, .collapse, accented ++ "|");
}

test "an extending move keeps the anchor" {
    try expectMove("a|bc", .forward, .extend, "a^b|c");
    try expectMove("a^b|c", .forward, .extend, "a^bc|");
    try expectMove("a^bc|", .forward, .extend, "a^bc|");
    try expectMove("a^b|c", .backward, .extend, "a|bc");
    try expectMove("ab|c", .backward, .extend, "a|b^c");
    try expectMove("a|b^c", .backward, .extend, "|ab^c");
    try expectMove("|ab^c", .backward, .extend, "|ab^c");
    try expectMove("|" ++ accented ++ wave, .forward, .extend, "^" ++ accented ++ "|" ++ wave);
    try expectMove("^" ++ accented ++ "|" ++ wave, .forward, .extend, "^" ++ accented ++ wave ++ "|");
    try expectMove(wave ++ family ++ "|", .backward, .extend, wave ++ "|" ++ family ++ "^");
}

test "move by word" {
    try expectMove("|hello world", .word_forward, .collapse, "hello| world");
    try expectMove("hello| world", .word_forward, .collapse, "hello world|");
    try expectMove("hello world|", .word_forward, .collapse, "hello world|");
    try expectMove("hello world|", .word_backward, .collapse, "hello |world");
    try expectMove("hello |world", .word_backward, .collapse, "|hello world");
    try expectMove("|hello world", .word_backward, .collapse, "|hello world");
    try expectMove("he|llo world", .word_forward, .extend, "he^llo| world");
    try expectMove("hello wo|rld", .word_backward, .extend, "hello |wo^rld");
    // A move by word starts from the caret, selection or none.
    try expectMove("he^llo| world", .word_forward, .collapse, "hello world|");
    try expectMove("hello ^wor|ld", .word_backward, .collapse, "hello |world");

    try expectMove("|caf" ++ accented ++ " " ++ wave, .word_forward, .collapse, "caf" ++ accented ++ "| " ++ wave);
    try expectMove("caf" ++ accented ++ "| " ++ wave, .word_forward, .collapse, "caf" ++ accented ++ " " ++ wave ++ "|");
    try expectMove("hi " ++ family ++ wave ++ "|", .word_backward, .collapse, "hi |" ++ family ++ wave);
}

test "move to the start and the end of the line" {
    try expectMove("one\ntw|o\nthree", .line_start, .collapse, "one\n|two\nthree");
    try expectMove("one\ntw|o\nthree", .line_end, .collapse, "one\ntwo|\nthree");
    try expectMove("one\n|two\nthree", .line_start, .collapse, "one\n|two\nthree");
    try expectMove("one\ntwo|\nthree", .line_end, .collapse, "one\ntwo|\nthree");
    try expectMove("o|ne\ntwo", .line_start, .collapse, "|one\ntwo");
    try expectMove("one\nt|wo", .line_end, .collapse, "one\ntwo|");
    try expectMove("one\ntw|o\nthree", .line_start, .extend, "one\n|tw^o\nthree");
    try expectMove("one\ntw|o\nthree", .line_end, .extend, "one\ntw^o|\nthree");
    // A carriage return and a line feed end one line between them.
    try expectMove("one\r\ntw|o\r\nthree", .line_start, .collapse, "one\r\n|two\r\nthree");
    try expectMove("one\r\ntw|o\r\nthree", .line_end, .collapse, "one\r\ntwo|\r\nthree");
    // So does each character that always breaks a line on screen.
    for ([_][]const u8{ "\r", "\x0b", "\x0c", "\u{85}", "\u{2028}", "\u{2029}" }) |terminator| {
        var buffer: [32]u8 = undefined;
        const before = try std.mem.print(&buffer, "a{s}b|c{s}d", .{ terminator, terminator });
        var start_buffer: [32]u8 = undefined;
        try expectMove(before, .line_start, .collapse, try std.mem.print(&start_buffer, "a{s}|bc{s}d", .{ terminator, terminator }));
        var end_buffer: [32]u8 = undefined;
        try expectMove(before, .line_end, .collapse, try std.mem.print(&end_buffer, "a{s}bc|{s}d", .{ terminator, terminator }));
    }
    // A move to an end of the line starts from the caret, selection or none.
    try expectMove("o^ne\ntw|o", .line_start, .collapse, "one\n|two");
    try expectMove("o|ne\ntw^o", .line_end, .collapse, "one|\ntwo");
    try expectMove(wave ++ "|" ++ accented, .line_start, .collapse, "|" ++ wave ++ accented);
    try expectMove(wave ++ "|" ++ accented, .line_end, .collapse, wave ++ accented ++ "|");
}

test "move to the start and the end of the text" {
    try expectMove("one\ntw|o\nthree", .text_start, .collapse, "|one\ntwo\nthree");
    try expectMove("one\ntw|o\nthree", .text_end, .collapse, "one\ntwo\nthree|");
    try expectMove("one\ntw|o\nthree", .text_start, .extend, "|one\ntw^o\nthree");
    try expectMove("one\ntw|o\nthree", .text_end, .extend, "one\ntw^o\nthree|");
    try expectMove("on^e\ntw|o", .text_start, .collapse, "|one\ntwo");
    try expectMove("|abc", .text_start, .collapse, "|abc");
    try expectMove("abc|", .text_end, .collapse, "abc|");
    try expectMove(wave ++ "|" ++ accented ++ family, .text_end, .extend, wave ++ "^" ++ accented ++ family ++ "|");
    try expectMove(wave ++ accented ++ "|" ++ family, .text_start, .collapse, "|" ++ wave ++ accented ++ family);
    try expectMove("|", .text_end, .collapse, "|");
}

test moveTo {
    try expectMoveTo("|abc", 2, .collapse, "ab|c");
    try expectMoveTo("a|bc", 3, .extend, "a^bc|");
    try expectMoveTo("ab|c", 0, .extend, "|ab^c");
    try expectMoveTo("a^b|c", 0, .collapse, "|abc");
    try expectMoveTo("|abc", 99, .collapse, "abc|");
    // An offset inside a cluster moves to the cluster's end.
    try expectMoveTo("|" ++ accented ++ "x", 1, .collapse, accented ++ "|x");
    try expectMoveTo("|" ++ accented ++ "x", 4, .collapse, accented ++ "|x");
    try expectMoveTo("|a" ++ wave ++ "b", 3, .collapse, "a" ++ wave ++ "|b");
    try expectMoveTo("|" ++ family, 6, .extend, "^" ++ family ++ "|");
}

test selectAll {
    var fixture: Fixture = try .init("a|b" ++ wave);
    defer fixture.deinit();
    fixture.field.selectAll(fixture.text.items);
    try fixture.expect("^ab" ++ wave ++ "|");
    try std.testing.expectEqualStrings("ab" ++ wave, fixture.field.selected(fixture.text.items));

    var empty: Fixture = try .init("|");
    defer empty.deinit();
    empty.field.selectAll(empty.text.items);
    try empty.expect("|");
    try std.testing.expectEqualStrings("", empty.field.selected(empty.text.items));
}

test selected {
    try expectSelected("a|bcd", "");
    try expectSelected("a^bc|d", "bc");
    try expectSelected("a|bc^d", "bc");
    try expectSelected("^abcd|", "abcd");
    try expectSelected("a^" ++ accented ++ wave ++ "|b", accented ++ wave);
    try expectSelected("|", "");
}

test insert {
    try expectInsert("|", "hi", "hi|");
    try expectInsert("|abc", "X", "X|abc");
    try expectInsert("ab|c", "X", "abX|c");
    try expectInsert("abc|", "XY", "abcXY|");
    try expectInsert("ab|c", "", "ab|c");
    try expectInsert("a|b", wave, "a" ++ wave ++ "|b");
    try expectInsert("a|b", family, "a" ++ family ++ "|b");
    try expectInsert(family ++ "|" ++ wave, accented, family ++ accented ++ "|" ++ wave);
    // Bytes that are no UTF-8 go in as they are.
    try expectInsert("a|b", "\xff\xe2", "a\xff\xe2|b");
}

test "insert replaces the selection" {
    try expectInsert("a^bc|d", "X", "aX|d");
    try expectInsert("a|bc^d", "X", "aX|d");
    try expectInsert("a^bc|d", "", "a|d");
    try expectInsert("^abcd|", "X", "X|");
    try expectInsert("^" ++ accented ++ "|" ++ wave, "e", "e|" ++ wave);
    try expectInsert("a^" ++ wave ++ family ++ "|", wave, "a" ++ wave ++ "|");
}

test "insert leaves the caret after the cluster that the text joined" {
    // A combining mark joins the letter before the caret.
    try expectInsert("e|x", "\u{301}", "e\u{301}|x");
    // A skin tone joins the emoji before the caret.
    try expectInsert("👋|", "🏽", wave ++ "|");
    // A letter joins the combining mark after the caret, and the caret
    // cannot stay between the two.
    try expectInsert("|\u{301}x", "e", "e\u{301}|x");
    try expectInsert("a|\nb", "\r", "a\r\n|b");
}

test "an insert that cannot grow the text changes nothing" {
    var fixture: Fixture = try .init("a^b|c");
    defer fixture.deinit();
    fixture.text.shrinkAndFree(Fixture.gpa, fixture.text.items.len);
    var failing: std.testing.FailingAllocator = .init(Fixture.gpa, .{ .fail_index = 0, .resize_fail_index = 0 });
    const gpa = failing.allocator();
    try std.testing.expectError(error.OutOfMemory, fixture.field.insert(gpa, &fixture.text, "more than fits"));
    try fixture.expect("a^b|c");
    try std.testing.expectError(error.OutOfMemory, fixture.field.setPreedit(gpa, &fixture.text, "more than fits", null));
    try fixture.expect("a^b|c");
}

test "delete by cluster" {
    try expectDelete("ab|c", .backward, "a|c");
    try expectDelete("ab|c", .forward, "ab|");
    try expectDelete("|abc", .backward, "|abc");
    try expectDelete("abc|", .forward, "abc|");
    try expectDelete("abc|", .backward, "ab|");
    try expectDelete("|abc", .forward, "|bc");
    try expectDelete("|", .backward, "|");
    try expectDelete("|", .forward, "|");

    try expectDelete("a" ++ accented ++ "|x", .backward, "a|x");
    try expectDelete("a|" ++ accented ++ "x", .forward, "a|x");
    try expectDelete("a" ++ wave ++ "|b", .backward, "a|b");
    try expectDelete("a|" ++ wave ++ "b", .forward, "a|b");
    try expectDelete(family ++ "|", .backward, "|");
    try expectDelete("|" ++ family, .forward, "|");
    try expectDelete("a\r\n|b", .backward, "a|b");
}

test "delete removes the selection, whatever the motion" {
    for (std.enums.values(Motion)) |motion| {
        try expectDelete("a^bc|d", motion, "a|d");
        try expectDelete("a|bc^d", motion, "a|d");
        try expectDelete("^abcd|", motion, "|");
        try expectDelete("x^" ++ accented ++ wave ++ "|" ++ family, motion, "x|" ++ family);
    }
}

test "delete by word" {
    try expectDelete("hello world|", .word_backward, "hello |");
    try expectDelete("hello |world", .word_backward, "|world");
    try expectDelete("|hello world", .word_backward, "|hello world");
    try expectDelete("|hello world", .word_forward, "| world");
    try expectDelete("hello| world", .word_forward, "hello|");
    try expectDelete("hello world|", .word_forward, "hello world|");
    try expectDelete("wo|rd", .word_backward, "|rd");
    try expectDelete("wo|rd", .word_forward, "wo|");
    try expectDelete("caf" ++ accented ++ " " ++ wave ++ family ++ "|", .word_backward, "caf" ++ accented ++ " |");
    try expectDelete("|caf" ++ accented ++ " " ++ wave, .word_forward, "| " ++ wave);
}

test "delete to the start and the end of the line" {
    try expectDelete("one\ntw|o\nthree", .line_start, "one\n|o\nthree");
    try expectDelete("one\ntw|o\nthree", .line_end, "one\ntw|\nthree");
    try expectDelete("one\n|two", .line_start, "one\n|two");
    try expectDelete("one|\ntwo", .line_end, "one|\ntwo");
    try expectDelete("on|e", .line_start, "|e");
    try expectDelete("on|e", .line_end, "on|");
    try expectDelete(wave ++ accented ++ "|" ++ family, .line_start, "|" ++ family);
    try expectDelete(wave ++ accented ++ "|" ++ family, .line_end, wave ++ accented ++ "|");
}

test "delete to the start and the end of the text" {
    try expectDelete("one\ntw|o\nthree", .text_start, "|o\nthree");
    try expectDelete("one\ntw|o\nthree", .text_end, "one\ntw|");
    try expectDelete("|abc", .text_start, "|abc");
    try expectDelete("abc|", .text_end, "abc|");
}

test "delete leaves the caret after a cluster that the two sides formed" {
    // With the `x` gone, the carriage return and the line feed are one
    // cluster, and the caret cannot stay between them.
    try expectDelete("a\r^x|\nb", .backward, "a\r\n|b");
    // A woman and a joiner, then a girl: without the `x` they are a family.
    try expectDelete("👩\u{200d}x|👧", .backward, "👩\u{200d}👧|");
}

test "a preedit is set and cleared whole" {
    try expectSetPreedit("ab|c", "ni", null, "ab{ni|}c");
    try expectSetPreedit("ab{ni|}c", "nih", null, "ab{nih|}c");
    try expectSetPreedit("ab{nih|}c", "日", null, "ab{日|}c");
    try expectSetPreedit("|", wave, null, "{" ++ wave ++ "|}");
    try expectSetPreedit("abc|", family, null, "abc{" ++ family ++ "|}");
    try expectClearPreedit("ab{ni|}c", "ab|c");
    try expectClearPreedit("{" ++ wave ++ "|}", "|");
    try expectClearPreedit("ab|c", "ab|c");
    // Empty bytes end the composition.
    try expectSetPreedit("ab{ni|}c", "", null, "ab|c");
    try expectSetPreedit("ab|c", "", null, "ab|c");
}

test "a preedit starts in place of the selection" {
    try expectSetPreedit("a^bc|d", "x", null, "a{x|}d");
    try expectSetPreedit("a|bc^d", "x", null, "a{x|}d");
    try expectSetPreedit("^" ++ accented ++ wave ++ "|", "x", null, "{x|}");
}

test "the input method places the caret in the preedit" {
    try expectSetPreedit("ab|c", "nihon", .{ .start = 2, .end = 2 }, "ab{ni|hon}c");
    try expectSetPreedit("ab|c", "nihon", .{ .start = 0, .end = 5 }, "ab{^nihon|}c");
    try expectSetPreedit("ab|c", "nihon", .{ .start = 0, .end = 0 }, "ab{|nihon}c");
    // Offsets past the preedit stop at its end, and an offset inside a
    // cluster moves to the cluster's end.
    try expectSetPreedit("ab|c", "ni", .{ .start = 7, .end = 9 }, "ab{ni|}c");
    try expectSetPreedit("|", accented ++ "x", .{ .start = 1, .end = 1 }, "{" ++ accented ++ "|x}");
}

test "clearing a preedit keeps the caret and the anchor where they were" {
    try expectClearPreedit("a|b{ni}c", "a|bc");
    try expectClearPreedit("ab{ni}c|", "abc|");
    try expectClearPreedit("ab{n|i}c", "ab|c");
    try expectClearPreedit("^ab{ni}c|", "^abc|");
    try expectClearPreedit("a^b{n|i}c", "a^b|c");
    try expectClearPreedit("ab{n^i}cd|", "ab^cd|");
}

test "a move leaves the preedit alone" {
    try expectMove("ab{ni|}c", .backward, .collapse, "ab{n|i}c");
    try expectMove("ab{ni|}c", .text_start, .extend, "|ab{ni^}c");
    try expectMoveTo("ab{ni|}c", 0, .collapse, "|ab{ni}c");
    // The next preedit still replaces the last one, wherever the caret went.
    try expectSetPreedit("|ab{ni}c", "nu", null, "ab{nu|}c");
}

test "a command that changes the text clears the preedit first" {
    // An input method commits by inserting, and the preedit gives way.
    try expectInsert("ab{ni|}c", "日", "ab日|c");
    try expectInsert("ab{ni|}c", "", "ab|c");
    try expectDelete("ab{ni|}c", .backward, "a|c");
    try expectDelete("ab{ni|}c", .forward, "ab|");
    try expectDelete("|ab{ni}c", .backward, "|abc");
}

test "a field that the text changed under comes back inside it" {
    const text = "a" ++ accented;
    // The caret is past the text and the anchor is inside a cluster, as when
    // the app has replaced the text.
    const stale: Field = .{ .caret = 99, .anchor = 2, .preedit = .{ .start = 3, .end = 99 } };
    try std.testing.expectEqual(Range{ .start = text.len, .end = text.len }, stale.selection(text));
    try std.testing.expectEqualStrings("", stale.selected(text));

    var field = stale;
    field.move(text, .backward, .extend);
    try std.testing.expectEqual(1, field.caret);
    try std.testing.expectEqual(text.len, field.anchor);
    try std.testing.expectEqual(Range{ .start = 3, .end = text.len }, field.preedit.?);

    // A preedit that lies past the text is gone.
    field = .{ .caret = 0, .anchor = 0, .preedit = .{ .start = 50, .end = 60 } };
    field.selectAll(text);
    try std.testing.expectEqual(null, field.preedit);
}

/// Text for the random tests: at least one piece for each kind of code point
/// that the cluster rules tell apart, line terminators, word and punctuation
/// characters, and bytes that are ill-formed alone.
const mixed_pieces = [_][]const u8{
    "a",       "b",        " ",        ".",        "_",        "\n",        "\r",        "\u{2028}",
    "\x00",    "\u{301}",  "\u{323}",  "\u{200d}", "\u{fe0f}", "\u{1f1e6}", "\u{1f1e7}", "\u{600}",
    "\u{903}", "\u{1100}", "\u{1161}", "\u{11a8}", "\u{ac00}", "\u{1f44b}", "\u{1f3fd}", "\u{1f469}",
    "\u{915}", "\u{94d}",  "\u{1cf5}", "\xe2",     "\x82",     "\xf0",      "\xff",
    "語",
};

/// Text in which no two pieces join into one cluster.
const plain_pieces = [_][]const u8{ "a", "b", "Z", "7", " ", ".", "_", "\n", "\t", "é", "語", "€" };

fn appendPieces(gpa: Allocator, random: std.Random, pieces: []const []const u8, text: *std.ArrayList(u8), count: usize) !void {
    for (0..count) |_| try text.appendSlice(gpa, pieces[random.uintLessThan(usize, pieces.len)]);
}

fn expectSettled(field: Field, text: []const u8) !void {
    try std.testing.expect(grapheme.isBoundary(text, field.caret));
    try std.testing.expect(grapheme.isBoundary(text, field.anchor));
    if (field.preedit) |range| {
        try std.testing.expect(range.start < range.end);
        try std.testing.expect(range.end <= text.len);
    }
}

test "random commands leave the caret and the anchor on boundaries inside the text" {
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(std.testing.random_seed);
    const random = prng.random();

    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);

    for (0..400) |_| {
        text.clearRetainingCapacity();
        try appendPieces(gpa, random, &mixed_pieces, &text, random.uintAtMost(usize, 12));
        // The field starts anywhere, also off a boundary and past the text.
        var field: Field = .{
            .caret = random.uintAtMost(usize, text.items.len + 2),
            .anchor = random.uintAtMost(usize, text.items.len + 2),
        };
        for (0..60) |_| {
            bytes.clearRetainingCapacity();
            try appendPieces(gpa, random, &mixed_pieces, &bytes, random.uintAtMost(usize, 3));
            errdefer std.debug.print("failed on the text {x} with {any}\n", .{ text.items, field });
            switch (random.uintLessThan(u8, 8)) {
                0 => field.move(text.items, random.enumValue(Motion), random.enumValue(Mode)),
                1 => field.moveTo(text.items, random.uintAtMost(usize, text.items.len + 2), random.enumValue(Mode)),
                2 => field.selectAll(text.items),
                3 => try field.insert(gpa, &text, bytes.items),
                4 => _ = field.delete(&text, random.enumValue(Motion)),
                5 => try field.setPreedit(gpa, &text, bytes.items, if (random.boolean()) null else .{
                    .start = random.uintAtMost(usize, bytes.items.len + 1),
                    .end = random.uintAtMost(usize, bytes.items.len + 1),
                }),
                6 => field.clearPreedit(&text),
                else => {
                    // The app changes the text and does not tell the field,
                    // whose offsets may now be anywhere. A query still
                    // answers from inside the text, and the next command
                    // brings the field back.
                    if (random.boolean()) {
                        text.shrinkRetainingCapacity(random.uintAtMost(usize, text.items.len));
                    } else {
                        try text.insertSlice(gpa, random.uintAtMost(usize, text.items.len), bytes.items);
                    }
                    const range = field.selection(text.items);
                    try std.testing.expect(grapheme.isBoundary(text.items, range.start));
                    try std.testing.expect(grapheme.isBoundary(text.items, range.end));
                    try std.testing.expectEqual(range.len(), field.selected(text.items).len);
                    continue;
                },
            }
            try expectSettled(field, text.items);
        }
    }
}

test "deleting backward after an insert restores the text" {
    const gpa = std.testing.allocator;
    var prng: std.Random.DefaultPrng = .init(std.testing.random_seed);
    const random = prng.random();

    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    var original: std.ArrayList(u8) = .empty;
    defer original.deinit(gpa);
    var inserted: std.ArrayList(u8) = .empty;
    defer inserted.deinit(gpa);

    // Deleting backward takes whole clusters, so inserted text that joins a
    // cluster with its neighbors cannot come out alone, and a trial in which
    // that happens proves nothing. Plain text never joins, so there every
    // trial must restore the text.
    const alphabets = [_]struct { pieces: []const []const u8, joins: bool }{
        .{ .pieces = &plain_pieces, .joins = false },
        .{ .pieces = &mixed_pieces, .joins = true },
    };
    for (alphabets) |alphabet| {
        var restored: usize = 0;
        trials: for (0..1000) |_| {
            text.clearRetainingCapacity();
            try appendPieces(gpa, random, alphabet.pieces, &text, random.uintAtMost(usize, 12));
            original.clearRetainingCapacity();
            try original.appendSlice(gpa, text.items);
            inserted.clearRetainingCapacity();
            try appendPieces(gpa, random, alphabet.pieces, &inserted, random.intRangeAtMost(usize, 1, 6));

            var field: Field = .{};
            field.moveTo(text.items, random.uintAtMost(usize, text.items.len), .collapse);
            const start = field.caret;
            errdefer std.debug.print("failed on inserting {x} at {d} of {x}\n", .{ inserted.items, start, original.items });

            try field.insert(gpa, &text, inserted.items);
            var joined = field.caret != start + inserted.items.len or !grapheme.isBoundary(text.items, start);
            while (!joined and field.caret > start) {
                const expected = grapheme.previousBoundary(text.items, field.caret);
                try std.testing.expect(field.delete(&text, .backward));
                joined = field.caret != expected;
            }
            if (joined) {
                try std.testing.expect(alphabet.joins);
                continue :trials;
            }
            try std.testing.expectEqual(start, field.caret);
            try std.testing.expectEqualStrings(original.items, text.items);
            restored += 1;
        }
        // The mixed alphabet joins in about three trials of ten, so half of
        // them running to the end is a floor that only a fault goes under.
        try std.testing.expect(restored >= 500);
    }
}

test "a secret edit zeroes the bytes it leaves past the text's end, and the buffer the text outgrows" {
    // The buffer the allocator hands out stays readable after a free, so the
    // test sees what a freed block held.
    var backing: [2048]u8 = @splat(0xff);
    var fixed: std.heap.FixedBufferAllocator = .init(&backing);
    const gpa = fixed.allocator();
    var text: std.ArrayList(u8) = .empty;
    var field: Field = .{};

    try field.insertSecret(gpa, &text, "correct horse");
    const first = text.allocatedSlice();
    // A block after the text keeps it from growing in place.
    _ = try gpa.alloc(u8, 1);
    // More than the room the first edit made.
    const more: [256]u8 = @splat('x');
    try field.insertSecret(gpa, &text, more[0..first.len]);
    try std.testing.expect(text.items.ptr != first.ptr);
    try std.testing.expectEqualStrings("correct horsexx", text.items[0..15]);
    try std.testing.expect(std.mem.allEqual(u8, first, 0));

    // A deletion and a shorter replacement leave nothing past the end.
    const before = text.items.len;
    field.move(text.items, .backward, .collapse);
    try std.testing.expect(field.deleteSecret(&text, .word_backward));
    field.selectAll(text.items);
    try field.insertSecret(gpa, &text, "pw");
    try std.testing.expectEqualStrings("pw", text.items);
    try std.testing.expect(std.mem.allEqual(u8, text.allocatedSlice()[text.items.len..before], 0));
}
