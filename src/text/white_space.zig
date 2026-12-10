//! The white space processing of css-text-3 §4.1.1, as css-text-4's
//! `white-space-collapse` asks for it: the bytes a text shows once its
//! collapsible spaces, tabs and segment breaks are processed, which it is
//! shaped and broken as.
//!
//! Spaces, tabs and segment breaks are ASCII, so the processing reads and
//! writes bytes, and every other byte is copied as it is. A segment break
//! is a line feed, a carriage return, or the two together, which count as
//! one.
//!
//! Modelled on `std.mem.collapseRepeatsLen` in std/mem.zig, one pass that
//! writes each byte it keeps once, here into the caller's list, as
//! `transform.append` writes a transformed text.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Collapse = @import("wrapping.zig").Collapse;

/// What the bytes before carry into the next: whether the last byte shown
/// was a collapsible space, or nothing was shown yet on the line, where a
/// collapsible space goes.
pub const State = struct {
    is_after_space: bool = true,
};

/// Appends to `out` what `bytes` shows under `collapse`, after what
/// `state` says of the bytes before, and leaves in `state` what they carry
/// into the next. What it appends is no longer than `bytes`.
pub fn append(gpa: Allocator, out: *std.ArrayList(u8), bytes: []const u8, collapse: Collapse, state: *State) Allocator.Error!void {
    try out.ensureUnusedCapacity(gpa, bytes.len);
    var at: usize = 0;
    while (at < bytes.len) {
        if (!isWhite(bytes[at])) {
            const end = std.mem.findAnyPos(u8, bytes, at, white) orelse bytes.len;
            out.appendSliceAssumeCapacity(bytes[at..end]);
            state.is_after_space = false;
            at = end;
            continue;
        }
        const end = std.mem.findNonePos(u8, bytes, at, white) orelse bytes.len;
        appendRun(out, bytes[at..end], collapse, state);
        at = end;
    }
}

/// Removes the collapsible space that `out` ends in, past byte `from`, as
/// a line's end removes one (css-text-3 §4.1.2).
pub fn trimEnd(out: *std.ArrayList(u8), from: usize, collapse: Collapse) void {
    if (!collapse.isCollapsing()) return;
    if (out.items.len > from and out.items[out.items.len - 1] == ' ') out.items.len -= 1;
}

/// The bytes that the run of white space `run` shows.
fn appendRun(out: *std.ArrayList(u8), run: []const u8, collapse: Collapse, state: *State) void {
    switch (collapse) {
        .preserve, .break_spaces => {
            out.appendSliceAssumeCapacity(run);
            state.is_after_space = false;
        },
        .collapse => if (!state.is_after_space) {
            out.appendAssumeCapacity(' ');
            state.is_after_space = true;
        },
        .preserve_breaks => {
            const breaks = segmentBreaks(run);
            if (breaks != 0) {
                out.appendNTimesAssumeCapacity('\n', breaks);
                state.is_after_space = true;
            } else if (!state.is_after_space) {
                out.appendAssumeCapacity(' ');
                state.is_after_space = true;
            }
        },
        .preserve_spaces => {
            for (run, 0..) |byte, i| {
                if (byte == '\r' and i + 1 < run.len and run[i + 1] == '\n') continue;
                out.appendAssumeCapacity(if (byte == '\n' or byte == '\r') ' ' else byte);
            }
            state.is_after_space = false;
        },
    }
}

/// How many segment breaks `run` holds, with a carriage return and the line
/// feed after it counted once.
fn segmentBreaks(run: []const u8) usize {
    var count: usize = 0;
    for (run, 0..) |byte, i| {
        if (byte == '\n') count += 1;
        if (byte == '\r' and (i + 1 >= run.len or run[i + 1] != '\n')) count += 1;
    }
    return count;
}

/// The offset in what `bytes` shows under `collapse` of byte `offset` of
/// `bytes`, as `append` from the start of a line shows them. A byte inside
/// a run of white space that shows as less maps to where what the run
/// shows ends, or to the byte it shows as.
pub fn shownOffset(bytes: []const u8, collapse: Collapse, offset: usize) usize {
    var shown: usize = 0;
    var state: State = .{};
    var at: usize = 0;
    while (at < bytes.len and at < offset) {
        const is_white = isWhite(bytes[at]);
        const end = if (is_white) std.mem.findNonePos(u8, bytes, at, white) orelse bytes.len else std.mem.findAnyPos(u8, bytes, at, white) orelse bytes.len;
        const len = if (is_white) runLength(bytes[at..end], collapse, &state) else end - at;
        if (!is_white) state.is_after_space = false;
        if (offset < end) return shown + @min(offset - at, len);
        shown += len;
        at = end;
    }
    return shown;
}

/// The byte of `bytes` that offset `shown` of what they show under
/// `collapse` comes from, as `shownOffset` maps them.
pub fn sourceOffset(bytes: []const u8, collapse: Collapse, shown: usize) usize {
    var at_shown: usize = 0;
    var state: State = .{};
    var at: usize = 0;
    while (at < bytes.len) {
        const is_white = isWhite(bytes[at]);
        const end = if (is_white) std.mem.findNonePos(u8, bytes, at, white) orelse bytes.len else std.mem.findAnyPos(u8, bytes, at, white) orelse bytes.len;
        const len = if (is_white) runLength(bytes[at..end], collapse, &state) else end - at;
        if (!is_white) state.is_after_space = false;
        if (shown < at_shown + len) return at + (shown - at_shown);
        at_shown += len;
        at = end;
    }
    return bytes.len;
}

/// How many bytes the run of white space `run` shows as.
fn runLength(run: []const u8, collapse: Collapse, state: *State) usize {
    var buffer: [256]u8 = undefined;
    var list: std.ArrayList(u8) = .initBuffer(&buffer);
    if (run.len <= buffer.len) {
        appendRun(&list, run, collapse, state);
        return list.items.len;
    }
    // A run longer than the buffer is counted as it stands, which is
    // exact where white space stays and an offset inside it otherwise.
    return run.len;
}

const white = " \t\n\r";

fn isWhite(byte: u8) bool {
    return byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r';
}

fn expectShown(bytes: []const u8, collapse: Collapse, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var state: State = .{};
    try append(gpa, &out, bytes, collapse, &state);
    trimEnd(&out, 0, collapse);
    try std.testing.expectEqualStrings(expected, out.items);
}

test append {
    const text = "  one  two\tthree \n four\r\nfive  ";
    try expectShown(text, .preserve, text);
    try expectShown(text, .break_spaces, text);
    try expectShown(text, .collapse, "one two three four five");
    try expectShown(text, .preserve_breaks, "one two three\nfour\nfive");
    try expectShown(text, .preserve_spaces, "  one  two\tthree   four five  ");
}

test "a collapsible space carries across texts" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var state: State = .{};
    try append(gpa, &out, "one ", .collapse, &state);
    try append(gpa, &out, " two", .collapse, &state);
    try std.testing.expectEqualStrings("one two", out.items);
}

test shownOffset {
    const text = "a  b\n c";
    // "a b c"
    try std.testing.expectEqual(0, shownOffset(text, .collapse, 0));
    try std.testing.expectEqual(2, shownOffset(text, .collapse, 3));
    try std.testing.expectEqual(4, shownOffset(text, .collapse, 6));
    try std.testing.expectEqual(3, sourceOffset(text, .collapse, 2));
    try std.testing.expectEqual(6, sourceOffset(text, .collapse, 4));
    try std.testing.expectEqual(5, shownOffset(text, .preserve, 5));
}
