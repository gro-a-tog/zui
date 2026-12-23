//! The marks that CSS's `hanging-punctuation` hangs outside a line: an opening
//! mark at the start of a paragraph's first line, a closing one at the end of
//! its last, and a stop or a comma at the end of any (css-text-3 §8.2).

const std = @import("std");
const Allocator = std.mem.Allocator;
const uucode = @import("uucode");
const utf8 = @import("../edit/utf8.zig");
const inline_layout = @import("../layout/inline.zig");
const Tape = @import("../Tape.zig");
const text = @import("../text.zig");
const wrap = @import("wrap.zig");

/// Which marks of a text hang: CSS's `hanging-punctuation`.
pub const Hanging = bitpack struct(u8) {
    first: bool = false,
    last: bool = false,
    end: End = .none,
    _: u4 = 0,

    pub const none: Hanging = .{};

    pub const End = enum(u2) {
        none,
        /// Where the line has no room for the mark: `allow-end`.
        allow,
        /// Always: `force-end`.
        force,
    };

    /// How far the last mark of `string`, which ends the last line a clamp
    /// shows, hangs past it. `glyphs` are the string's, in visual order.
    pub fn ofString(hanging: Hanging, string: []const u8, glyphs: []const text.ShapedGlyph) f32 {
        if (!hanging.last and hanging.end != .force) return 0;
        if (string.len == 0) return 0;
        const last = utf8.decodeLast(string);
        if (!(hanging.last and isClosing(last.value)) and !(hanging.end == .force and isStop(last.value))) return 0;
        const at = string.len - last.len;
        for (glyphs) |glyph| {
            if (glyph.cluster == at) return glyph.advance;
        }
        return 0;
    }
};

/// A mark that may hang where a break ends a line.
pub const Hang = struct {
    /// The glyph after the break.
    end: u32,
    /// The mark.
    glyph: u32,
    width: f32,
    /// Whether it hangs where the line has room for it too.
    is_forced: bool,

    /// The one of `hangs`, in the order of the text, at the break before glyph
    /// `end`.
    pub fn find(hangs: []const Hang, end: u32) ?Hang {
        const at = std.sort.binarySearch(Hang, hangs, end, order) orelse return null;
        return hangs[at];
    }

    fn order(end: u32, hang: Hang) std.math.Order {
        return std.math.order(end, hang.end);
    }
};

/// Whether `char` hangs at the start of a line under `first`.
fn isOpening(char: u21) bool {
    return switch (char) {
        '\'', '"', '\u{3000}' => true,
        else => switch (uucode.get(.general_category, char)) {
            .punctuation_open, .punctuation_initial_quote, .punctuation_final_quote => true,
            else => false,
        },
    };
}

/// Whether `char` hangs at the end of a line under `last`.
fn isClosing(char: u21) bool {
    return switch (char) {
        '\'', '"' => true,
        else => switch (uucode.get(.general_category, char)) {
            .punctuation_close, .punctuation_initial_quote, .punctuation_final_quote => true,
            else => false,
        },
    };
}

/// Whether `char` is one of the stops and commas that hang at the end of a line.
fn isStop(char: u21) bool {
    return switch (char) {
        ',', '.', '\u{60c}', '\u{6d4}', '\u{3001}', '\u{3002}', '\u{ff0c}', '\u{ff0e}', '\u{fe50}'...'\u{fe52}', '\u{ff61}', '\u{ff64}' => true,
        else => false,
    };
}

/// Whether a text of the tape's window may hang a mark, so that a tape of any
/// other window asks no text for it.
pub fn isOn(tape: *const Tape) bool {
    return if (tape.spacings) |table| table.has_hanging else false;
}

/// Keeps in the lines of paragraph `p` of `tape` the mark that hangs at its
/// start and those that may hang at each of its breaks. A border or a padding
/// between a mark and the edge of the line keeps it. Out of line, as few
/// windows set the property.
pub noinline fn gather(gpa: Allocator, tape: *const Tape, paragraphs: *inline_layout.Scratch, p: u32) Allocator.Error!void {
    const node = paragraphs.declared.items[p].node;
    const kept = &paragraphs.kept.items[p];
    const shaped = &kept.shaped;
    const glyphs = shaped.glyphs.items;
    const units = shaped.units.items;
    const owners = shaped.owners.items;
    const boxes = shaped.boxes.items[1..];
    const breaks = shaped.breaks.items;

    var start: u32 = 0;
    while (start < glyphs.len and units[owners[start]].float != .none) start += 1;
    if (start < glyphs.len and hangingOf(tape, node, units[owners[start]]).first) {
        if (isOpening(charAt(shaped, start)) and !hasStartEdge(boxes, start)) kept.lines.start_hang = glyphs[start].advance;
    }

    for (breaks, 1..) |b, count| {
        const is_last = count == breaks.len;
        const end = inline_layout.hangStart(shaped.text.items, glyphs, 0, b.glyph);
        if (end == 0) continue;
        const at = end - 1;
        const hanging = hangingOf(tape, node, units[owners[at]]);
        const char = charAt(shaped, at);
        const is_closing = is_last and hanging.last and isClosing(char);
        if (!is_closing and (hanging.end == .none or !isStop(char))) continue;
        if (hasEndEdge(boxes, at, b.glyph, is_last)) continue;
        try kept.lines.hangs.append(gpa, .{ .end = b.glyph, .glyph = at, .width = glyphs[at].advance, .is_forced = is_closing or hanging.end == .force });
    }
}

/// What the text of `unit`, in the paragraph of element `node`, hangs.
fn hangingOf(tape: *const Tape, node: u32, unit: inline_layout.Unit) Hanging {
    if (unit.is_atomic) return .none;
    const run = tape.texts.items[tape.nodes.items(.payload)[node + unit.element]];
    if (run.spacing == .none) return .none;
    return tape.spacings.?.get(run.spacing).hanging;
}

fn charAt(shaped: *const inline_layout.Shaped, glyph: u32) u21 {
    return utf8.decodeFirst(shaped.text.items[shaped.glyphs.items[glyph].cluster..]).value;
}

/// Whether one of `boxes` has a border or a padding before glyph `start`, the
/// first of its line.
fn hasStartEdge(boxes: []const inline_layout.Box, start: u32) bool {
    for (boxes) |box| {
        if (box.first > start) continue;
        const left, const right = inline_layout.sidesOf(box.direction, true, box.end <= start);
        if ((left and box.padding.left != 0) or (right and box.padding.right != 0)) return true;
    }
    return false;
}

/// Whether one of `boxes` has a border or a padding between glyph `at` and the
/// end of its line before glyph `end`. An empty box at a break is on the next
/// line, but after the last, which `is_last` says it is.
fn hasEndEdge(boxes: []const inline_layout.Box, at: u32, end: u32, is_last: bool) bool {
    for (boxes) |box| {
        const starts = box.first > at and (box.first < end or is_last);
        const ends = box.end > at and box.end <= end and (starts or box.first <= at);
        const left, const right = inline_layout.sidesOf(box.direction, starts, ends);
        if ((left and box.padding.left != 0) or (right and box.padding.right != 0)) return true;
    }
    return false;
}

test "the marks that hang at each edge of a line (css-text-3 §8.2)" {
    const testing = std.testing;
    for ([_]u21{ '(', '[', '«', '»', '\'', '"', '「', '\u{3000}' }) |char| try testing.expect(isOpening(char));
    for ([_]u21{ ')', ']', '«', '»', '\'', '"', '」' }) |char| try testing.expect(isClosing(char));
    for ([_]u21{ 'a', ',', '-', ' ' }) |char| {
        try testing.expect(!isOpening(char));
        try testing.expect(!isClosing(char));
    }
    for ([_]u21{ ',', '.', '、', '。', '﹒' }) |char| try testing.expect(isStop(char));
    for ([_]u21{ '!', ';', ')', '\u{fe53}' }) |char| try testing.expect(!isStop(char));
}
