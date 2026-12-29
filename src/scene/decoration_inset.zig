//! Where `text-decoration-inset` (css-text-decor-4 §2.9.1) puts the ends of
//! the lines that one decorating box draws, over the fragments of the box,
//! one to a line of text.

const std = @import("std");
const inline_layout = @import("../layout/inline.zig");
const style = @import("../style.zig");
const decoration = style.text_decoration;

/// The left and the right edge of a stretch of a line, in device pixels.
pub const Extent = struct {
    left: f32,
    right: f32,

    const none: Extent = .{ .left = std.math.inf(f32), .right = -std.math.inf(f32) };

    fn width(extent: Extent) f32 {
        return extent.right - extent.left;
    }
};

/// What the insets of one box are measured from.
pub const Box = struct {
    /// Device pixels for each logical pixel.
    scale: f32,
    /// The font size of the box, in device pixels.
    size: f32,
    is_right_to_left: bool = false,
    /// Whether `box-decoration-break: clone` insets each fragment as a box of
    /// its own.
    is_cloned: bool = false,
    /// The room its left and its right edge take, in device pixels.
    edges: f32 = 0,
};

/// The fragments of a decorating box, which `next` takes in the order of
/// the lines.
pub const Fragments = struct {
    /// How far each end moves inward, in device pixels.
    start: f32,
    end: f32,
    is_right_to_left: bool,
    /// What each fragment moves its own ends by, or null where they take the
    /// insets of the whole box.
    clone: ?Clone = null,
    /// The widths of the fragments that come before the one `next` takes,
    /// and of the ones from it on.
    before: f32 = 0,
    after: f32,
    index: usize = 0,
    count: usize,

    /// The insets that each fragment takes of its own width, and what the
    /// box's edges add to that width.
    const Clone = struct { start: style.paint.AnyDistance, end: style.paint.AnyDistance, edges: f32, scale: f32 };

    /// The fragments of a box whose lines take `inset`: `count` of them,
    /// which hold `after` of text and are `size` wide in all.
    pub fn init(inset: decoration.Inset, box: Box, count: usize, after: f32, size: f32) Fragments {
        const start, const end = switch (inset) {
            // Between the lines of two boxes side by side stays twice what
            // an `auto` line is thick.
            .auto => auto: {
                const by: style.paint.AnyDistance = .pixels(@max(1, box.size / 16) / box.scale);
                break :auto .{ by, by };
            },
            .ends => |ends| .{ ends.start, ends.end },
        };
        return .{
            .start = lengthOf(start, size, box.scale),
            .end = lengthOf(end, size, box.scale),
            .is_right_to_left = box.is_right_to_left,
            .clone = if (box.is_cloned) .{ .start = start, .end = end, .edges = box.edges, .scale = box.scale } else null,
            .after = after,
            .count = count,
        };
    }

    /// `length` in device pixels, of which `scale` make a logical one, against
    /// a width of `size` of them.
    fn lengthOf(length: style.paint.AnyDistance, size: f32, scale: f32) f32 {
        const calculation = length.calculation orelse return length.distance.px * scale + length.distance.percent * size;
        return calculation.resolve(size / scale, 0) * scale;
    }

    /// Where the lines across the next fragment, whose text is at `extent`,
    /// start and end. An inset longer than the fragments it starts from
    /// goes on in the next ones.
    pub fn next(fragments: *Fragments, extent: Extent) Extent {
        if (fragments.clone) |clone| {
            const size = extent.width() + clone.edges;
            return fragments.moved(extent, lengthOf(clone.start, size, clone.scale), lengthOf(clone.end, size, clone.scale));
        }
        fragments.after -= extent.width();
        const start = if (fragments.index == 0) fragments.start else @max(0, fragments.start - fragments.before);
        const end = if (fragments.index + 1 == fragments.count) fragments.end else @max(0, fragments.end - fragments.after);
        fragments.before += extent.width();
        fragments.index += 1;
        return fragments.moved(extent, start, end);
    }

    fn moved(fragments: Fragments, extent: Extent, start: f32, end: f32) Extent {
        const left, const right = if (fragments.is_right_to_left) .{ end, start } else .{ start, end };
        return .{ .left = extent.left + left, .right = extent.right - right };
    }
};

/// The part of `span`, a stretch of the text at `extent`, that a line from
/// `ends.left` to `ends.right` crosses, or null for none. What the line
/// reaches past the text belongs to the stretch at that end of it.
pub fn cut(span: Extent, extent: Extent, ends: Extent) ?Extent {
    const from = if (span.left <= extent.left) @min(span.left, ends.left) else span.left;
    const to = if (span.right >= extent.right) @max(span.right, ends.right) else span.right;
    const result: Extent = .{ .left = @max(from, ends.left), .right = @min(to, ends.right) };
    return if (result.right > result.left) result else null;
}

/// The stretch of `line` that the glyphs of `units`, those of a decorating
/// box, take, without the spaces that hang at its end, or null for none.
pub fn extentOn(kept: *const inline_layout.Kept, units: []const inline_layout.Unit, line: inline_layout.Line) ?Extent {
    var extent: Extent = .none;
    for (units) |unit| {
        if (unit.is_atomic) continue;
        const first, const end = spanOn(kept, unit, line) orelse continue;
        for (kept.lines.positions.items[first..end], kept.shaped.glyphs.items[first..end]) |position, glyph| {
            extent.left = @min(extent.left, position.x);
            extent.right = @max(extent.right, position.x + glyph.advance);
        }
    }
    return if (extent.right >= extent.left) extent else null;
}

/// The glyphs of `unit` on `line` that a decoration crosses, or null for
/// none: the white space that hangs at the end of a line takes no line.
pub fn spanOn(kept: *const inline_layout.Kept, unit: inline_layout.Unit, line: inline_layout.Line) ?[2]usize {
    const first = @max(unit.first, line.first);
    var end = @min(unit.end, line.end);
    if (end == line.end) {
        while (end > first and isSpace(kept.shaped.text.items, kept.shaped.glyphs.items[end - 1].cluster)) end -= 1;
    }
    return if (first < end) .{ first, end } else null;
}

fn isSpace(bytes: []const u8, at: u32) bool {
    return at < bytes.len and bytes[at] == ' ';
}

const testing = std.testing;

fn expectEnds(fragments: Fragments, widths: []const f32, expected: []const [2]f32) !void {
    var left = fragments;
    for (widths, expected) |width, ends| {
        const found = left.next(.{ .left = 0, .right = width });
        try testing.expectEqual(ends, [2]f32{ found.left, found.right });
    }
}

fn insetOf(start: f32, end: f32) decoration.Inset {
    return .{ .ends = .{ .start = .pixels(start), .end = .pixels(end) } };
}

test Fragments {
    const box: Box = .{ .scale = 2, .size = 32 };
    // The first fragment takes the start and the last the end, in device
    // pixels.
    try expectEnds(.init(insetOf(5, -5), box, 2, 200, 200), &.{ 100, 100 }, &.{ .{ 10, 100 }, .{ 0, 110 } });
    // What is longer than the first and the last goes on inside.
    try expectEnds(.init(insetOf(60, 60), box, 3, 300, 300), &.{ 100, 100, 100 }, &.{ .{ 120, 100 }, .{ 20, 80 }, .{ 0, -20 } });
    // A box read right to left starts at its right.
    try expectEnds(.init(insetOf(5, -5), .{ .scale = 2, .size = 32, .is_right_to_left = true }, 1, 100, 100), &.{100}, &.{.{ -10, 90 }});
    // A percentage is of the whole box, and `auto` follows the font.
    try expectEnds(.init(.{ .ends = .{ .start = .share(0.1), .end = .{} } }, box, 2, 200, 240), &.{ 100, 100 }, &.{ .{ 24, 100 }, .{ 0, 100 } });
    try expectEnds(.init(.auto, box, 1, 100, 100), &.{100}, &.{.{ 2, 98 }});
    // A cloned box moves both ends of each, by a share of its own width.
    const cloned: Box = .{ .scale = 2, .size = 32, .is_cloned = true, .edges = 20 };
    try expectEnds(.init(.{ .ends = .{ .start = .share(0.1), .end = .pixels(5) } }, cloned, 2, 180, 220), &.{ 100, 80 }, &.{ .{ 12, 90 }, .{ 10, 70 } });
    try expectEnds(.init(.auto, cloned, 2, 180, 220), &.{ 100, 80 }, &.{ .{ 2, 98 }, .{ 2, 78 } });
}

test cut {
    const extent: Extent = .{ .left = 0, .right = 100 };
    const line: Extent = .{ .left = -10, .right = 60 };
    // The first stretch takes what reaches past the text, and the last none.
    try testing.expectEqual(Extent{ .left = -10, .right = 40 }, cut(.{ .left = 0, .right = 40 }, extent, line).?);
    try testing.expectEqual(Extent{ .left = 40, .right = 60 }, cut(.{ .left = 40, .right = 100 }, extent, line).?);
    try testing.expectEqual(null, cut(.{ .left = 70, .right = 100 }, extent, line));
    // A line past the text's end belongs to its last stretch whole.
    const past: Extent = .{ .left = 120, .right = 150 };
    try testing.expectEqual(past, cut(.{ .left = 40, .right = 100 }, extent, past).?);
    try testing.expectEqual(null, cut(.{ .left = 0, .right = 40 }, extent, past));
}
