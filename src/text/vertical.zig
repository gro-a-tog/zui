//! How a text sets in a vertical line (css-writing-modes-4 §4 and §5): which
//! stretches of it stand upright and which lie on their side, the baseline
//! they share, and where a pen of the flow stands on the screen.

const std = @import("std");
const Allocator = std.mem.Allocator;
const uucode = @import("uucode");
const geometry = @import("../geometry.zig");
const grapheme = @import("../edit/grapheme.zig");
const line_break = @import("line_break.zig");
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
    /// Whether its characters share the room of one.
    is_combined: bool = false,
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
        if (last.turn == turn and last.end == start and !last.is_combined) {
            last.end = end;
            return;
        }
    }
    try stretches.append(gpa, .{ .start = start, .end = end, .turn = turn });
}

/// The ends of a run at which its digits go on in the run beside it, past the
/// edge of an inline box, and so share no room (css-writing-modes-4 §9.1.1).
pub const Cut = bitpack struct(u8) {
    before: bool = false,
    after: bool = false,
    _: u6 = 0,
};

/// The stretches of a text whose characters share the room of one, as
/// `text-combine-upright` asks (css-writing-modes-4 §9.1).
pub const CombinedIterator = struct {
    bytes: []const u8,
    combine: writing_mode.TextCombine,
    cut: Cut,
    index: usize = 0,

    /// Those of `bytes`, a text of `writing`, which has none in a mode for
    /// text that reads horizontally.
    pub fn init(bytes: []const u8, writing: Writing, cut: Cut) CombinedIterator {
        return .{ .bytes = bytes, .combine = if (combines(writing)) writing.combine else .none, .cut = cut };
    }

    pub fn next(it: *CombinedIterator) ?[2]u32 {
        if (it.combine == .none) return null;
        const most = it.combine.digits();
        while (it.index < it.bytes.len) {
            const start = it.index;
            if (most == null) {
                it.index = it.bytes.len;
            } else while (it.index < it.bytes.len and std.ascii.isDigit(it.bytes[it.index])) it.index += 1;
            const end = it.index;
            if (end == start) {
                it.index += 1;
            } else if (most == null or (end - start <= most.? and !it.isCut(start, end))) {
                return .{ @intCast(start), @intCast(end) };
            }
        }
        return null;
    }

    fn isCut(it: *const CombinedIterator, start: usize, end: usize) bool {
        return (it.cut.before and start == 0) or (it.cut.after and end == it.bytes.len);
    }
};

/// Whether characters of a text of `writing` may share the room of one.
pub fn combines(writing: Writing) bool {
    return writing.combine != .none and (writing.mode == .vertical_rl or writing.mode == .vertical_lr);
}

/// Whether the character at byte `at` of `bytes`, a text of `writing`, is one of
/// those that share the room of one.
pub fn isCombinedAt(writing: Writing, bytes: []const u8, cut: Cut, at: usize) bool {
    if (!combines(writing)) return false;
    const most = writing.combine.digits() orelse return true;
    var start = at;
    while (start > 0 and std.ascii.isDigit(bytes[start - 1])) start -= 1;
    var end = at;
    while (end < bytes.len and std.ascii.isDigit(bytes[end])) end += 1;
    if ((cut.before and start == 0) or (cut.after and end == bytes.len)) return false;
    return end > at and end - start <= most;
}

/// Takes from `breaks`, the places in a text where a line may end, those inside
/// the characters that share the room of one in its bytes `start` to `end`,
/// which are of `writing`: forced ones too, which those ignore
/// (css-writing-modes-4 §9.1.1).
pub fn dropBreaksInside(writing: Writing, bytes: []const u8, start: u32, end: u32, cut: Cut, breaks: *std.ArrayList(line_break.Break)) void {
    var combined: CombinedIterator = .init(bytes[start..end], writing, cut);
    while (combined.next()) |stretch| {
        var kept: usize = 0;
        for (breaks.items) |place| {
            const is_after_start = start + stretch[0] < place.offset;
            if (is_after_start and place.offset < start + stretch[1]) continue;
            breaks.items[kept] = place;
            if (is_after_start and place.offset == start + stretch[1]) breaks.items[kept].mandatory = false;
            kept += 1;
        }
        breaks.shrinkRetainingCapacity(kept);
    }
}

/// What stands in the text of a paragraph for a space among characters that share
/// the room of one, which its line then takes for no space of its own.
const HeldSpace = enum(u8) {
    /// One that shows.
    shown = 0x1e,
    /// One that goes, as at the ends of an inline block and at a forced line
    /// break.
    gone = 0x1f,
};

/// Puts a `HeldSpace` in place of each space, tab and line feed of `bytes`, a text of
/// `writing`, among characters that share the room of one. Those at the ends go
/// where white space `collapses` (css-writing-modes-4 §9.1.2).
pub fn holdSpaces(writing: Writing, bytes: []u8, collapses: bool) void {
    var combined: CombinedIterator = .init(bytes, writing, .{});
    while (combined.next()) |stretch| {
        const held = bytes[stretch[0]..stretch[1]];
        const start = std.mem.findNone(u8, held, " \t") orelse held.len;
        const end = if (std.mem.findLastNone(u8, held, " \t")) |last| last + 1 else 0;
        for (held, 0..) |*byte, at| {
            const space: HeldSpace = switch (byte.*) {
                ' ', '\t' => if (collapses and (at < start or at >= end)) .gone else .shown,
                '\n' => .gone,
                else => continue,
            };
            byte.* = @backingInt(space);
        }
    }
}

/// Appends `bytes`, characters that share the room of one, as they show there:
/// more than one with each full-width character in its plain form
/// (css-writing-modes-4 §9.1.3.1). Returns how many they are.
pub fn appendCombined(gpa: Allocator, out: *std.ArrayList(u8), bytes: []const u8) Allocator.Error!u32 {
    const shown = std.mem.trim(u8, bytes, &.{ '\n', @backingInt(HeldSpace.gone) });
    var count: u32 = 0;
    var clusters = grapheme.iterator(shown);
    while (clusters.next()) |cluster| {
        if (cluster[0] != '\n' and cluster[0] != @backingInt(HeldSpace.gone)) count += 1;
    }
    if (count < 2 and !std.mem.eql(u8, shown, &.{@backingInt(HeldSpace.shown)})) {
        try out.appendSlice(gpa, shown);
        return count;
    }
    var at: usize = 0;
    while (at < shown.len) {
        const decoded = utf8.decodeFirst(shown[at..]);
        const plain: u21 = switch (decoded.value) {
            '\n', @backingInt(HeldSpace.gone) => {
                at += decoded.len;
                continue;
            },
            0x3000, '\t', @backingInt(HeldSpace.shown) => ' ',
            0xff01...0xff5e => |wide| wide - 0xff01 + '!',
            0xff5f, 0xff60 => |wide| wide - 0xff5f + 0x2985,
            0xffe0, 0xffe1 => |wide| wide - 0xffe0 + 0xa2,
            0xffe2 => 0xac,
            0xffe3 => 0xaf,
            0xffe4 => 0xa6,
            0xffe5 => 0xa5,
            0xffe6 => 0x20a9,
            else => {
                try out.appendSlice(gpa, shown[at..][0..decoded.len]);
                at += decoded.len;
                continue;
            },
        };
        var encoded: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(plain, &encoded) catch unreachable;
        try out.appendSlice(gpa, encoded[0..len]);
        at += decoded.len;
    }
    return count;
}

/// Which characters of a text stand upright.
pub const Upright = enum {
    none,
    /// Those that Unicode has stand upright, "水" but not "0".
    by_character,
    all,

    pub fn of(writing: Writing) Upright {
        if (isUpright(writing)) return .all;
        return if (writing.mode.turnOf(writing.orientation, true) == .upright) .by_character else .none;
    }
};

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
/// ascent and the descent, each in whole pixels.
pub fn centered(metrics: text.Metrics) text.Metrics {
    const half = (@round(metrics.ascent) + @round(metrics.descent)) / 2;
    return .{ .ascent = half, .descent = half, .line_gap = metrics.line_gap };
}

/// `reach`, how far a line reaches from its baseline, in whole pixels, or in
/// halves from a baseline that `is_central`.
pub inline fn rounded(reach: f32, is_central: bool) f32 {
    return if (is_central) @round(2 * reach) / 2 else @round(reach);
}

/// How much of a font's line gap `gap`, in whole pixels, goes above a line of
/// `line-height: normal`. The odd pixel goes below, as Blink and Gecko have it,
/// but a baseline that `is_central` stays in the middle.
pub inline fn halfGap(gap: f32, is_central: bool) f32 {
    return if (is_central) gap / 2 else @floor(gap / 2);
}

/// The ascent and the descent of a line of `line-height: normal` in a font of
/// `own` that a font of `other` draws part of, so that it holds both with their
/// line gaps once `own`'s is added (css-inline-3 §4.2).
pub fn grown(own: text.Metrics, other: text.Metrics, is_central: bool) [2]f32 {
    const gaps: [2]f32 = .{ @round(own.line_gap), @round(other.line_gap) };
    const above: [2]f32 = .{ halfGap(gaps[0], is_central), halfGap(gaps[1], is_central) };
    return .{
        @max(rounded(own.ascent, is_central), rounded(other.ascent, is_central) + above[1] - above[0]),
        @max(rounded(own.descent, is_central), rounded(other.descent, is_central) + (gaps[1] - above[1]) - (gaps[0] - above[0])),
    };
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

/// The mode whose flow has x along the lines of `mode` and y toward line-under.
pub fn axesOf(mode: WritingMode) WritingMode {
    return switch (mode) {
        .horizontal_tb, .sideways_lr => mode,
        .vertical_rl, .vertical_lr, .sideways_rl => .vertical_rl,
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

    /// The mode whose flow has the axes of the frame.
    pub fn axes(frame: Frame) WritingMode {
        return axesOf(frame.mode);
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

test CombinedIterator {
    const Case = struct { []const u8, Writing, []const [2]u32 };
    for ([_]Case{
        .{ "a12b345c6", .{ .mode = .vertical_rl, .combine = .digits_2 }, &.{ .{ 1, 3 }, .{ 8, 9 } } },
        .{ "a12b345c6", .{ .mode = .vertical_lr, .combine = .digits_3 }, &.{ .{ 1, 3 }, .{ 4, 7 }, .{ 8, 9 } } },
        .{ "a 1\nb", .{ .mode = .vertical_rl, .combine = .all }, &.{.{ 0, 5 }} },
        .{ "12", .{ .mode = .vertical_rl }, &.{} },
        .{ "12", .{ .mode = .sideways_rl, .combine = .all }, &.{} },
        .{ "12", .{ .combine = .all }, &.{} },
    }) |case| {
        const bytes, const writing, const expected = case;
        var it: CombinedIterator = .init(bytes, writing, .{});
        for (expected) |stretch| try testing.expectEqual(stretch, it.next());
        try testing.expectEqual(null, it.next());
    }
}

test Cut {
    const writing: Writing = .{ .mode = .vertical_rl, .combine = .digits_2 };
    var it: CombinedIterator = .init("12 34 5", writing, .{ .before = true, .after = true });
    try testing.expectEqual([2]u32{ 3, 5 }, it.next());
    try testing.expectEqual(null, it.next());
    for ([_]bool{ false, false, false, true, true, false, false }, 0..) |expected, at| {
        try testing.expectEqual(expected, isCombinedAt(writing, "12 34 5", .{ .before = true, .after = true }, at));
    }
    // Only digits decide by what stands beside them.
    it = .init("12", .{ .mode = .vertical_rl, .combine = .all }, .{ .before = true });
    try testing.expectEqual([2]u32{ 0, 2 }, it.next());
}

test isCombinedAt {
    const digits: Writing = .{ .mode = .vertical_rl, .combine = .digits_2 };
    const text_of_digits = "a12b345";
    for ([_]bool{ false, true, true, false, false, false, false }, 0..) |expected, at| {
        try testing.expectEqual(expected, isCombinedAt(digits, text_of_digits, .{}, at));
    }
    try testing.expect(isCombinedAt(.{ .mode = .vertical_lr, .combine = .all }, "a", .{}, 0));
    try testing.expect(!isCombinedAt(.{ .combine = .all }, "a", .{}, 0));
}

test appendCombined {
    const gpa = testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    // White space shows, which a text that collapses it has lost.
    try testing.expectEqual(3, try appendCombined(gpa, &out, "\u{ff11}\u{ff12}\t"));
    try testing.expectEqualStrings("12 ", out.items);
    out.clearRetainingCapacity();
    // One full-width character keeps its form.
    try testing.expectEqual(1, try appendCombined(gpa, &out, "\u{ff11}"));
    try testing.expectEqualStrings("\u{ff11}", out.items);
    out.clearRetainingCapacity();
    try testing.expectEqual(4, try appendCombined(gpa, &out, "\u{ffe5}\u{3000}\u{ff5e}\u{6f22}"));
    try testing.expectEqualStrings("\u{a5} ~\u{6f22}", out.items);
    out.clearRetainingCapacity();
    // A forced line break leaves nothing in its place.
    try testing.expectEqual(2, try appendCombined(gpa, &out, "1\n2\n"));
    try testing.expectEqualStrings("12", out.items);
    out.clearRetainingCapacity();
    try testing.expectEqual(0, try appendCombined(gpa, &out, "\n"));
}

test holdSpaces {
    const gpa = testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const writing: Writing = .{ .mode = .vertical_rl, .combine = .all };
    for ([_]bool{ true, false }, [_][]const u8{ "1 2", " 1 2 " }) |collapses, expected| {
        var bytes = " 1 2 ".*;
        holdSpaces(writing, &bytes, collapses);
        try testing.expectEqual(null, std.mem.findScalar(u8, &bytes, ' '));
        out.clearRetainingCapacity();
        try testing.expectEqual(expected.len, try appendCombined(gpa, &out, &bytes));
        try testing.expectEqualStrings(expected, out.items);
    }
}

test dropBreaksInside {
    const gpa = testing.allocator;
    var breaks: std.ArrayList(line_break.Break) = .empty;
    defer breaks.deinit(gpa);
    for ([_]u32{ 2, 4, 6, 8 }) |offset| try breaks.append(gpa, .{ .offset = offset, .mandatory = true });
    dropBreaksInside(.{ .mode = .vertical_rl, .combine = .all }, "a\nb\nc\nd\n", 2, 6, .{}, &breaks);
    const kept = [_]line_break.Break{ .{ .offset = 2, .mandatory = true }, .{ .offset = 6, .mandatory = false }, .{ .offset = 8, .mandatory = true } };
    try testing.expectEqualSlices(line_break.Break, &kept, breaks.items);
}

test centered {
    // 15 pixels, half of them on each side of the baseline.
    const metrics: text.Metrics = .{ .ascent = 11.6, .descent = 3.4, .line_gap = 1 };
    try testing.expectEqual(text.Metrics{ .ascent = 7.5, .descent = 7.5, .line_gap = 1 }, centered(metrics));
    try testing.expectEqual(4.5, alphabeticDrop(metrics));
}

test grown {
    const own: text.Metrics = .{ .ascent = 21.7, .descent = 5.1, .line_gap = 0.8 };
    const other: text.Metrics = .{ .ascent = 27.8, .descent = 6.9, .line_gap = 0 };
    // The pixel of the first font's line gap goes below, so the second font
    // needs its whole ascent and one pixel less of its descent.
    try std.testing.expectEqual([2]f32{ 28, 6 }, grown(own, other, false));
    try std.testing.expectEqual([2]f32{ 22, 5 }, grown(own, own, false));
    try std.testing.expectEqual([2]f32{ 27.5, 6.5 }, grown(own, other, true));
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
