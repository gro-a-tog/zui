//! The writing modes of css-writing-modes-4, and where each puts a box that
//! was laid out along its lines. Layout and text measure in the flow: x runs
//! along the line from line-left to line-right, and y across the lines from
//! the block's start to its end, as the horizontal mode has them on screen.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const Point = geometry.Point;
const Size = geometry.Size;
const Rect = geometry.Rect;
const Edges = geometry.Edges;

/// Which way lines run and blocks follow each other: CSS's `writing-mode`
/// (css-writing-modes-4 §3.2).
pub const WritingMode = enum(u3) {
    /// Lines run left to right, and blocks follow each other downward.
    horizontal_tb,
    /// Lines run downward, and blocks follow each other leftward.
    vertical_rl,
    /// Lines run downward, and blocks follow each other rightward, so that
    /// the block starts under its first line.
    vertical_lr,
    /// As `vertical_rl`, with every glyph turned clockwise.
    sideways_rl,
    /// Lines run upward with every glyph turned counterclockwise, and blocks
    /// follow each other rightward.
    sideways_lr,

    /// Whether lines run along the height of the screen.
    pub fn isVertical(mode: WritingMode) bool {
        return mode != .horizontal_tb;
    }

    /// Whether the side of a line that ascenders reach to is the block's end
    /// (css-writing-modes-4 §6.3), which only `vertical_lr` has.
    pub fn hasFlippedLines(mode: WritingMode) bool {
        return mode == .vertical_lr;
    }

    /// Whether boxes of `mode` and `other` are orthogonal to each other
    /// (css-writing-modes-4 §7.3).
    pub fn isOrthogonal(mode: WritingMode, other: WritingMode) bool {
        return mode.isVertical() != other.isVertical();
    }

    /// The size on screen of a box `size` large in the flow, or the other way
    /// around.
    pub fn sizeOf(mode: WritingMode, size: Size) Size {
        return if (mode.isVertical()) .{ .w = size.h, .h = size.w } else size;
    }

    /// Where `rect` of the flow stands on screen, from the top left corner of
    /// a box `box` large in the flow.
    pub fn rectOf(mode: WritingMode, rect: Rect, box: Size) Rect {
        return switch (mode) {
            .horizontal_tb => rect,
            .vertical_rl, .sideways_rl => .{ .x = box.h - rect.y - rect.h, .y = rect.x, .w = rect.h, .h = rect.w },
            .vertical_lr => .{ .x = rect.y, .y = rect.x, .w = rect.h, .h = rect.w },
            .sideways_lr => .{ .x = rect.y, .y = box.w - rect.x - rect.w, .w = rect.h, .h = rect.w },
        };
    }

    /// Where `rect` on screen stands in the flow, from the corner of the flow
    /// of a box `box` large there: the inverse of `rectOf`.
    pub fn flowRect(mode: WritingMode, rect: Rect, box: Size) Rect {
        return switch (mode) {
            .horizontal_tb => rect,
            .vertical_rl, .sideways_rl => .{ .x = rect.y, .y = box.h - rect.x - rect.w, .w = rect.h, .h = rect.w },
            .vertical_lr => .{ .x = rect.y, .y = rect.x, .w = rect.h, .h = rect.w },
            .sideways_lr => .{ .x = box.w - rect.y - rect.h, .y = rect.x, .w = rect.h, .h = rect.w },
        };
    }

    /// `rectOf` for a point.
    pub fn pointOf(mode: WritingMode, point: Point, box: Size) Point {
        const rect = mode.rectOf(.{ .x = point.x, .y = point.y }, box);
        return .{ .x = rect.x, .y = rect.y };
    }

    /// `flowRect` for a point.
    pub fn flowPoint(mode: WritingMode, point: Point, box: Size) Point {
        const rect = mode.flowRect(.{ .x = point.x, .y = point.y }, box);
        return .{ .x = rect.x, .y = rect.y };
    }

    /// The edges on screen of a box with `edges` in the flow, whose left is
    /// line-left and whose top is the block's start.
    pub fn edgesOf(mode: WritingMode, edges: Edges) Edges {
        return switch (mode) {
            .horizontal_tb => edges,
            .vertical_rl, .sideways_rl => .{ .top = edges.left, .right = edges.top, .bottom = edges.right, .left = edges.bottom },
            .vertical_lr => .{ .top = edges.left, .right = edges.bottom, .bottom = edges.right, .left = edges.top },
            .sideways_lr => .{ .top = edges.right, .right = edges.bottom, .bottom = edges.left, .left = edges.top },
        };
    }

    /// The edges in the flow of a box with `edges` on screen: the inverse of
    /// `edgesOf`.
    pub fn flowEdges(mode: WritingMode, edges: Edges) Edges {
        return switch (mode) {
            .horizontal_tb => edges,
            .vertical_rl, .sideways_rl => .{ .top = edges.right, .right = edges.bottom, .bottom = edges.left, .left = edges.top },
            .vertical_lr => .{ .top = edges.left, .right = edges.bottom, .bottom = edges.right, .left = edges.top },
            .sideways_lr => .{ .top = edges.left, .right = edges.top, .bottom = edges.right, .left = edges.bottom },
        };
    }

    /// How the glyphs of a run stand, which `orientation` decides in the two
    /// modes for text that reads vertically (css-writing-modes-4 §5.1).
    /// `is_upright` says whether Unicode's Vertical_Orientation has the run's
    /// characters stand upright.
    pub fn turnOf(mode: WritingMode, orientation: TextOrientation, is_upright: bool) Turn {
        return switch (mode) {
            .horizontal_tb => .none,
            .sideways_rl => .clockwise,
            .sideways_lr => .counterclockwise,
            .vertical_rl, .vertical_lr => switch (orientation) {
                .mixed => if (is_upright) .upright else .clockwise,
                .upright => .upright,
                .sideways => .clockwise,
            },
        };
    }
};

/// How glyphs stand in a vertical line of text that reads vertically: CSS's
/// `text-orientation` (css-writing-modes-4 §5.1).
pub const TextOrientation = enum(u2) {
    /// Upright where Unicode has the character stand upright, and turned
    /// clockwise elsewhere.
    mixed,
    upright,
    sideways,
};

/// How a glyph stands in its line.
pub const Turn = enum(u2) {
    /// Along a horizontal line.
    none,
    /// Upright in a vertical line, one below the other by the font's vertical
    /// metrics.
    upright,
    /// Turned a quarter clockwise, its top to the right.
    clockwise,
    /// Turned a quarter counterclockwise, its top to the left.
    counterclockwise,
};

/// Which characters share the room of one upright character: CSS's
/// `text-combine-upright` (css-writing-modes-4 §9.1).
pub const TextCombine = enum(u3) {
    none,
    /// Every character of the box.
    all,
    /// Each run of at most two ASCII digits, and so on up to four.
    digits_2,
    digits_3,
    digits_4,

    /// The most digits of a run that share one room, or null where digits do
    /// not decide it.
    pub fn digits(combine: TextCombine) ?u3 {
        return switch (combine) {
            .none, .all => null,
            .digits_2 => 2,
            .digits_3 => 3,
            .digits_4 => 4,
        };
    }
};

/// What of a text says which way its lines run and how its glyphs stand in
/// them. All three inherit.
pub const Writing = bitpack struct(u8) {
    mode: WritingMode = .horizontal_tb,
    orientation: TextOrientation = .mixed,
    combine: TextCombine = .none,
};

test "each mode puts the first line at its block's start and the line's start at its inline start" {
    // A box 100 along its lines and 60 across them, with a word 20 long on
    // its first line, which is 10 high.
    const box: Size = .{ .w = 100, .h = 60 };
    const word: Rect = .{ .x = 0, .y = 0, .w = 20, .h = 10 };
    try testing.expectEqual(word, WritingMode.horizontal_tb.rectOf(word, box));
    try testing.expectEqual(Rect{ .x = 50, .y = 0, .w = 10, .h = 20 }, WritingMode.vertical_rl.rectOf(word, box));
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 10, .h = 20 }, WritingMode.vertical_lr.rectOf(word, box));
    try testing.expectEqual(Rect{ .x = 50, .y = 0, .w = 10, .h = 20 }, WritingMode.sideways_rl.rectOf(word, box));
    try testing.expectEqual(Rect{ .x = 0, .y = 80, .w = 10, .h = 20 }, WritingMode.sideways_lr.rectOf(word, box));
}

test "the way to the screen and back is the same place" {
    const box: Size = .{ .w = 100, .h = 60 };
    const rect: Rect = .{ .x = 12, .y = 7, .w = 30, .h = 11 };
    const edges: Edges = .{ .top = 1, .right = 2, .bottom = 3, .left = 4 };
    for (std.enums.values(WritingMode)) |mode| {
        try testing.expectEqual(rect, mode.flowRect(mode.rectOf(rect, box), box));
        try testing.expectEqual(edges, mode.flowEdges(mode.edgesOf(edges)));
        try testing.expectEqual(box, mode.sizeOf(mode.sizeOf(box)));
        try testing.expectEqual(Point{ .x = 12, .y = 7 }, mode.flowPoint(mode.pointOf(.{ .x = 12, .y = 7 }, box), box));
    }
}

test "the edges of a box stand where the box inside them leaves room" {
    const edges: Edges = .{ .top = 1, .right = 2, .bottom = 3, .left = 4 };
    const box: Size = .{ .w = 100, .h = 60 };
    const inside: Rect = .{ .x = edges.left, .y = edges.top, .w = box.w - edges.left - edges.right, .h = box.h - edges.top - edges.bottom };
    for (std.enums.values(WritingMode)) |mode| {
        const shown = mode.rectOf(inside, box);
        const size = mode.sizeOf(box);
        const expected: Edges = .{ .top = shown.y, .right = size.w - shown.x - shown.w, .bottom = size.h - shown.y - shown.h, .left = shown.x };
        try testing.expectEqual(expected, mode.edgesOf(edges));
    }
}

test "only text that reads vertically asks its orientation" {
    try testing.expectEqual(.none, WritingMode.horizontal_tb.turnOf(.upright, true));
    try testing.expectEqual(.upright, WritingMode.vertical_rl.turnOf(.mixed, true));
    try testing.expectEqual(.clockwise, WritingMode.vertical_lr.turnOf(.mixed, false));
    try testing.expectEqual(.upright, WritingMode.vertical_lr.turnOf(.upright, false));
    try testing.expectEqual(.clockwise, WritingMode.sideways_rl.turnOf(.upright, true));
    try testing.expectEqual(.counterclockwise, WritingMode.sideways_lr.turnOf(.mixed, true));
}
