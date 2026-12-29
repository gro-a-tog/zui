//! Floats and `clear`, as CSS 2.2 §9.5 places them in a block formatting
//! context. A float's margin box is an `Area`, and the floats of one context
//! are a list of areas in declaration order. `place` puts the next float
//! (§9.5.1), `room` gives what the floats leave a line box, and `clearance`
//! where a box that clears goes (§9.5.2). Each is O(n) in the list.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const flow = @import("flow.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");

pub const Shape = @import("float_shape.zig").Shape;
pub const Shapes = @import("float_shape.zig").Shapes;

/// The margin box of a placed float.
pub const Area = struct {
    left: f32,
    right: f32,
    top: f32,
    bottom: f32,
    /// The side it floats to, which is never `none`.
    side: style.Float,
    /// What lines wrap around where that is not the margin box.
    shape: Shape.Ref = .none,

    /// Whether it stands beside some of the stretch from `top` down to
    /// `bottom`. A stretch of no height is a line through `top`, and a float
    /// of no height or no width stands beside nothing.
    pub fn isBeside(area: Area, top: f32, bottom: f32) bool {
        return area.right > area.left and area.bottom > top and area.top < @max(bottom, top + tolerance);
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
            .shape = area.shape,
        };
    }

    /// The left and the right edge of its shape beside the stretch from `top`
    /// down to `bottom`, or null where the shape leaves that all of the room.
    /// Lines ask in device pixels, and the edges are on the nearest ones, so
    /// that the curve of a shape puts no text between two. Out of line, as few
    /// floats have a shape.
    noinline fn shapeEdges(area: Area, top: f32, bottom: f32) ?[2]f32 {
        const shape = area.shape.at.?;
        const scale = area.shapeScale();
        const left, const right = shape.reach((top - area.top) / scale, (@max(bottom, top + tolerance) - area.top) / scale) orelse return null;
        const is_beside = if (area.side == .left) right > 0 else left < shape.size.w;
        return if (is_beside) .{ @round(area.left + left * scale), @round(area.left + right * scale) } else null;
    }

    /// How large a pixel of its shape is in it.
    fn shapeScale(area: Area) f32 {
        return (area.bottom - area.top) / area.shape.at.?.size.h;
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
/// CSS 2.2 section 9.5 shortens a line box beside them, where each has the
/// edges of its shape (css-shapes-1 §shape-outside-property). O(n).
pub fn room(areas: []const Area, top: f32, bottom: f32, left: f32, right: f32) Room {
    return roomBeside(.shapes, areas, top, bottom, left, right);
}

/// `room` for a float and for a box that starts a formatting context, which
/// stand clear of the margin boxes of the floats whatever their shapes
/// (css-shapes-1 §relation-to-box-model-and-float-behavior). O(n).
pub fn roomForBox(areas: []const Area, top: f32, bottom: f32, left: f32, right: f32) Room {
    return roomBeside(.margin_boxes, areas, top, bottom, left, right);
}

/// What of the floats something stands clear of.
const Edges = enum { shapes, margin_boxes };

inline fn roomBeside(comptime edges: Edges, areas: []const Area, top: f32, bottom: f32, left: f32, right: f32) Room {
    var result: Room = .{ .left = left, .right = right, .has_beside = false };
    for (areas) |area| {
        if (!area.isBeside(top, bottom)) continue;
        var across: [2]f32 = .{ area.left, area.right };
        if (edges == .shapes and area.shape.at != null) across = area.shapeEdges(top, bottom) orelse continue;
        result.has_beside = true;
        switch (area.side) {
            .left => result.left = @max(result.left, across[1]),
            .right => result.right = @min(result.right, across[0]),
            .none => unreachable,
        }
    }
    return result;
}

/// Where the first of the floats of `areas` beside the stretch from `top`
/// down to `bottom` ends, which is below `top`, or null when none stands
/// beside it. A shape may leave more room anywhere down it, so beside one it
/// is a pixel of layout further down, as browsers have it. O(n).
pub fn below(areas: []const Area, top: f32, bottom: f32) ?f32 {
    return belowBeside(.shapes, areas, top, bottom);
}

/// `below` for what `roomForBox` gives its room.
pub fn belowForBox(areas: []const Area, top: f32, bottom: f32) ?f32 {
    return belowBeside(.margin_boxes, areas, top, bottom);
}

inline fn belowBeside(comptime edges: Edges, areas: []const Area, top: f32, bottom: f32) ?f32 {
    var result: ?f32 = null;
    for (areas) |area| {
        if (!area.isBeside(top, bottom)) continue;
        var end = area.bottom;
        if (edges == .shapes and area.shape.at != null) {
            if (area.shapeEdges(top, bottom) == null) continue;
            end = @min(end, top + area.shapeScale());
        }
        result = if (result) |found| @min(found, end) else end;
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
/// - It goes as high as it fits (rule 8) beside the floats of its whole
///   height, clear of those of its own side (rule 2) and of the other
///   (rule 3). Only where one of its own side stands beside it must
///   it end inside the containing block (rule 7).
/// - It goes as far to its side as those let it (rules 1 and 9).
///
/// Asserts that it floats to a side.
pub fn place(areas: []const Area, float: Float, left: f32, right: f32) Area {
    assert(float.side != .none);
    var top = @max(float.top, clearance(areas, float.clear));
    for (areas) |area| top = @max(top, area.top);
    while (true) : (top = belowForBox(areas, top, top + float.height).?) {
        const band = roomForBox(areas, top, top + float.height, -std.math.inf(f32), std.math.inf(f32));
        const x = switch (float.side) {
            .left => left: {
                const x = @max(band.left, left);
                const limit = if (band.left > -std.math.inf(f32)) @min(band.right, right) else band.right;
                if (x + float.width > limit + tolerance) continue;
                break :left x;
            },
            .right => right: {
                const x = @min(band.right, right) - float.width;
                const limit = if (band.right < std.math.inf(f32)) @max(band.left, left) else band.left;
                if (x < limit - tolerance) continue;
                break :right x;
            },
            .none => unreachable,
        };
        return .{ .left = x, .right = x + float.width, .top = top, .bottom = top + float.height, .side = float.side };
    }
}

/// `place` for a float that goes `drop` further down than it says, since the
/// columns around take it over a break.
pub fn placeLower(areas: []const Area, float: Float, left: f32, right: f32, drop: f32) Area {
    const area = place(areas, float, left, right);
    if (drop == 0) return area;
    var lower = float;
    lower.top = area.top + drop;
    return place(areas, lower, left, right);
}

/// What layout keeps for the floats of a tape that has any. Each list keeps
/// its capacity from one layout to the next, so a steady frame allocates
/// nothing.
pub const Scratch = struct {
    /// Whether the tape being laid out has a float in a block container, or
    /// a block container that reads from right to left, which the passes
    /// ask before they look for one.
    is_active: bool = false,
    /// The floats of the block formatting contexts being walked, with x in
    /// the view's coordinates and y from the top of the root's content box.
    /// Those of the walk inside the others come last, from `first`.
    areas: std.ArrayList(Area) = .empty,
    first: usize = 0,
    /// The floats of those contexts whose containers have no place yet.
    waiting: std.ArrayList(flow.Waiting) = .empty,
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
    /// Where the left border edge of each float stood as the pass across
    /// placed what is inside it, by its element.
    starts: std.ArrayList(f32) = .empty,
    /// For each block container, the content box in which the pass across
    /// placed its children.
    boxes: std.ArrayList(ContentBox) = .empty,
    /// For each element, how much further down a float goes than the flow
    /// puts it, where the columns around take it over a break. Empty where
    /// none does.
    drops: std.ArrayList(f32) = .empty,
    /// While `is_asking`, the floats that the paragraph layout measures next
    /// lays its lines out around, from the corner of its content box in
    /// device pixels, of which `scale` make one pixel of layout.
    asked: std.ArrayList(Area) = .empty,
    scale: f32 = 1,
    is_asking: bool = false,
    /// Whether the leaf asked while `is_asking` was a paragraph, which took
    /// the floats. A plain text takes none, and layout places it beside
    /// them.
    is_heard: bool = false,
    /// The paragraph that took the floats last, as an index into the
    /// paragraphs its tape declares.
    heard: u32 = 0,
    /// The texts that no paragraph holds and that the last layout of the
    /// tape cut around the floats beside them, by element of the tape, each
    /// with the floats from the corner of its content box in device pixels
    /// in `text_areas`, so that paint cuts each again as layout did.
    texts: std.ArrayList(Text) = .empty,
    text_areas: std.ArrayList(Area) = .empty,
    /// The shapes that the last layout of the tape gave its floats, and the
    /// border widths of its elements, which place the boxes of a float.
    shapes: Shapes = .empty,
    paints: []const Tape.Paint = &.{},

    /// The content box of a block container across, before the edges of the
    /// container moved to device pixels: how far it starts from the device
    /// pixel of the container's left edge, and its width, which the percents
    /// inside are of.
    pub const ContentBox = struct {
        start: f32,
        width: f32,
    };

    /// A text that layout cut around floats: its element, and its floats as
    /// a stretch of `text_areas`.
    pub const Text = struct {
        node: u32,
        first: u32,
        end: u32,
    };

    /// The floats of the walk inside the others.
    pub fn current(scratch: *const Scratch) []const Area {
        return scratch.areas.items[scratch.first..];
    }

    /// Notes that text `node` is cut around `areas`, over what an earlier
    /// note of the same layout said of it.
    pub fn noteText(scratch: *Scratch, gpa: Allocator, node: u32, areas: []const Area) Allocator.Error!void {
        try scratch.texts.ensureUnusedCapacity(gpa, 1);
        try scratch.text_areas.appendSlice(gpa, areas);
        const end: u32 = @intCast(scratch.text_areas.items.len);
        scratch.texts.appendAssumeCapacity(.{ .node = node, .first = end - @as(u32, @intCast(areas.len)), .end = end });
    }

    /// The floats that the last layout cut text `node` around, or null
    /// when it cut the text at one width. O(n) in the texts it cut around.
    pub fn textAreas(scratch: *const Scratch, node: u32) ?[]const Area {
        var i = scratch.texts.items.len;
        while (i > 0) {
            i -= 1;
            const text = scratch.texts.items[i];
            if (text.node == node) return scratch.text_areas.items[text.first..text.end];
        }
        return null;
    }

    /// Forgets the texts from `first` up to `end` cut around floats, as a layout
    /// of those elements alone starts.
    pub noinline fn forgetTextsIn(scratch: *Scratch, first: u32, end: u32) void {
        for (scratch.texts.items) |*text| {
            if (text.node >= first and text.node < end) text.node = std.math.maxInt(u32);
        }
    }

    /// Forgets the texts cut around floats, and the shapes that the layout
    /// before the last one left, as a layout of the tape starts.
    pub fn forgetTexts(scratch: *Scratch) void {
        scratch.texts.clearRetainingCapacity();
        scratch.text_areas.clearRetainingCapacity();
        scratch.shapes.start();
    }

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.areas.deinit(gpa);
        scratch.waiting.deinit(gpa);
        scratch.roots.deinit(gpa);
        scratch.offsets.deinit(gpa);
        scratch.widths.deinit(gpa);
        scratch.starts.deinit(gpa);
        scratch.boxes.deinit(gpa);
        scratch.drops.deinit(gpa);
        scratch.asked.deinit(gpa);
        scratch.texts.deinit(gpa);
        scratch.text_areas.deinit(gpa);
        scratch.shapes.deinit(gpa);
        scratch.* = undefined;
    }
};

/// The scratch for the floats of the tape that `layout` is of, made where the
/// tape had none.
pub fn scratchOf(layout: *Tape.LayoutScratch) Allocator.Error!*Scratch {
    if (layout.floats) |scratch| return scratch;
    const scratch = try layout.gpa.create(Scratch);
    scratch.* = .{};
    layout.floats = scratch;
    return scratch;
}

const testing = std.testing;

fn testPlace(areas: *std.ArrayList(Area), float: Float, left: f32, right: f32) !Area {
    const area = place(areas.items, float, left, right);
    try areas.append(testing.allocator, area);
    return area;
}

fn expectArea(expected: [4]f32, area: Area) !void {
    try testing.expectEqual(expected, [4]f32{ area.left, area.top, area.right - area.left, area.bottom - area.top });
}

test {
    _ = @import("float_shape.zig");
    _ = @import("float_image.zig");
}

test "lines wrap around the shape of a float, and floats and boxes that start a context stand clear of its margin box (css-shapes-1 §relation-to-box-model-and-float-behavior)" {
    var shapes: Shapes = .empty;
    defer shapes.deinit(testing.allocator);
    const points = [_]style.paint.Position{ .top_left, .{ .x = .share(1), .y = .share(1) }, .{ .x = .{}, .y = .share(1) } };
    const declared: style.FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .polygon = .{ .points = &points } } } } };
    // The left half of a float of 100 by 100 under its falling diagonal, at
    // half its size in the areas of a paragraph.
    const shape = try shapes.of(testing.allocator, &declared, .{ .border = .{ .w = 100, .h = 100 } }, 500);
    var areas = [_]Area{.{ .left = 10, .right = 60, .top = 20, .bottom = 70, .side = .left, .shape = shape }};
    try testing.expectApproxEqAbs(35, room(&areas, 35, 45, 0, 200).left, 0.02);
    try testing.expectEqual(60, roomForBox(&areas, 35, 45, 0, 200).left);
    try expectArea(.{ 60, 20, 30, 10 }, place(&areas, .{ .side = .left, .width = 30, .height = 10, .top = 20 }, 0, 200));
    // It gets no wider past a pixel of layout, and it ends where the box does.
    try testing.expectEqual(35.5, below(&areas, 35, 45).?);
    try testing.expectEqual(70, below(&areas, 69.75, 80).?);
    try testing.expectEqual(70, belowForBox(&areas, 35, 45).?);
    areas[0].side = .right;
    try testing.expectEqual(10, room(&areas, 35, 45, 0, 200).right);
    // The shape of a right float at its left edge leaves lines no less room.
    try testing.expect(room(&areas, 20, 30, 0, 200).has_beside);
}

test "the edge of a curve is on a device pixel beside each line" {
    var shapes: Shapes = .empty;
    defer shapes.deinit(testing.allocator);
    const declared: style.FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .circle = .{} } } } };
    const shape = try shapes.of(testing.allocator, &declared, .{ .border = .{ .w = 100, .h = 100 } }, 500);
    var areas = [_]Area{.{ .left = 0, .right = 100, .top = 0, .bottom = 100, .side = .left, .shape = shape }};
    // 50 and the root of 2100, and of 2400.
    try testing.expectEqual(96, room(&areas, 10, 30, 0, 200).left);
    try testing.expectEqual(99, room(&areas, 20, 40, 0, 200).left);
    areas[0].side = .right;
    try testing.expectEqual(4, room(&areas, 10, 30, 0, 200).right);
}

test "a float stands beside no line where its shape does not reach, on the side that lines are (css-shapes-1 §shape-outside-property)" {
    var shapes: Shapes = .empty;
    defer shapes.deinit(testing.allocator);
    const declared: style.FloatShape = .{ .outside = .{ .shape = .{ .shape = .{ .inset = .{ .top = .share(0.5), .right = .share(1) } } } } };
    const shape = try shapes.of(testing.allocator, &declared, .{ .border = .{ .w = 100, .h = 100 } }, 500);
    var areas = [_]Area{.{ .left = 100, .right = 200, .top = 0, .bottom = 100, .side = .right, .shape = shape }};
    try testing.expectEqual(Room{ .left = 0, .right = 200, .has_beside = false }, room(&areas, 10, 30, 0, 200));
    try testing.expectEqual(null, below(&areas, 10, 30));
    try testing.expectEqual(Room{ .left = 0, .right = 100, .has_beside = true }, room(&areas, 60, 80, 0, 200));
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

test "a float wider than its containing block stays at its side where no float stands beside it (CSS 2.2 §9.5.1)" {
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

const geometry = @import("../geometry.zig");
const Core = @import("../Window.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const Rect = geometry.Rect;

/// A view whose root is a flow root 100 logical pixels wide, with texts in a
/// 16 pixel font, whose glyphs the testing stack makes 8 wide and 12 high on
/// lines 16 apart, and whose content `declare` writes.
fn Flow(comptime declare: fn (ui: *Ui) void) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 100 } });
            defer ui.close(root);
            ui.styleText(.{ .size = 16 });
            declare(ui);
        }
    };
}

fn rectsOf(window: *TestWindow) []const Rect {
    return window.core.tapeOf(Core.root).nodes.items(.rect);
}

fn glyphCorners(window: *TestWindow) ![][2]f32 {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var corners: std.ArrayList([2]f32) = .empty;
    errdefer corners.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == .glyph) try corners.append(testing.allocator, .{ record.rect.x, record.rect.y });
    }
    return corners.toOwnedSlice(testing.allocator);
}

fn box(width: f32, height: f32, extra: style.Box) style.Box {
    var declared = extra;
    declared.width = .{ .fixed = width };
    declared.height = .{ .fixed = height };
    return declared;
}

fn vertical(top: f32, bottom: f32) style.Margin {
    return .{ .top = .{ .fixed = top }, .bottom = .{ .fixed = bottom } };
}

fn declareBeside(ui: *Ui) void {
    ui.close(ui.open(box(30, 20, .{ .float = .left })));
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("aaa bbb ccc ddd eee", .{});
}

test "lines beside a float are shortened to the room it leaves, and lines below it take the whole width (CSS 2.2 9.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareBeside), .{}, .{});
    defer window.deinit();
    try window.frame();
    // Two lines are beside the float, which ends at 20, and have 70 of the
    // 100: "aaa bbb ccc" would be 88.
    const corners = try glyphCorners(&window);
    defer testing.allocator.free(corners);
    try testing.expectEqualSlices([2]f32, &.{
        .{ 30, 0 },  .{ 38, 0 },  .{ 46, 0 },  .{ 62, 0 },  .{ 70, 0 },  .{ 78, 0 },
        .{ 30, 16 }, .{ 38, 16 }, .{ 46, 16 }, .{ 62, 16 }, .{ 70, 16 }, .{ 78, 16 },
        .{ 0, 32 },  .{ 8, 32 },  .{ 16, 32 },
    }, corners);
    try testing.expectEqual(Rect{ .w = 100, .h = 48 }, rectsOf(&window)[0]);
    try testing.expectEqual(Rect{ .w = 30, .h = 20 }, rectsOf(&window)[1]);
}

fn declareNoRoom(ui: *Ui) void {
    ui.close(ui.open(box(80, 20, .{ .float = .left })));
    ui.close(ui.open(box(10, 30, .{ .float = .right })));
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("aaaa bb", .{});
}

test "a line with no room for its first word beside the floats moves down past them (CSS 2.2 9.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareNoRoom), .{}, .{});
    defer window.deinit();
    try window.frame();
    // Beside both floats 10 is left, and "aaaa" is 32. Below the left one,
    // 90 is left beside the right one, which holds the whole line.
    const corners = try glyphCorners(&window);
    defer testing.allocator.free(corners);
    try testing.expectEqualSlices([2]f32, &.{ .{ 0, 20 }, .{ 8, 20 }, .{ 16, 20 }, .{ 24, 20 }, .{ 40, 20 }, .{ 48, 20 } }, corners);
    try testing.expectEqual(36, rectsOf(&window)[3].h);
}

fn declarePlainBeside(ui: *Ui) void {
    ui.close(ui.open(box(30, 20, .{ .float = .left })));
    ui.write("aaa bbb ccc", .{ .wrap = .words });
}

fn declarePlainBelow(ui: *Ui) void {
    ui.close(ui.open(box(80, 20, .{ .float = .left })));
    ui.write("aaa bbb", .{ .wrap = .none });
}

test "a text written straight into a block stands beside a float, and one with no room beside it goes below (CSS 2.2 9.5)" {
    {
        var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declarePlainBeside), .{}, .{});
        defer window.deinit();
        try window.frame();
        // The 70 beside the float holds "aaa bbb", and "ccc" wraps to a
        // second line, which the float still stands beside. The text's box
        // takes the whole width, and each row starts beside the float.
        const corners = try glyphCorners(&window);
        defer testing.allocator.free(corners);
        try testing.expectEqualSlices([2]f32, &.{
            .{ 30, 0 },  .{ 38, 0 },  .{ 46, 0 },  .{ 62, 0 }, .{ 70, 0 }, .{ 78, 0 },
            .{ 30, 16 }, .{ 38, 16 }, .{ 46, 16 },
        }, corners);
        try testing.expectEqual(Rect{ .w = 100, .h = 32 }, rectsOf(&window)[2]);
    }
    {
        var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declarePlainBelow), .{}, .{});
        defer window.deinit();
        try window.frame();
        // "aaa bbb" does not wrap and is 56 wide, where 20 is left.
        try testing.expectEqual(Rect{ .y = 20, .w = 100, .h = 16 }, rectsOf(&window)[2]);
        try testing.expectEqual(36, rectsOf(&window)[0].h);
    }
}

fn declarePlainUnder(ui: *Ui) void {
    ui.close(ui.open(box(30, 20, .{ .float = .left })));
    ui.write("aaa bbb ccc ddd eee fff ggg", .{ .wrap = .words });
}

test "a text written straight into a block cuts each row in the room beside it, and the rows below the float take the whole width (CSS 2.2 9.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declarePlainUnder), .{}, .{});
    defer window.deinit();
    try window.frame();
    // The float ends at 20, so the rows at 0 and 16 have the 70 beside it,
    // and the row at 32 has all 100, which holds "eee fff ggg".
    const corners = try glyphCorners(&window);
    defer testing.allocator.free(corners);
    try testing.expectEqualSlices([2]f32, &.{
        .{ 30, 0 },  .{ 38, 0 },  .{ 46, 0 },  .{ 62, 0 },  .{ 70, 0 },  .{ 78, 0 },
        .{ 30, 16 }, .{ 38, 16 }, .{ 46, 16 }, .{ 62, 16 }, .{ 70, 16 }, .{ 78, 16 },
        .{ 0, 32 },  .{ 8, 32 },  .{ 16, 32 }, .{ 32, 32 }, .{ 40, 32 }, .{ 48, 32 },
        .{ 64, 32 }, .{ 72, 32 }, .{ 80, 32 },
    }, corners);
    try testing.expectEqual(Rect{ .w = 100, .h = 48 }, rectsOf(&window)[2]);
}

fn declareOwnFloat(ui: *Ui) void {
    ui.close(ui.open(box(10, 10, .{ .float = .left })));
    {
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.close(ui.open(box(30, 40, .{ .float = .right })));
        ui.write("aa", .{});
    }
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("bbb ccc ddd", .{});
}

test "a float among a paragraph's runs floats in the paragraph's block formatting context, and the paragraph after it goes around it (CSS 2.2 9.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareOwnFloat), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // The right float stands at the top of the first paragraph's line,
    // beside the left float before it, and runs past that paragraph.
    try testing.expectEqual(Rect{ .x = 70, .w = 30, .h = 40 }, rects[4]);
    // The second paragraph starts at 16, and its lines end at 70 until the
    // float's bottom at 40: "bbb ccc" fits there and "ddd" goes on.
    const corners = try glyphCorners(&window);
    defer testing.allocator.free(corners);
    try testing.expectEqualSlices([2]f32, &.{
        .{ 10, 0 },  .{ 18, 0 },
        .{ 0, 16 },  .{ 8, 16 },
        .{ 16, 16 }, .{ 32, 16 },
        .{ 40, 16 }, .{ 48, 16 },
        .{ 0, 32 },  .{ 8, 32 },
        .{ 16, 32 },
    }, corners);
    try testing.expectEqual(48, rects[0].h);
}

fn declareOnlyOwnFloat(ui: *Ui) void {
    {
        const p = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(p);
        ui.write("aa", .{});
        ui.close(ui.open(box(30, 40, .{ .float = .right })));
    }
    ui.close(ui.open(.{ .display = .flow_root, .height = .{ .fixed = 10 } }));
}

fn declareHeldFloat(ui: *Ui) void {
    {
        const p = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(p);
        const part = ui.open(.{ .display = .inline_block });
        defer ui.close(part);
        ui.write("aa", .{});
        ui.close(ui.open(box(30, 40, .{ .float = .right })));
    }
    ui.close(ui.open(.{ .display = .flow_root, .height = .{ .fixed = 10 } }));
}

test "a paragraph is no taller for the only float of its block formatting context, which is on its lines (CSS 2.2 §9.5)" {
    {
        var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareOnlyOwnFloat), .{}, .{});
        defer window.deinit();
        try window.frame();
        const rects = rectsOf(&window);
        try testing.expectEqual(16, rects[2].h);
        // What comes after it stands under its line, beside the float.
        try testing.expectEqual(Rect{ .y = 16, .w = 70, .h = 10 }, rects[rects.len - 1]);
        // The root holds the float.
        try testing.expectEqual(40, rects[0].h);
    }
    // One in an inline block stands on no line of the paragraph.
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareHeldFloat), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(rects[2].h, rects[rects.len - 1].y);
    try testing.expectEqual(100, rects[rects.len - 1].w);
}

fn declareAlignedInColumn(ui: *Ui) void {
    const column = ui.open(.{ .display = .block, .height = .{ .fixed = 100 }, .lengths = &.{ .columns = .{ .column_count = 1, .column_fill = .auto } } });
    defer ui.close(column);
    const aligned = ui.open(.{ .display = .block, .align_content = .center });
    defer ui.close(aligned);
    {
        const p = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(p);
        ui.write("aa", .{});
        ui.close(ui.open(box(30, 40, .{ .float = .left })));
    }
    const p = ui.openParagraph(.{ .display = .block }, .{});
    defer ui.closeParagraph(p);
    ui.write("bb", .{});
}

test "a block in a column that aligns its content lays its lines out beside the floats on the lines before (CSS 2.2 §9.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareAlignedInColumn), .{}, .{});
    defer window.deinit();
    try window.frame();
    const corners = try glyphCorners(&window);
    defer testing.allocator.free(corners);
    try testing.expectEqualSlices([2]f32, &.{ .{ 30, 0 }, .{ 38, 0 }, .{ 30, 16 }, .{ 38, 16 } }, corners);
}

fn declareWideFloat(ui: *Ui) void {
    const p = ui.openParagraph(.{ .width = .fill }, .{});
    defer ui.closeParagraph(p);
    ui.write("aa ", .{});
    const wide = ui.open(.{ .float = .left, .display = .flow_root });
    ui.write("bbb ccc ddd eee", .{ .wrap = .words });
    ui.close(wide);
    ui.write("ff", .{});
}

test "a float among a paragraph's runs shrinks to fit the paragraph's width, and its text wraps there (CSS 2.2 10.3.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareWideFloat), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // Its text is 120 wide on one line, and the paragraph 100: the float
    // takes the 100, its text wraps after "ddd", and it goes below the
    // line of "aa", which "ff" ends.
    try testing.expectEqual(Rect{ .y = 16, .w = 100, .h = 32 }, rects[4]);
    try testing.expectEqual(Rect{ .y = 16, .w = 100, .h = 32 }, rects[5]);
    try testing.expectEqual(Rect{ .x = 24, .w = 16, .h = 16 }, rects[6]);
    // A second frame keeps the float as it was.
    try window.frame();
    try testing.expectEqual(Rect{ .y = 16, .w = 100, .h = 32 }, rectsOf(&window)[4]);
}

fn declareFloatsInFloat(ui: *Ui) void {
    const p = ui.openParagraph(.{ .float = .left }, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(box(20, 10, .{ .float = .right })));
    ui.close(ui.open(box(10, 10, .{ .float = .right })));
    ui.close(ui.open(box(15, 20, .{ .float = .left })));
    ui.write("bbbbb\ncccccccc", .{});
}

test "a paragraph that shrinks to fit holds its lines beside its floats on both sides (CSS 2.2 10.3.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareFloatsInFloat), .{}, .{});
    defer window.deinit();
    for (0..2) |_| {
        try window.frame();
        const rects = rectsOf(&window);
        // The left float is beside the second line too, and the right ones end
        // above it, so that the first line is the wider.
        try testing.expectEqual(Rect{ .w = 15 + 40 + 10 + 20, .h = 32 }, rects[1]);
        try testing.expectEqual(Rect{ .x = 65, .w = 20, .h = 10 }, rects[3]);
        try testing.expectEqual(Rect{ .x = 55, .w = 10, .h = 10 }, rects[4]);
        try testing.expectEqual(Rect{ .w = 15, .h = 20 }, rects[5]);
    }
}

fn declareAfterForcedBreak(ui: *Ui) void {
    ui.styleText(.{ .size = 16, .spacing = &.{ .text_indent = .{ .length = .pixels(8) } } });
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("aa\n", .{});
    ui.close(ui.open(box(30, 10, .{ .float = .left })));
    ui.close(ui.open(box(90, 20, .{ .display = .inline_block })));
}

test "a float after a forced break ends no line before the atomic inline after it (css-text-3 5.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareAfterForcedBreak), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(Rect{ .y = 16, .w = 30, .h = 10 }, rects[4]);
    // It does not fit beside the float, so its line goes below it.
    try testing.expectEqual(Rect{ .y = 26, .w = 90, .h = 20 }, rects[5]);
}

fn declareFloatInInlineBlock(ui: *Ui) void {
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("aa", .{});
    const block = ui.open(.{ .display = .inline_block });
    defer ui.close(block);
    ui.close(ui.open(box(8, 8, .{ .float = .left })));
    ui.close(ui.open(box(20, 20, .{ .display = .block })));
}

test "a float inside an atomic inline paints once, with it (CSS 2.2 Appendix E)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareFloatInInlineBlock), .{}, .{});
    defer window.deinit();
    try window.frame();
    const scratch = window.core.tapeOf(Core.root).positionScratch().?;
    var count: usize = 0;
    for (scratch.steps.items) |step| count += @intFromBool(step.kind == .own and step.index == 5);
    try testing.expectEqual(1, count);
    try testing.expect(scratch.rank.items[4] < scratch.rank.items[5]);
}

fn declareInlineBlockInFloat(ui: *Ui) void {
    const p = ui.openParagraph(.{ .float = .left }, .{});
    defer ui.closeParagraph(p);
    ui.write("a", .{});
    const block = ui.openParagraph(.{ .display = .inline_block }, .{});
    defer ui.closeParagraph(block);
    ui.write("bbb ccc ddd eee", .{});
}

test "the least width of a float has the inline block in it at its own least (CSS 2.2 10.3.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareInlineBlockInFloat), .{}, .{});
    defer window.deinit();
    // The inline block is 120 wide on one line and the content box 100, which
    // the float and the inline block on its second line both take.
    for (0..2) |_| {
        try window.frame();
        try testing.expectEqual(Rect{ .w = 100, .h = 48 }, rectsOf(&window)[1]);
        try testing.expectEqual(Rect{ .y = 16, .w = 100, .h = 32 }, rectsOf(&window)[4]);
    }
}

/// An icon as wide as it is tall, which the testing stack draws as solid
/// coverage.
const square_icon: @import("../icon.zig").Icon = .{ .tvg = "", .width = 24, .height = 24, .id = 0x5a };

fn declareTallLine(ui: *Ui) void {
    ui.close(ui.open(box(20, 40, .{ .float = .left })));
    ui.close(ui.open(box(20, 10, .{ .float = .right, .clear = .left })));
    const p = ui.openParagraph(.{}, .{ .text_align = .right });
    defer ui.closeParagraph(p);
    ui.write("aaaaaaaaa", .{});
    ui.icon(square_icon, .{ .size = 40 });
}

test "a line taller than the strut is shortened beside every float its height reaches (CSS 2.2 9.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareTallLine), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // The right float clears the left one, from 40 to 50. The icon goes to
    // the second line, from 16 to 60 with its 40 above the baseline, which
    // reaches the right float: its room is from 20 to 80, where the strut
    // alone would reach 100.
    try testing.expectEqual(Rect{ .y = 40, .x = 80, .w = 20, .h = 10 }, rects[2]);
    try testing.expectEqual(Rect{ .x = 40, .y = 16, .w = 40, .h = 40 }, rects[6]);
}

const float_blue: geometry.Color = .rgb(0x3b82f6);
const block_green: geometry.Color = .rgb(0x86efac);

fn declareUnderText(ui: *Ui) void {
    ui.close(ui.open(box(60, 40, .{ .float = .left, .margin = .{ .right = .{ .fixed = -30 } }, .background = float_blue })));
    ui.close(ui.open(box(100, 10, .{ .display = .block, .background = block_green })));
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("aaa", .{});
}

test "a float paints over the backgrounds of the blocks after it and under their text (CSS 2.2 Appendix E, steps 4, 5 and 7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareUnderText), .{}, .{});
    defer window.deinit();
    try window.frame();
    // The float's margin box ends at 30, so the paragraph's line starts
    // there, over the float's right half.
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var green: ?usize = null;
    var blue: ?usize = null;
    var glyph: ?usize = null;
    for (records, 0..) |record, i| {
        if (record.kind == .quad and std.meta.eql(record.color, block_green)) green = i;
        if (record.kind == .quad and std.meta.eql(record.color, float_blue)) blue = i;
        if (record.kind == .glyph and glyph == null) glyph = i;
    }
    try testing.expectEqual(30, records[glyph.?].rect.x);
    try testing.expect(green.? < blue.?);
    try testing.expect(blue.? < glyph.?);
}

/// Blocks in flow, which overlap a float where nothing clears it, where a
/// flex container would start a formatting context and stand clear of it.
fn declareClearance(ui: *Ui) void {
    ui.close(ui.open(box(100, 10, .{ .display = .block, .margin = vertical(0, 20) })));
    ui.close(ui.open(box(20, 50, .{ .float = .left })));
    ui.close(ui.open(box(100, 10, .{ .display = .block, .clear = .left, .margin = vertical(10, 15) })));
    ui.close(ui.open(box(100, 10, .{ .display = .block, .margin = vertical(5, 0) })));
    ui.close(ui.open(box(20, 20, .{ .float = .right })));
    ui.close(ui.open(box(100, 10, .{ .display = .block, .clear = .both, .margin = vertical(40, 0) })));
}

test "a block that clears goes below the floats it names, and its margin then collapses with nothing before it (CSS 2.2 9.5.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareClearance), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // The float stands where an empty block would: after the margin of 20.
    try testing.expectEqual(Rect{ .y = 30, .w = 20, .h = 50 }, rects[2]);
    // Without clearance the block would be at 30, beside the float, so it
    // goes to the float's bottom at 80, and the margins after it collapse
    // into 15.
    try testing.expectEqual(Rect{ .y = 80, .w = 100, .h = 10 }, rects[3]);
    try testing.expectEqual(Rect{ .y = 105, .w = 100, .h = 10 }, rects[4]);
    // The right float starts at 115 and ends at 135, and the block's margin
    // of 40 already takes it to 155: no clearance.
    try testing.expectEqual(Rect{ .x = 80, .y = 115, .w = 20, .h = 20 }, rects[5]);
    try testing.expectEqual(Rect{ .y = 155, .w = 100, .h = 10 }, rects[6]);
    try testing.expectEqual(165, rects[0].h);
}

/// A float 50 high, an empty block with margins that clears it, and a block
/// after it.
fn declareEmptyCleared(ui: *Ui) void {
    ui.close(ui.open(box(20, 50, .{ .float = .left })));
    ui.close(ui.open(.{ .display = .block, .clear = .left, .margin = vertical(10, 30) }));
    ui.close(ui.open(box(100, 10, .{ .display = .block, .margin = vertical(5, 0) })));
}

test "an empty block that clears keeps its top margin above its border edge, and the next block's margin collapses with it (CSS 2.2 8.3.1, 9.5.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareEmptyCleared), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // Its top margin of 10 leaves the empty block beside the float, so
    // clearance of 40 puts it at the float's bottom. The margins of 10, 30
    // and 5 collapse into one that starts below the clearance.
    try testing.expectEqual(50, rects[2].y);
    try testing.expectEqual(Rect{ .y = 70, .w = 100, .h = 10 }, rects[3]);
    try testing.expectEqual(80, rects[0].h);
}

/// A block whose bottom margin is 40, around a block 10 high, a float 30
/// high and an empty block that clears it with a margin of 20, and a block
/// after the first.
fn declareEmptyClearedLast(ui: *Ui) void {
    {
        const around = ui.open(.{ .display = .block, .margin = vertical(0, 40) });
        defer ui.close(around);
        ui.close(ui.open(box(100, 10, .{ .display = .block })));
        ui.close(ui.open(box(20, 30, .{ .float = .left })));
        ui.close(ui.open(.{ .display = .block, .clear = .left, .margin = vertical(20, 0) }));
    }
    ui.close(ui.open(box(100, 10, .{ .display = .block })));
}

test "the margin of an empty block that clears collapses with no bottom margin of the block around it (CSS 2.2 8.3.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareEmptyClearedLast), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // The float goes from 10 to 40, and the empty block's border edge to
    // its bottom, where the block around them ends: its own margin of 40
    // starts there. Collapsed with the empty block's it would start at 20,
    // where that margin does.
    try testing.expectEqual(40, rects[4].y);
    try testing.expectEqual(40, rects[1].h);
    try testing.expectEqual(80, rects[5].y);
}

/// A block cut to 15 high around a float and a child 20 high over a margin
/// of 50, a block after it, and the same with a maximum that cuts nothing.
fn declareCut(ui: *Ui) void {
    for ([_]f32{ 15, 40 }) |most| {
        {
            const around = ui.open(.{ .display = .block, .max_height = .{ .fixed = most } });
            defer ui.close(around);
            ui.close(ui.open(box(20, 5, .{ .float = .left })));
            ui.close(ui.open(box(100, 20, .{ .display = .block, .margin = vertical(0, 50) })));
        }
        ui.close(ui.open(box(100, 10, .{ .display = .block })));
    }
}

test "a maximum that cuts a block beside a float keeps its last child's margin inside (CSS 2.2 8.3.1, 10.7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareCut), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(15, rects[1].h);
    try testing.expectEqual(15, rects[4].y);
    try testing.expectEqual(20, rects[5].h);
    try testing.expectEqual(25 + 20 + 50, rects[8].y);
}

fn declareContained(ui: *Ui) void {
    {
        const own = ui.open(.{ .display = .flow_root, .padding = .all(5) });
        defer ui.close(own);
        ui.close(ui.open(box(20, 30, .{ .float = .left })));
    }
    {
        const plain = ui.open(.{ .display = .block, .padding = .{ .left = 10 } });
        defer ui.close(plain);
        ui.close(ui.open(box(20, 40, .{ .float = .left, .margin = .{ .left = .{ .fixed = 3 } } })));
    }
    ui.close(ui.open(box(30, 10, .{ .float = .left })));
    const holder = ui.open(.{ .display = .block, .float = .right, .padding = .all(2) });
    defer ui.close(holder);
    ui.close(ui.open(box(10, 15, .{ .float = .left })));
    ui.close(ui.open(box(10, 25, .{ .float = .left })));
}

test "a flow root and a float grow to hold their floats, and a block in flow holds none (CSS 2.2 10.6.7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareContained), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(Rect{ .w = 100, .h = 40 }, rects[1]);
    try testing.expectEqual(Rect{ .x = 5, .y = 5, .w = 20, .h = 30 }, rects[2]);
    // The block in flow has no height, and its float goes to the left of
    // its content box, with its margin, and reaches past it.
    try testing.expectEqual(Rect{ .y = 40, .w = 100, .h = 0 }, rects[3]);
    try testing.expectEqual(Rect{ .x = 13, .y = 40, .w = 20, .h = 40 }, rects[4]);
    // The next float stands beside that one, in the same context.
    try testing.expectEqual(Rect{ .x = 33, .y = 40, .w = 30, .h = 10 }, rects[5]);
    // A float shrinks to fit its floats side by side, grows to hold them,
    // and what is inside it moves with it.
    try testing.expectEqual(Rect{ .x = 76, .y = 40, .w = 24, .h = 29 }, rects[6]);
    try testing.expectEqual(Rect{ .x = 78, .y = 42, .w = 10, .h = 15 }, rects[7]);
    try testing.expectEqual(Rect{ .x = 88, .y = 42, .w = 10, .h = 25 }, rects[8]);
    try testing.expectEqual(80, rects[0].h);
}

fn declareInFlex(ui: *Ui) void {
    const row = ui.open(.{ .direction = .row });
    defer ui.close(row);
    ui.close(ui.open(box(20, 10, .{})));
    ui.close(ui.open(box(30, 10, .{ .float = .right })));
}

test "a child of a flex container does not float" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareInFlex), .{}, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(Rect{ .x = 20, .w = 30, .h = 10 }, rectsOf(&window)[3]);
}

test "a warm frame of floats and a paragraph around them allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Flow(declareBeside), .{}, .{});
    defer window.deinit();
    try window.frame();
    // The second frame is the first to fill the second of the tape's two
    // lists of texts, so the third is the first steady one.
    window.invalidate();
    try window.frame();
    const before = failing;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    const corners = try glyphCorners(&window);
    defer testing.allocator.free(corners);
    try testing.expectEqual([2]f32{ 30, 0 }, corners[0]);
    try testing.expectEqual([2]f32{ 0, 32 }, corners[12]);
}

/// A view like `Flow(declareBeside)` whose float comes and goes with
/// `has_float`.
const Toggled = struct {
    pub const Props = struct { has_float: *const bool };

    pub fn render(_: *Toggled, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 100 } });
        defer ui.close(root);
        ui.styleText(.{ .size = 16 });
        if (props.has_float.*) ui.close(ui.open(box(30, 20, .{ .float = .left })));
        const p = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(p);
        ui.write("aaa bbb ccc ddd eee", .{});
    }
};

fn paragraphLayouts(window: *TestWindow) u32 {
    return window.core.tapeOf(Core.root).paragraphScratch().?.kept.items[0].layouts;
}

test "a frame in which nothing moved lays no line out again, and a paragraph whose float goes is laid out without it in the same frame" {
    var has_float = true;
    var window: TestWindow = try .init(testing.allocator, testing.io, Toggled, .{ .has_float = &has_float }, .{});
    defer window.deinit();
    try window.frame();
    const layouts = paragraphLayouts(&window);
    window.invalidate();
    try window.frame();
    try testing.expectEqual(layouts, paragraphLayouts(&window));
    try testing.expectEqual(48, rectsOf(&window)[0].h);

    has_float = false;
    window.invalidate();
    try window.frame();
    // "aaa bbb ccc" fits the whole width: two lines.
    const corners = try glyphCorners(&window);
    defer testing.allocator.free(corners);
    try testing.expectEqual([2]f32{ 0, 0 }, corners[0]);
    try testing.expectEqual([2]f32{ 0, 16 }, corners[9]);
    try testing.expectEqual(32, rectsOf(&window)[0].h);
}

fn declareAvoiding(ui: *Ui) void {
    ui.close(ui.open(box(30, 20, .{ .float = .left })));
    {
        const narrowed = ui.open(.{ .display = .flow_root });
        defer ui.close(narrowed);
        ui.close(ui.open(.{ .height = .{ .fixed = 10 }, .width = .fill }));
    }
    ui.close(ui.open(box(80, 5, .{ .display = .flow_root })));
}

test "a box that starts a block formatting context stands clear of the floats beside it (CSS 2.2 9.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareAvoiding), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // Its width is `auto`, so it narrows to the 70 beside the float, and
    // what is inside it with it.
    try testing.expectEqual(Rect{ .x = 30, .w = 70, .h = 10 }, rects[2]);
    try testing.expectEqual(Rect{ .x = 30, .w = 70, .h = 10 }, rects[3]);
    // 80 does not fit beside the float, so it goes below it.
    try testing.expectEqual(Rect{ .y = 20, .w = 80, .h = 5 }, rects[4]);
    try testing.expectEqual(25, rects[0].h);
}

/// A block that a float and then a block with a margin begin, and one whose
/// second block clears the float.
fn declareWaiting(ui: *Ui) void {
    {
        const around = ui.open(.{ .display = .block, .margin = vertical(5, 0) });
        defer ui.close(around);
        ui.close(ui.open(box(20, 10, .{ .float = .left })));
        ui.close(ui.open(box(100, 10, .{ .display = .block, .margin = vertical(30, 0) })));
    }
    {
        const around = ui.open(.{ .display = .block });
        defer ui.close(around);
        ui.close(ui.open(box(20, 40, .{ .float = .left })));
        ui.close(ui.open(box(100, 10, .{ .display = .block, .clear = .left, .margin = vertical(200, 0) })));
    }
}

test "a float before the first line of its container moves with the margins that collapse there (CSS 2.2 8.3.1, 9.5.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareWaiting), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(30, rects[1].y);
    try testing.expectEqual(Rect{ .y = 30, .w = 20, .h = 10 }, rects[2]);
    try testing.expectEqual(Rect{ .y = 30, .w = 100, .h = 10 }, rects[3]);
    // The margin of 200 would move the float with the block, so the block
    // has clearance, and stands at the bottom of the float.
    try testing.expectEqual(Rect{ .y = 40, .w = 20, .h = 40 }, rects[5]);
    try testing.expectEqual(Rect{ .y = 80, .w = 100, .h = 10 }, rects[6]);
}

fn declareOverflows(ui: *Ui) void {
    for ([_]bool{ true, false }) |is_clipped| {
        const holder = ui.open(.{ .display = .block, .clip = is_clipped });
        defer ui.close(holder);
        ui.close(ui.open(box(20, 30, .{ .float = .left })));
    }
}

test "a box that hides its overflow holds its floats, and a plain block does not (CSS 2.2 10.6.7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareOverflows), .{}, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(30, rectsOf(&window)[1].h);
    try testing.expectEqual(0, rectsOf(&window)[3].h);
}

/// A block around a float and a flow root with a margin, which fits beside
/// the float and then does not.
fn declareMargins(ui: *Ui) void {
    for ([_]f32{ 60, 90 }) |width| {
        const around = ui.open(.{ .display = .block });
        defer ui.close(around);
        ui.close(ui.open(box(30, 20, .{ .float = .left })));
        ui.close(ui.open(box(width, 10, .{ .display = .flow_root, .margin = vertical(15, 0) })));
    }
}

test "the margin of a box that starts a block formatting context moves the float before it only where the box fits beside it (CSS 2.2 9.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareMargins), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(Rect{ .y = 15, .w = 30, .h = 20 }, rects[2]);
    try testing.expectEqual(Rect{ .x = 30, .y = 15, .w = 60, .h = 10 }, rects[3]);
    // The first float reaches past its container, down to 35, which leaves
    // 70 beside it.
    try testing.expectEqual(Rect{ .x = 30, .y = 25, .w = 30, .h = 20 }, rects[5]);
    try testing.expectEqual(Rect{ .y = 45, .w = 90, .h = 10 }, rects[6]);
}

/// Boxes 40 and 60 wide with margins, each beside a float 30 wide.
fn declareSideMargins(ui: *Ui) void {
    ui.close(ui.open(box(30, 40, .{ .float = .left })));
    ui.close(ui.open(box(40, 10, .{ .display = .flow_root, .margin = .{ .left = .{ .fixed = 50 } } })));
    ui.close(ui.open(box(40, 10, .{ .display = .flow_root, .margin = .{ .left = .{ .fixed = 10 } } })));
    ui.close(ui.open(box(60, 10, .{ .display = .flow_root, .margin = .{ .right = .{ .fixed = 20 } } })));
}

test "a float stands in the margin of a box beside it, and the margin past its end keeps no room (CSS 2.2 9.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareSideMargins), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(Rect{ .x = 50, .w = 40, .h = 10 }, rects[2]);
    try testing.expectEqual(Rect{ .x = 30, .y = 10, .w = 40, .h = 10 }, rects[3]);
    try testing.expectEqual(Rect{ .x = 30, .y = 20, .w = 60, .h = 10 }, rects[4]);
}

/// Boxes of `auto` width with a negative margin, each beside a float 30 wide
/// that ends at 20.
fn declareNegativeMargins(ui: *Ui) void {
    ui.close(ui.open(box(30, 20, .{ .float = .left })));
    for ([_]f32{ -10, -80 }) |right| ui.close(ui.open(.{ .display = .flow_root, .height = .{ .fixed = 10 }, .margin = .{ .right = .{ .fixed = right } } }));
}

test "a negative margin gives a box no room beside a float, and one that adds more width than is there puts the box below it (CSS 2.2 §9.5, §10.3.3)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareNegativeMargins), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(Rect{ .x = 30, .w = 70, .h = 10 }, rects[2]);
    // The margin of 80 makes it at least as wide, and 70 are left.
    try testing.expectEqual(Rect{ .y = 20, .w = 180, .h = 10 }, rects[3]);
}

fn declareShrunk(ui: *Ui) void {
    const holder = ui.open(.{ .display = .block, .float = .left });
    defer ui.close(holder);
    ui.close(ui.open(box(20, 10, .{ .float = .left })));
    ui.close(ui.open(box(10, 10, .{ .float = .right })));
    ui.close(ui.open(box(30, 10, .{ .display = .flow_root, .margin = .{ .left = .{ .fixed = 25 } } })));
    ui.close(ui.open(box(15, 10, .{ .float = .left })));
    ui.close(ui.open(box(40, 10, .{ .display = .block })));
}

test "a box that shrinks to fit makes room for a new formatting context beside the floats before it (css-sizing-3 5.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareShrunk), .{}, .{});
    defer window.deinit();
    try window.frame();
    // The box has 25 before it, of which the float takes 20, and 10 after.
    try testing.expectEqual(65, rectsOf(&window)[1].w);
}

/// Floats of shares that fill a block whose edges are between device pixels,
/// and a box that starts a block formatting context beside such a float.
fn declareShares(ui: *Ui) void {
    inline for (.{ .{ 333.35, 2 }, .{ 200.07, 4 } }) |row| {
        const width, const count = row;
        const around = ui.open(.{ .display = .flow_root, .width = .{ .fixed = width }, .margin = .{ .left = .{ .fixed = 0.3 } } });
        defer ui.close(around);
        for (0..count) |_| ui.close(ui.open(.{ .display = .block, .float = .left, .width = .{ .percent = 1.0 / @as(f32, count) }, .height = .{ .fixed = 10 } }));
    }
    const around = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 333.35 } });
    defer ui.close(around);
    ui.close(ui.open(.{ .display = .block, .float = .left, .width = .{ .percent = 0.5 }, .height = .{ .fixed = 10 } }));
    ui.close(ui.open(.{ .display = .flow_root, .width = .{ .percent = 0.5 }, .height = .{ .fixed = 10 } }));
}

test "the shares of a width that fill their containing block stand beside each other, wherever its edges are on the device pixels (CSS 2.2 §9.5.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareShares), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    for ([_]usize{ 1, 4, 9 }, [_]usize{ 2, 4, 2 }) |around, count| {
        for (rects[around + 1 ..][0..count]) |rect| try testing.expectEqual(rects[around].y, rect.y);
        try testing.expectEqual(10, rects[around].h);
    }
}

/// A float in a block narrower than its context, beside a float outside it.
fn declareOutside(ui: *Ui) void {
    ui.close(ui.open(box(10, 40, .{ .float = .right })));
    const narrow = ui.open(.{ .display = .block, .margin = .{ .right = .{ .fixed = 30 } } });
    defer ui.close(narrow);
    ui.close(ui.open(box(85, 10, .{ .float = .left })));
    ui.close(ui.open(box(95, 10, .{ .float = .left })));
}

test "a float wider than its containing block stands clear of a float on the other side, wherever that is (CSS 2.2 9.5.1 rules 3 and 7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareOutside), .{}, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(Rect{ .w = 85, .h = 10 }, rects[3]);
    try testing.expectEqual(Rect{ .y = 40, .w = 95, .h = 10 }, rects[4]);
}

/// A box as wide as its text beside a float from outside it.
fn declareAsWideAsText(ui: *Ui) void {
    ui.close(ui.open(box(20, 40, .{ .float = .left })));
    const wide = ui.open(.{ .display = .block, .width = .max_content });
    defer ui.close(wide);
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("aaaa", .{});
}

test "the max-content width of a box counts no float from outside it, in any frame (CSS 2.2 §10.3.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareAsWideAsText), .{}, .{});
    defer window.deinit();
    for (0..3) |_| {
        window.invalidate();
        try window.frame();
        try testing.expectEqual(32, rectsOf(&window)[3].w);
        const corners = try glyphCorners(&window);
        defer testing.allocator.free(corners);
        // 12 pixels beside the float hold no "aaaa", which goes below it.
        try testing.expectEqual([2]f32{ 0, 40 }, corners[0]);
    }
}

/// A box as wide as its paragraph, whose second line follows a tall float of
/// its first and holds a float of its own.
fn declareFloatsOfLines(ui: *Ui) void {
    const wide = ui.open(.{ .display = .block, .width = .max_content });
    defer ui.close(wide);
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(box(20, 40, .{ .float = .left })));
    ui.write("aa\nb", .{});
    ui.close(ui.open(box(10, 10, .{ .float = .right })));
}

test "the max-content width counts each float on its own line alone (CSS 2.2 §10.3.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareFloatsOfLines), .{}, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(20 + 2 * 8, rectsOf(&window)[2].w);
}

/// A box as wide as its paragraph, whose indented line stands beside a float.
fn declareIndented(ui: *Ui) void {
    const wide = ui.open(.{ .display = .block, .width = .max_content });
    defer ui.close(wide);
    ui.styleText(.{ .spacing = &.{ .text_indent = .{ .length = .pixels(12) } } });
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(box(20, 40, .{ .float = .left })));
    ui.write("aa", .{});
}

test "the max-content width of a line beside a float counts its indent (css-text-3 §7.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareIndented), .{}, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(20 + 12 + 2 * 8, rectsOf(&window)[2].w);
}

/// A box as wide as the least and one as wide as the most that `words` take
/// under an indent of -24.
fn Outdented(comptime words: []const u8) type {
    return Flow(struct {
        fn declare(ui: *Ui) void {
            for ([_]style.Sizing{ .min_content, .max_content }) |width| {
                const box_node = ui.open(.{ .display = .block, .width = width });
                defer ui.close(box_node);
                ui.styleText(.{ .spacing = &.{ .text_indent = .{ .length = .pixels(-24) } } });
                const p = ui.openParagraph(.{}, .{});
                defer ui.closeParagraph(p);
                ui.write(words, .{});
            }
        }
    }.declare);
}

test "a negative indent narrows the first line, and no width leaves a break untaken or is less than the least (css-sizing-3 §2.1)" {
    inline for (.{ "a b", "aaaa b", "aa bbb b" }, .{ .{ 8, 8 }, .{ 8, 24 }, .{ 24, 40 } }) |words, widths| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Outdented(words), .{}, .{});
        defer window.deinit();
        try window.frame();
        var found: std.ArrayList(f32) = .empty;
        defer found.deinit(testing.allocator);
        const nodes = window.core.tapeOf(Core.root).nodes;
        for (nodes.items(.parent), nodes.items(.rect), 0..) |parent, rect, i| if (parent == 0 and i > 0) try found.append(testing.allocator, rect.w);
        try testing.expectEqualSlices(f32, &widths, found.items);
    }
}

/// A block of each class around a float 30 high.
fn declareContexts(ui: *Ui) void {
    inline for (.{ "hidden", "clip", "plain" }) |name| {
        const holder = ui.open(.{ .classes = comptime &.{.named(name)} });
        defer ui.close(holder);
        ui.close(ui.open(.{ .classes = comptime &.{.named("float")} }));
    }
}

test "from a sheet, hidden overflow starts a block formatting context, and clipped overflow does not (css-overflow-3 §overflow-control)" {
    const sheet =
        \\.hidden, .clip, .plain { display: block }
        \\.hidden { overflow: hidden } .clip { overflow: clip }
        \\.float { float: left; width: 20px; height: 30px }
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Flow(declareContexts), .{}, .{ .sheet = sheet });
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual([3]f32{ 30, 0, 0 }, .{ rects[1].h, rects[3].h, rects[5].h });
}
