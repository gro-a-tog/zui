//! A path that an element follows, as motion-1's `offset-path`,
//! `offset-rotate`, `offset-anchor` and `offset-position` give it, which
//! `offset-distance` places the element along.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const paint = @import("paint.zig");
const shapes = @import("shape.zig");
const Figure = shapes.Figure;
const Point = geometry.Point;
const Rect = geometry.Rect;
const Shape = shapes.Shape;

const Offset = @This();

path: Path,
rotate: Rotation = .{},
/// The point of the element's border box that goes on the path, or null for
/// `auto`, its transform origin.
anchor: ?paint.AnyPosition = null,
/// Where a ray or an oval with no center of its own starts.
position: Start = .normal,

/// CSS's `offset-path`: a line, and the box of the containing block that it
/// is measured in (motion-1 §offset-path-property).
pub const Path = struct {
    line: Line,
    box: shapes.Box = .border_box,

    pub const Line = union(enum) {
        ray: Ray,
        /// The edge of the box itself, with its corners.
        edge,
        shape: Shape,
        /// `path()`, which starts at the element's own corner as every
        /// browser has it, where motion-1 starts it at the box's.
        path: Shape.Path,
    };

    /// Whether a motion between `a` and `b` goes through paths of their kind,
    /// and not from one to the other half way (motion-1 §offset-path-property,
    /// css-shapes-2 §interpolating-shape).
    pub fn isMovable(a: *const Path, b: *const Path) bool {
        if (a.box != b.box) return false;
        if (a.line == .ray and b.line == .ray) return a.line.ray.isMovable(&b.line.ray);
        return (shapeOf(a.line) orelse return false).isMovable(shapeOf(b.line) orelse return false);
    }

    /// `a` and `b`, which `isMovable` says move into each other, each times its
    /// weight, together. What it adds lies in `arena`.
    pub fn sum(arena: Allocator, a: *const Path, a_weight: f32, b: *const Path, b_weight: f32) Allocator.Error!Path {
        if (a.line == .ray) return .{ .box = a.box, .line = .{ .ray = try .sum(arena, &a.line.ray, a_weight, &b.line.ray, b_weight) } };
        const shape: Shape = try .sumIn(arena, &.{ .{ .shape = shapeOf(a.line).?, .weight = a_weight }, .{ .shape = shapeOf(b.line).?, .weight = b_weight } });
        return .{ .box = a.box, .line = if (a.line == .path and b.line == .path) .{ .path = shape.path } else .{ .shape = shape } };
    }

    /// `line` as a shape, which `path()` is where it moves into one, or null for
    /// one that is none.
    fn shapeOf(line: Line) ?Shape {
        return switch (line) {
            .shape => |shape| shape,
            .path => |path| .{ .path = path },
            .ray, .edge => null,
        };
    }
};

/// `ray()`: a line from its start at `angle` degrees clockwise from up, as
/// long as `size` says, a share of which `offset-distance` is.
pub const Ray = struct {
    angle: f32,
    size: Size = .closest_side,
    /// Whether it ends where the element still lies within that length.
    is_contained: bool = false,
    at: ?paint.AnyPosition = null,

    /// How far a ray goes: to the nearest or the farthest side or corner of
    /// the box, or to where it leaves the box (motion-1 §ray-function).
    pub const Size = enum(u3) { closest_side, closest_corner, farthest_side, farthest_corner, sides };

    fn isMovable(a: *const Ray, b: *const Ray) bool {
        if (a.size != b.size or a.is_contained != b.is_contained) return false;
        const from = a.at orelse return b.at == null;
        const to = b.at orelse return false;
        return from.isMovable() and to.isMovable();
    }

    fn sum(arena: Allocator, a: *const Ray, a_weight: f32, b: *const Ray, b_weight: f32) Allocator.Error!Ray {
        var ray = b.*;
        ray.angle = a_weight * a.angle + b_weight * b.angle;
        if (b.at) |at| ray.at = try .sum(arena, a.at.?, a_weight, at, b_weight);
        return ray;
    }

    /// How long it is from `from`, a place in a box of `size`, for an element
    /// whose border box is `own` large.
    fn lengthFrom(ray: Ray, from: Point, size: geometry.Size, own: geometry.Size) f32 {
        const radius: shapes.Radius = switch (ray.size) {
            .closest_side => .closest_side,
            .farthest_side => .farthest_side,
            .closest_corner => .closest_corner,
            .farthest_corner => .farthest_corner,
            .sides => return ray.shortened(ray.toSides(from, size), own),
        };
        return ray.shortened(radius.ofCircle(from, size), own);
    }

    fn shortened(ray: Ray, length: f32, own: geometry.Size) f32 {
        return if (ray.is_contained) @max(length - @max(own.w, own.h) / 2, 0) else length;
    }

    /// The way to where it leaves the box, or 0 from a start outside it. A
    /// start on its edge is inside, as browsers have it.
    fn toSides(ray: Ray, from: Point, size: geometry.Size) f32 {
        if (!(from.x >= 0 and from.y >= 0 and from.x <= size.w and from.y <= size.h)) return 0;
        const way = ray.direction();
        const across = if (way.x > 0) (size.w - from.x) / way.x else if (way.x < 0) from.x / -way.x else std.math.inf(f32);
        const down = if (way.y > 0) (size.h - from.y) / way.y else if (way.y < 0) from.y / -way.y else std.math.inf(f32);
        return @min(across, down);
    }

    fn direction(ray: Ray) Point {
        const radians = std.math.degreesToRadians(ray.angle - 90);
        return .{ .x = @cos(radians), .y = @sin(radians) };
    }
};

/// CSS's `offset-position`.
pub const Start = union(enum) {
    /// The middle of the box.
    normal,
    /// The element's own corner.
    auto,
    at: paint.AnyPosition,
};

/// CSS's `offset-rotate`: along the path's direction, `auto`, or the other
/// way, `reverse`, turned on by `angle` degrees, or by `angle` alone.
pub const Rotation = struct {
    follows: Follows = .auto,
    angle: f32 = 0,

    pub const Follows = enum(u2) { fixed, auto, reverse };
};

/// The place `distance` along the path, a share of which is of its length,
/// for an element that layout put at `own`, in a containing block of `block`
/// (motion-1 §calculating-the-offset-transform).
pub fn placeAt(offset: *const Offset, distance: paint.AnyDistance, own: Rect, block: shapes.Boxes) Figure.Place {
    const box = block.rectOf(offset.path.box);
    const box_size: geometry.Size = .{ .w = box.w, .h = box.h };
    const start: ?paint.Position = switch (offset.position) {
        .normal => null,
        .auto => .{ .x = .pixels(own.x - box.x), .y = .pixels(own.y - box.y) },
        .at => |at| at.in(box_size),
    };
    var started: Shape.Calculated = undefined;
    const figure: Figure = switch (offset.path.line) {
        .ray => |ray| {
            const at = if (ray.at) |own_start| own_start.in(box_size) else start orelse paint.Position.center;
            const from: Point = .{ .x = at.x.resolve(box.w), .y = at.y.resolve(box.h) };
            const way = ray.direction();
            const length = ray.lengthFrom(from, box_size, .{ .w = own.w, .h = own.h });
            const along = distance.resolve(length);
            return .{ .point = .{ .x = box.x + from.x + along * way.x, .y = box.y + from.y + along * way.y }, .direction = ray.angle - 90 };
        },
        .edge => block.figureOf(offset.path.box),
        .path => |path| .of(.{ .path = path }, .{ .x = own.x, .y = own.y }),
        .shape => |shape| if (shape == .calculated) calculated: {
            started = startedAt(shape.calculated.*, start);
            break :calculated .of(.{ .calculated = &started }, box);
        } else .of(startedAt(shape, start), box),
    };
    const length = figure.length();
    const along = distance.resolve(length);
    // Past the end of a path that closes it goes around again.
    return figure.at(if (figure.isClosed() and length > 0) @mod(along, length) else along);
}

/// `shape`, which starts at `start` where it is an oval with no center.
fn startedAt(shape: anytype, start: ?paint.Position) @TypeOf(shape) {
    var started = shape;
    switch (started) {
        inline .circle, .ellipse => |*oval| oval.center = oval.center orelse if (start) |at| if (@TypeOf(shape) == Shape) at else .of(at) else null,
        .inset, .polygon, .path, .calculated => {},
    }
    return started;
}

const testing = std.testing;

fn expectAt(expected: Figure.Place, actual: Figure.Place) !void {
    try testing.expectApproxEqAbs(expected.point.x, actual.point.x, 0.01);
    try testing.expectApproxEqAbs(expected.point.y, actual.point.y, 0.01);
    try testing.expectApproxEqAbs(expected.direction, actual.direction, 0.1);
}

/// A containing block of 200 by 100 with a border of 10 and a padding of 10,
/// and an element in it.
const test_block: shapes.Boxes = .{ .border = .{ .x = 100, .y = 50, .w = 200, .h = 100 }, .widths = .all(10), .insets = .all(20) };
const test_own: Rect = .{ .x = 140, .y = 80, .w = 20, .h = 30 };

test "a ray starts where it says, else where offset-position says, else in the middle of its box (motion-1 §ray-function)" {
    const right: Ray = .{ .angle = 90 };
    const cases = [_]struct { Offset, Point }{
        .{ .{ .path = .{ .line = .{ .ray = right } } }, .{ .x = 200, .y = 100 } },
        .{ .{ .path = .{ .line = .{ .ray = right } }, .position = .auto }, .{ .x = 140, .y = 80 } },
        .{ .{ .path = .{ .line = .{ .ray = right }, .box = .content_box }, .position = .{ .at = .{ .x = .{}, .y = .share(1) } } }, .{ .x = 120, .y = 130 } },
        .{ .{ .path = .{ .line = .{ .ray = .{ .angle = 90, .at = .{ .x = .pixels(5), .y = .pixels(6) } } }, .box = .padding_box }, .position = .auto }, .{ .x = 115, .y = 66 } },
    };
    for (cases) |case| try expectAt(.{ .point = case[1], .direction = 0 }, case[0].placeAt(.{}, test_own, test_block));
}

test "a ray is as long as its size says, and contain takes half the element off it (motion-1 §ray-function)" {
    const at: paint.AnyPosition = .{ .x = .pixels(40), .y = .pixels(30) };
    const cases = [_]struct { Ray, f32 }{
        .{ .{ .angle = 90, .at = at }, 30 },
        .{ .{ .angle = 90, .at = at, .size = .closest_corner }, 50 },
        .{ .{ .angle = 90, .at = at, .size = .farthest_side }, 160 },
        .{ .{ .angle = 90, .at = at, .size = .sides }, 160 },
        .{ .{ .angle = 90, .at = at, .size = .sides, .is_contained = true }, 145 },
        .{ .{ .angle = 90, .at = .{ .x = .pixels(4), .y = .pixels(30) }, .is_contained = true }, -36 },
        .{ .{ .angle = 90, .at = .{ .x = .{}, .y = .pixels(30) }, .size = .sides }, 160 },
        .{ .{ .angle = -90, .at = .{ .x = .{}, .y = .pixels(30) }, .size = .sides }, -40 },
        .{ .{ .angle = 90, .at = .{ .x = .pixels(-4), .y = .pixels(30) }, .size = .sides }, -44 },
    };
    for (cases) |case| {
        const offset: Offset = .{ .path = .{ .line = .{ .ray = case[0] } } };
        const place = offset.placeAt(.share(1), test_own, test_block);
        try testing.expectApproxEqAbs(140 + case[1], place.point.x, 0.01);
    }
}

test "a path that closes goes around again, and one that does not ends (motion-1 §calculating-the-offset-transform)" {
    const edge: Offset = .{ .path = .{ .line = .edge, .box = .padding_box } };
    try expectAt(.{ .point = .{ .x = 110, .y = 60 }, .direction = 0 }, edge.placeAt(.{}, test_own, test_block));
    try expectAt(.{ .point = .{ .x = 290, .y = 70 }, .direction = 90 }, edge.placeAt(.pixels(190 + 2 * (180 + 80)), test_own, test_block));
    try expectAt(.{ .point = .{ .x = 110, .y = 70 }, .direction = -90 }, edge.placeAt(.pixels(-10), test_own, test_block));
    const line: Offset = .{ .path = .{ .line = .{ .path = .{ .commands = &.{ .{ .move = .{ .x = .{}, .y = .{} } }, .{ .line = .{ .x = .pixels(50), .y = .{} } } } } } } };
    try expectAt(.{ .point = .{ .x = 190, .y = 80 }, .direction = 0 }, line.placeAt(.pixels(70), test_own, test_block));
    try expectAt(.{ .point = .{ .x = 140, .y = 80 }, .direction = 0 }, line.placeAt(.pixels(-70), test_own, test_block));
}

test "an oval with no center of its own goes around the offset starting position (motion-1 §offset-path-property)" {
    const shape: Shape = .{ .circle = .{ .radius = .{ .length = .pixels(10) } } };
    var offset: Offset = .{ .path = .{ .line = .{ .shape = shape } }, .position = .auto };
    try expectAt(.{ .point = .{ .x = 150, .y = 80 }, .direction = 90 }, offset.placeAt(.{}, test_own, test_block));
    offset.position = .normal;
    try expectAt(.{ .point = .{ .x = 210, .y = 100 }, .direction = 90 }, offset.placeAt(.{}, test_own, test_block));
}
