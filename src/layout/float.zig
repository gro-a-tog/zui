//! Floats and `clear`, as CSS 2.2 section 9.5 places them in a block
//! formatting context.
//!
//! A float's margin box is an `Area`, and the floats of one block formatting
//! context are a list of areas in the order their elements are declared.
//! This file holds the arithmetic over that list:
//!
//! - `place` puts the next float where the rules of section 9.5.1 put it:
//!   no higher than the place the flow gives it or the top of any float
//!   before it (rules 4 to 6), as high as it fits (rule 8), and then as far
//!   to its side as it goes (rule 9), beside the floats it meets only where
//!   the room between them holds it (rules 1 to 3 and 7).
//! - `room` gives the band that the floats beside a stretch of height leave
//!   of a width, which shortens a line box (section 9.5).
//! - `below` gives where the next of the floats beside a stretch ends, which
//!   a line box with no room for its content moves down to (section 9.5).
//! - `clearance` gives the bottom of the lowest float that a `clear` names,
//!   which a box that clears goes below (section 9.5.2).
//! - `lowest` gives the bottom of the lowest float, which the root of a block
//!   formatting context grows to hold (section 10.6.7).
//!
//! src/layout.zig walks a block formatting context that holds floats once
//! its widths are known, placing each float and each block in turn and
//! laying the paragraphs out around the floats before them, and
//! src/layout/inline.zig cuts each line box in the room `room` leaves it.
//!
//! The functions over a list of areas take a slice and are O(n) in it, as
//! `std.mem.min` and `std.mem.max` are. `Scratch` is modelled on
//! `block.Scratch` and std/array_list.zig: lists that keep their capacity,
//! freed with the allocator in `deinit`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const block = @import("block.zig");
const style = @import("../style.zig");

/// The margin box of a placed float.
pub const Area = struct {
    left: f32,
    right: f32,
    top: f32,
    bottom: f32,
    /// The side it floats to, which is never `none`.
    side: style.Float,

    /// Whether it stands beside some of the stretch from `top` down to
    /// `bottom`. A stretch of no height is a line through `top`, and a float
    /// of no height stands beside nothing.
    pub fn isBeside(area: Area, top: f32, bottom: f32) bool {
        return area.bottom > top and area.top < @max(bottom, top + tolerance);
    }

    /// The area moved by `x` and `y` and scaled by `scale`, as a paragraph
    /// at that place sees it in device pixels.
    pub fn seenFrom(area: Area, x: f32, y: f32, scale: f32) Area {
        return .{
            .left = (area.left - x) * scale,
            .right = (area.right - x) * scale,
            .top = (area.top - y) * scale,
            .bottom = (area.bottom - y) * scale,
            .side = area.side,
        };
    }
};

/// How far a float may pass the room beside it and still fit. Widths are
/// sums of fractions, so two that are equal can differ in the last bits.
pub const tolerance = 1.0 / 64.0;

/// The band between the floats beside a stretch of height.
pub const Room = struct {
    left: f32,
    right: f32,
    /// Whether any float stands beside the stretch, which a box that does
    /// not fit can move down past.
    has_beside: bool,

    pub fn width(room_: Room) f32 {
        return room_.right - room_.left;
    }
};

/// The band from `left` to `right` that the floats of `areas` beside the
/// stretch from `top` down to `bottom` leave: from the right edge of the
/// rightmost left float to the left edge of the leftmost right float, as
/// CSS 2.2 section 9.5 shortens a line box beside them. O(n).
pub fn room(areas: []const Area, top: f32, bottom: f32, left: f32, right: f32) Room {
    var result: Room = .{ .left = left, .right = right, .has_beside = false };
    for (areas) |area| {
        if (!area.isBeside(top, bottom)) continue;
        result.has_beside = true;
        switch (area.side) {
            .left => result.left = @max(result.left, area.right),
            .right => result.right = @min(result.right, area.left),
            .none => unreachable,
        }
    }
    return result;
}

/// Where the first of the floats of `areas` beside the stretch from `top`
/// down to `bottom` ends, which is below `top`, or null when none stands
/// beside it. O(n).
pub fn below(areas: []const Area, top: f32, bottom: f32) ?f32 {
    var result: ?f32 = null;
    for (areas) |area| {
        if (!area.isBeside(top, bottom)) continue;
        result = if (result) |found| @min(found, area.bottom) else area.bottom;
    }
    return result;
}

/// The bottom of the lowest float of `areas` on a side that `clear` names,
/// which the top border edge of a box that clears goes no higher than, as
/// CSS 2.2 section 9.5.2 computes clearance, or minus infinity when there is
/// none. O(n).
pub fn clearance(areas: []const Area, clear: style.Clear) f32 {
    var result = -std.math.inf(f32);
    for (areas) |area| {
        if (clear.isClearing(area.side)) result = @max(result, area.bottom);
    }
    return result;
}

/// The bottom of the lowest float of `areas`, or minus infinity when there
/// is none. O(n).
pub fn lowest(areas: []const Area) f32 {
    var result = -std.math.inf(f32);
    for (areas) |area| result = @max(result, area.bottom);
    return result;
}

/// A float to place: its margin box's size, the side it floats to, what it
/// clears, and where the flow would put the top of its margin box.
pub const Float = struct {
    side: style.Float,
    width: f32,
    height: f32,
    top: f32,
    clear: style.Clear = .none,
};

/// The margin box that CSS 2.2 section 9.5.1 gives `float` in a containing
/// block from `left` to `right`, among the floats of `areas` placed before
/// it in the same block formatting context, which come in the order of
/// their elements:
///
/// - Its top is no higher than the place the flow gives it, which is the
///   top of an empty block where the float stands (rules 4 and 6), than the
///   top of any float before it (rule 5), or than the bottom of any float a
///   `clear` on it names (section 9.5.2).
/// - It goes as high as it fits (rule 8): where the floats beside its whole
///   height leave room for its width (rules 2, 3 and 7), or where none
///   stands beside it, even when it is wider than the containing block.
/// - It goes as far to its side as that room lets it (rules 1 and 9).
///
/// Asserts that it floats to a side.
pub fn place(areas: []const Area, float: Float, left: f32, right: f32) Area {
    assert(float.side != .none);
    var top = @max(float.top, clearance(areas, float.clear));
    for (areas) |area| top = @max(top, area.top);
    var band = room(areas, top, top + float.height, left, right);
    while (band.has_beside and band.width() + tolerance < float.width) {
        top = below(areas, top, top + float.height).?;
        band = room(areas, top, top + float.height, left, right);
    }
    const x = if (float.side == .left) band.left else band.right - float.width;
    return .{ .left = x, .right = x + float.width, .top = top, .bottom = top + float.height, .side = float.side };
}

/// Places the next child of `stack`, whose margins are `margins` and whose
/// border box is `height` high, with its top border edge at `at`, which is
/// below where the margins before it would put it, as clearance puts a box
/// that clears floats (CSS 2.2 section 9.5.2). The clearance stands between
/// its top margin and the margins before it, which collapse no more, and
/// the margins after it start from its own bottom margin.
pub fn placeCleared(stack: *block.Stack, margins: block.Margins, height: f32, at: f32) void {
    stack.is_leading = false;
    stack.cursor = at + height;
    stack.pending = margins.bottom;
}

/// What layout keeps for the floats of a tape that has any. Each list keeps
/// its capacity from one layout to the next, so a steady frame allocates
/// nothing.
pub const Scratch = struct {
    /// Whether the tape being laid out has a float in a block container,
    /// which the passes ask before they look for one.
    is_active: bool = false,
    /// The floats of the block formatting contexts being walked, with x in
    /// the view's coordinates and y from the top of the root's content box.
    /// Those of the walk inside the others come last, from `first`.
    areas: std.ArrayList(Area) = .empty,
    first: usize = 0,
    /// For each element, whether it is the root of a block formatting
    /// context that holds a float, which layout walks once its children
    /// are measured.
    roots: std.ArrayList(bool) = .empty,
    /// For each element that a walk placed, where its top border edge is
    /// from the top of its parent's content box, or NaN.
    offsets: std.ArrayList(f32) = .empty,
    /// For each float, the width the pass across gave it before its edges
    /// moved to device pixels, which its margin box keeps, as CSS keeps the
    /// fraction of a width.
    widths: std.ArrayList(f32) = .empty,
    /// While `is_asking`, the floats that the paragraph layout measures next
    /// lays its lines out around, from the corner of its content box in
    /// device pixels.
    asked: std.ArrayList(Area) = .empty,
    is_asking: bool = false,

    /// The floats of the walk inside the others.
    pub fn current(scratch: *const Scratch) []const Area {
        return scratch.areas.items[scratch.first..];
    }

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.areas.deinit(gpa);
        scratch.roots.deinit(gpa);
        scratch.offsets.deinit(gpa);
        scratch.widths.deinit(gpa);
        scratch.asked.deinit(gpa);
        scratch.* = undefined;
    }
};

const testing = std.testing;

fn testPlace(areas: *std.ArrayList(Area), float: Float, left: f32, right: f32) !Area {
    const area = place(areas.items, float, left, right);
    try areas.append(testing.allocator, area);
    return area;
}

fn expectArea(expected: [4]f32, area: Area) !void {
    try testing.expectEqual(expected, [4]f32{ area.left, area.top, area.right - area.left, area.bottom - area.top });
}

test "a float goes to its side of the containing block, at the place the flow gives it (CSS 2.2 9.5.1 rules 1, 4 and 9)" {
    var areas: std.ArrayList(Area) = .empty;
    defer areas.deinit(testing.allocator);
    try expectArea(.{ 10, 30, 20, 10 }, try testPlace(&areas, .{ .side = .left, .width = 20, .height = 10, .top = 30 }, 10, 110));
    try expectArea(.{ 80, 30, 30, 15 }, try testPlace(&areas, .{ .side = .right, .width = 30, .height = 15, .top = 30 }, 10, 110));
}

test "left floats stack to the right of those before them, and right floats to the left (CSS 2.2 9.5.1 rule 2)" {
    var areas: std.ArrayList(Area) = .empty;
    defer areas.deinit(testing.allocator);
    try expectArea(.{ 70, 0, 30, 20 }, try testPlace(&areas, .{ .side = .right, .width = 30, .height = 20, .top = 0 }, 0, 100));
    try expectArea(.{ 40, 0, 30, 10 }, try testPlace(&areas, .{ .side = .right, .width = 30, .height = 10, .top = 0 }, 0, 100));
    // No room beside both: it goes down to where the shorter one ends.
    try expectArea(.{ 20, 10, 50, 10 }, try testPlace(&areas, .{ .side = .right, .width = 50, .height = 10, .top = 0 }, 0, 100));
}

test "a left float and a right float never overlap, and the later one goes down (CSS 2.2 9.5.1 rule 3)" {
    var areas: std.ArrayList(Area) = .empty;
    defer areas.deinit(testing.allocator);
    _ = try testPlace(&areas, .{ .side = .left, .width = 60, .height = 20, .top = 0 }, 0, 100);
    try expectArea(.{ 50, 20, 50, 10 }, try testPlace(&areas, .{ .side = .right, .width = 50, .height = 10, .top = 0 }, 0, 100));
}

test "a float is no higher than any float before it (CSS 2.2 9.5.1 rule 5)" {
    var areas: std.ArrayList(Area) = .empty;
    defer areas.deinit(testing.allocator);
    _ = try testPlace(&areas, .{ .side = .left, .width = 60, .height = 20, .top = 0 }, 0, 100);
    // Too wide beside the first, so it goes below it.
    try expectArea(.{ 0, 20, 60, 10 }, try testPlace(&areas, .{ .side = .left, .width = 60, .height = 10, .top = 0 }, 0, 100));
    // It would fit beside the first at the top, but the one before it is
    // lower.
    try expectArea(.{ 70, 20, 30, 10 }, try testPlace(&areas, .{ .side = .right, .width = 30, .height = 10, .top = 0 }, 0, 100));
}

test "a float wider than its containing block stays at its side where no float stands beside it (CSS 2.2 9.5.1 rule 7)" {
    var areas: std.ArrayList(Area) = .empty;
    defer areas.deinit(testing.allocator);
    _ = try testPlace(&areas, .{ .side = .left, .width = 30, .height = 10, .top = 0 }, 0, 100);
    try expectArea(.{ 0, 10, 120, 10 }, try testPlace(&areas, .{ .side = .left, .width = 120, .height = 10, .top = 0 }, 0, 100));
    try expectArea(.{ -50, 20, 150, 5 }, try testPlace(&areas, .{ .side = .right, .width = 150, .height = 5, .top = 20 }, 0, 100));
}

test "a float goes as high as it fits, beside the floats of its whole height (CSS 2.2 9.5.1 rule 8)" {
    var areas: std.ArrayList(Area) = .empty;
    defer areas.deinit(testing.allocator);
    _ = try testPlace(&areas, .{ .side = .left, .width = 40, .height = 30, .top = 0 }, 0, 100);
    try expectArea(.{ 40, 0, 40, 10 }, try testPlace(&areas, .{ .side = .left, .width = 40, .height = 10, .top = 0 }, 0, 100));
    // Beside the first two it finds 20, so it goes down to where the
    // second ends, beside the first alone.
    try expectArea(.{ 40, 10, 40, 10 }, try testPlace(&areas, .{ .side = .left, .width = 40, .height = 10, .top = 0 }, 0, 100));
    try expectArea(.{ 40, 20, 30, 10 }, try testPlace(&areas, .{ .side = .left, .width = 30, .height = 10, .top = 0 }, 0, 100));
}

test "a float that clears goes below the floats it names (CSS 2.2 9.5.2)" {
    var areas: std.ArrayList(Area) = .empty;
    defer areas.deinit(testing.allocator);
    _ = try testPlace(&areas, .{ .side = .left, .width = 20, .height = 50, .top = 0 }, 0, 100);
    _ = try testPlace(&areas, .{ .side = .right, .width = 20, .height = 30, .top = 0 }, 0, 100);
    try expectArea(.{ 80, 30, 20, 10 }, try testPlace(&areas, .{ .side = .right, .width = 20, .height = 10, .top = 0, .clear = .right }, 0, 100));
    try expectArea(.{ 0, 50, 20, 10 }, try testPlace(&areas, .{ .side = .left, .width = 20, .height = 10, .top = 0, .clear = .both }, 0, 100));
}

test clearance {
    const areas = [_]Area{
        .{ .left = 0, .right = 20, .top = 0, .bottom = 50, .side = .left },
        .{ .left = 80, .right = 100, .top = 10, .bottom = 30, .side = .right },
    };
    try testing.expectEqual(50, clearance(&areas, .left));
    try testing.expectEqual(30, clearance(&areas, .right));
    try testing.expectEqual(50, clearance(&areas, .both));
    try testing.expectEqual(-std.math.inf(f32), clearance(&areas, .none));
    try testing.expectEqual(50, lowest(&areas));
}

test room {
    const areas = [_]Area{
        .{ .left = 0, .right = 20, .top = 0, .bottom = 50, .side = .left },
        .{ .left = 70, .right = 100, .top = 10, .bottom = 30, .side = .right },
    };
    try testing.expectEqual(Room{ .left = 20, .right = 100, .has_beside = true }, room(&areas, 0, 10, 0, 100));
    try testing.expectEqual(Room{ .left = 20, .right = 70, .has_beside = true }, room(&areas, 5, 15, 0, 100));
    try testing.expectEqual(Room{ .left = 0, .right = 100, .has_beside = false }, room(&areas, 50, 60, 0, 100));
    // A stretch of no height is a line through its top.
    try testing.expectEqual(Room{ .left = 20, .right = 70, .has_beside = true }, room(&areas, 10, 10, 0, 100));
    try testing.expectEqual(30, below(&areas, 5, 15));
    try testing.expectEqual(null, below(&areas, 50, 60));
}
