//! How a text sets in a vertical line (css-writing-modes-4 §4 and §5): which
//! stretches of it stand upright and which lie on their side, the baseline
//! they share, and where a pen of the flow stands on the screen.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uucode = @import("uucode");
const geometry = @import("../geometry.zig");
const text = @import("../text.zig");
const utf8 = @import("../edit/utf8.zig");
const writing_mode = @import("../style/writing_mode.zig");
const Turn = writing_mode.Turn;
const Writing = writing_mode.Writing;
const WritingMode = writing_mode.WritingMode;

/// Unicode's Vertical_Orientation.
pub const Orientation: type = uucode.types.VerticalOrientation;

/// A stretch of a text whose glyphs stand one way, in bytes.
pub const Stretch = struct {
    start: u32,
    end: u32,
    turn: Turn,
};

/// The orientation of `cluster`, a grapheme cluster: that of its first
/// character, and upright with an enclosing mark (UAX #50 §3.2.1).
pub fn orientationOf(cluster: []const u8) Orientation {
    const first = utf8.decodeFirst(cluster);
    var at: usize = first.len;
    while (at < cluster.len) {
        const mark = utf8.decodeFirst(cluster[at..]);
        if (uucode.get(.general_category, mark.value) == .mark_enclosing) return .upright;
        at += mark.len;
    }
    return uucode.get(.vertical_orientation, first.value);
}

/// Whether every character of a text of `writing` stands the same way,
/// whatever the character.
pub fn isUniform(writing: Writing) bool {
    return writing.mode.turnOf(writing.orientation, true) == writing.mode.turnOf(writing.orientation, false);
}

/// Appends `cluster`, which starts at byte `start` and stands as `turn`, to
/// the last of `stretches` or as one of its own.
pub fn appendCluster(gpa: Allocator, stretches: *std.ArrayList(Stretch), start: u32, cluster: []const u8, turn: Turn) Allocator.Error!void {
    const end = start + @as(u32, @intCast(cluster.len));
    if (stretches.items.len != 0) {
        const last = &stretches.items[stretches.items.len - 1];
        if (last.turn == turn and last.end == start) {
            last.end = end;
            return;
        }
    }
    try stretches.append(gpa, .{ .start = start, .end = end, .turn = turn });
}

/// Whether every glyph of a text of `writing` stands upright, whose
/// characters are then all strong left-to-right (css-writing-modes-4 §5.1).
pub fn isUpright(writing: Writing) bool {
    return writing.mode.turnOf(writing.orientation, false) == .upright;
}

/// Whether the baseline of a line of `writing` is the central one, and not
/// the alphabetic one (css-writing-modes-4 §4.2).
pub fn isCentral(writing: Writing) bool {
    return switch (writing.mode) {
        .horizontal_tb, .sideways_rl, .sideways_lr => false,
        .vertical_rl, .vertical_lr => writing.orientation != .sideways,
    };
}

/// `metrics` from the central baseline, which stands halfway between the
/// ascent and the descent, in whole pixels, with the odd one above it.
pub fn centered(metrics: text.Metrics) text.Metrics {
    const height = @round(metrics.ascent) + @round(metrics.descent);
    const below = @floor(height / 2);
    return .{ .ascent = height - below, .descent = below, .line_gap = metrics.line_gap };
}

/// How far under the central baseline of a font of `metrics` its alphabetic
/// one stands.
pub fn alphabeticDrop(metrics: text.Metrics) f32 {
    return @round(metrics.ascent) - centered(metrics).ascent;
}

/// Where a pen `x` along the line and `y` across the lines of the flow stands
/// on the screen, from the corner where the flow of a box starts, moved
/// `under` toward line-under. Asserts that `mode` is vertical.
pub fn penOf(mode: WritingMode, x: f32, y: f32, under: f32) geometry.Point {
    return switch (mode) {
        .horizontal_tb => unreachable,
        .vertical_rl, .sideways_rl => .{ .x = -y - under, .y = x },
        .vertical_lr => .{ .x = y - under, .y = x },
        .sideways_lr => .{ .x = y + under, .y = -x },
    };
}

/// The corner of `rect`, a box on the screen, where its flow starts.
pub fn cornerOf(mode: WritingMode, rect: geometry.Rect) geometry.Point {
    return switch (mode) {
        .horizontal_tb, .vertical_lr => .{ .x = rect.x, .y = rect.y },
        .vertical_rl, .sideways_rl => .{ .x = rect.x + rect.w, .y = rect.y },
        .sideways_lr => .{ .x = rect.x, .y = rect.y + rect.h },
    };
}

/// Where `rect` of the flow stands on the screen, both from the corner where
/// the flow starts.
pub fn rectOf(mode: WritingMode, rect: geometry.Rect) geometry.Rect {
    return switch (mode) {
        .horizontal_tb => rect,
        .vertical_rl, .sideways_rl => .{ .x = -rect.y - rect.h, .y = rect.x, .w = rect.h, .h = rect.w },
        .vertical_lr => .{ .x = rect.y, .y = rect.x, .w = rect.h, .h = rect.w },
        .sideways_lr => .{ .x = rect.y, .y = -rect.x - rect.w, .w = rect.h, .h = rect.w },
    };
}

/// Where what paint draws beside the glyphs of a vertical text stands on the
/// screen: x runs along the line, and y toward line-under, both from the corner
/// where the flow of a box starts.
pub const Frame = struct {
    mode: WritingMode,
    /// That corner on the screen, in device pixels.
    corner: geometry.Point,

    /// The frame of `rect`, a box on the screen in logical pixels.
    pub fn of(mode: WritingMode, rect: geometry.Rect, scale: f32) Frame {
        const corner = cornerOf(mode, rect);
        return .{ .mode = mode, .corner = .{ .x = corner.x * scale, .y = corner.y * scale } };
    }

    /// How far `y` of the flow stands toward line-under.
    pub fn underOf(frame: Frame, y: f32) f32 {
        return if (frame.mode.hasFlippedLines()) -y else y;
    }

    /// The whole pixel toward line-under that a glyph takes whose baseline
    /// stands at `y` of the flow.
    pub fn baselineOf(frame: Frame, y: f32) f32 {
        const shown = @floor(penOf(frame.mode, 0, y, 0).x + 0.5);
        return if (frame.mode == .sideways_lr) shown else -shown;
    }

    /// The mode whose flow has the axes of the frame: the feet of the glyphs
    /// point left in every mode but one.
    pub fn axes(frame: Frame) WritingMode {
        return if (frame.mode == .sideways_lr) .sideways_lr else .vertical_rl;
    }

    /// Where `rect` of the frame stands on the screen, in device pixels.
    pub fn onScreen(frame: Frame, rect: geometry.Rect) geometry.Rect {
        const turned = rectOf(frame.axes(), rect);
        return .{ .x = frame.corner.x + turned.x, .y = frame.corner.y + turned.y, .w = turned.w, .h = turned.h };
    }
};

const testing = std.testing;

test Frame {
    const box: geometry.Rect = .{ .x = 7, .y = 9, .w = 60, .h = 100 };
    // A line 2 thick, 3 under a baseline 20 across the lines, from 12 to 42
    // along it.
    for ([_]WritingMode{ .vertical_rl, .vertical_lr, .sideways_lr }, [_]geometry.Rect{
        .{ .x = 7 + 60 - 20 - 3 - 2, .y = 9 + 12, .w = 2, .h = 30 },
        .{ .x = 7 + 20 - 3 - 2, .y = 9 + 12, .w = 2, .h = 30 },
        .{ .x = 7 + 20 + 3, .y = 9 + 100 - 12 - 30, .w = 2, .h = 30 },
    }) |mode, expected| {
        const frame: Frame = .of(mode, box, 1);
        try testing.expectEqual(frame.underOf(20), frame.baselineOf(20));
        try testing.expectEqual(expected, frame.onScreen(.{ .x = 12, .y = frame.baselineOf(20) + 3, .w = 30, .h = 2 }));
    }
}

test orientationOf {
    try testing.expectEqual(.rotated, orientationOf("A"));
    try testing.expectEqual(.rotated, orientationOf(" "));
    try testing.expectEqual(.rotated, orientationOf("\u{639}"));
    try testing.expectEqual(.upright, orientationOf("\u{6f22}"));
    try testing.expectEqual(.transformed_upright, orientationOf("\u{3001}"));
    try testing.expectEqual(.transformed_rotated, orientationOf("\u{300c}"));
    // A combining mark follows its letter, and an enclosing one stands it up.
    try testing.expectEqual(.rotated, orientationOf("e\u{301}"));
    try testing.expectEqual(.upright, orientationOf("e\u{20dd}"));
}

test isUniform {
    try testing.expect(!isUniform(.{ .mode = .vertical_rl }));
    try testing.expect(isUniform(.{ .mode = .vertical_rl, .orientation = .upright }));
    try testing.expect(isUniform(.{ .mode = .vertical_lr, .orientation = .sideways }));
    try testing.expect(isUniform(.{ .mode = .sideways_lr }));
}

test appendCluster {
    const gpa = testing.allocator;
    var stretches: std.ArrayList(Stretch) = .empty;
    defer stretches.deinit(gpa);
    try appendCluster(gpa, &stretches, 0, "a", .clockwise);
    try appendCluster(gpa, &stretches, 1, "b", .clockwise);
    try appendCluster(gpa, &stretches, 2, "\u{6f22}", .upright);
    try testing.expectEqualSlices(Stretch, &.{
        .{ .start = 0, .end = 2, .turn = .clockwise },
        .{ .start = 2, .end = 5, .turn = .upright },
    }, stretches.items);
}

test centered {
    // 15 pixels, whose odd one stands above the baseline.
    const metrics: text.Metrics = .{ .ascent = 11.6, .descent = 3.4, .line_gap = 1 };
    try testing.expectEqual(text.Metrics{ .ascent = 8, .descent = 7, .line_gap = 1 }, centered(metrics));
    try testing.expectEqual(4, alphabeticDrop(metrics));
}

test rectOf {
    const rect: geometry.Rect = .{ .x = 10, .y = 20, .w = 100, .h = 60 };
    try testing.expectEqual(geometry.Rect{ .x = -80, .y = 10, .w = 60, .h = 100 }, rectOf(.vertical_rl, rect));
    try testing.expectEqual(geometry.Rect{ .x = 20, .y = 10, .w = 60, .h = 100 }, rectOf(.vertical_lr, rect));
    try testing.expectEqual(geometry.Rect{ .x = 20, .y = -110, .w = 60, .h = 100 }, rectOf(.sideways_lr, rect));
}

test isCentral {
    try testing.expect(isCentral(.{ .mode = .vertical_rl }));
    try testing.expect(isCentral(.{ .mode = .vertical_lr, .orientation = .upright }));
    try testing.expect(!isCentral(.{ .mode = .vertical_rl, .orientation = .sideways }));
    try testing.expect(!isCentral(.{ .mode = .sideways_rl }));
    try testing.expect(!isCentral(.{}));
}

test "a pen stands on the screen where the mode puts its point of the flow" {
    // A box 100 along its lines and 60 across them, at (7, 9) on the screen.
    const box: geometry.Size = .{ .w = 100, .h = 60 };
    for ([_]WritingMode{ .vertical_rl, .vertical_lr, .sideways_rl, .sideways_lr }) |mode| {
        const size = mode.sizeOf(box);
        const corner = cornerOf(mode, .{ .x = 7, .y = 9, .w = size.w, .h = size.h });
        const pen = penOf(mode, 12, 20, 0);
        const expected = mode.pointOf(.{ .x = 12, .y = 20 }, box);
        try testing.expectEqual(geometry.Point{ .x = 7 + expected.x, .y = 9 + expected.y }, geometry.Point{ .x = corner.x + pen.x, .y = corner.y + pen.y });
        // Line-under is where the feet of a turned glyph point: to the left
        // of one turned clockwise, and to the right of the other.
        const under = penOf(mode, 12, 20, 3);
        const toward: f32 = if (mode == .sideways_lr) 3 else -3;
        try testing.expectEqual(geometry.Point{ .x = pen.x + toward, .y = pen.y }, under);
    }
}
