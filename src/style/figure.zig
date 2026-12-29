//! A shape placed in a box, in pixels: its bounds, whether a point is
//! inside, and its outline, walked piece by piece or as lines that follow
//! it. It allocates nothing, and points at the lists of the shape it was
//! placed from.

const std = @import("std");
const geometry = @import("../geometry.zig");
const contour = @import("../scene/contour.zig");
const curve = @import("../path/curve.zig");
const shapes = @import("shape.zig");
const paint = @import("paint.zig");
const Shape = shapes.Shape;
const Point = geometry.Point;
const Rect = geometry.Rect;
const Size = geometry.Size;
const Vec2 = contour.Vec2;

pub const Figure = union(enum) {
    /// A rectangle with corners, `insets` inside the box of `corners`. The
    /// insets are zero unless a corner has a shape other than round.
    box: struct { corners: contour.Corners, insets: geometry.Edges = .{} },
    oval: struct { center: Point, radii: Size },
    polygon: struct { shape: Shape.Polygon, on: Basis },
    path: struct { shape: Shape.Path, on: Basis },
    /// One that math functions give lengths, which each walk works out.
    calculated_polygon: struct { shape: Shape.Calculated.Polygon, on: Basis },
    calculated_path: struct { shape: Shape.Calculated.Path, on: Basis },

    /// The box that lengths are measured in, and where it stands.
    pub const Basis = struct {
        origin: Point,
        size: Size,
        scale: f32 = 1,

        /// Where `position`, of a kind that `ShapeOf` has, lies.
        fn place(on: Basis, position: anytype) Point {
            return .{
                .x = on.origin.x + position.x.resolve(on.size.w) * on.scale,
                .y = on.origin.y + position.y.resolve(on.size.h) * on.scale,
            };
        }
    };

    /// `shape` measured in `box`.
    pub fn of(shape: Shape, box: Rect) Figure {
        return switch (shape) {
            .calculated => |calculated| ofCalculated(calculated, box),
            else => ofKind(shape, box),
        };
    }

    /// Out of line, as few shapes have a function.
    noinline fn ofCalculated(shape: *const Shape.Calculated, box: Rect) Figure {
        return ofKind(shape.*, box);
    }

    fn ofKind(shape: anytype, box: Rect) Figure {
        const size: Size = .{ .w = box.w, .h = box.h };
        const is_plain = @TypeOf(shape) == Shape;
        switch (shape) {
            .inset => |inset| {
                var radii: [4]paint.Contour.AnyRadius = undefined;
                for (&radii, inset.radii) |*to, from| to.* = .{ .radius = .{ .x = .pixels(from.x.resolve(box.w)), .y = .pixels(from.y.resolve(box.h)) } };
                return .{ .box = .{ .corners = .init(inset.within(box), .{ .radii = radii }, .{}) } };
            },
            .circle => |circle| {
                const center = inside(circle.center orelse @TypeOf(shape).Place.center, box);
                const radius = @max(circle.radius.ofCircle(center, size), 0);
                return .{ .oval = .{ .center = .{ .x = box.x + center.x, .y = box.y + center.y }, .radii = .{ .w = radius, .h = radius } } };
            },
            .ellipse => |ellipse| {
                const center = inside(ellipse.center orelse @TypeOf(shape).Place.center, box);
                return .{ .oval = .{ .center = .{ .x = box.x + center.x, .y = box.y + center.y }, .radii = .{
                    .w = @max(ellipse.x.ofEllipse(false, center, size), 0),
                    .h = @max(ellipse.y.ofEllipse(true, center, size), 0),
                } } };
            },
            .polygon => |polygon| return @unionInit(Figure, if (is_plain) "polygon" else "calculated_polygon", .{ .shape = polygon, .on = .{ .origin = .{ .x = box.x, .y = box.y }, .size = size } }),
            .path => |path| return @unionInit(Figure, if (is_plain) "path" else "calculated_path", .{ .shape = path, .on = .{ .origin = .{ .x = box.x, .y = box.y }, .size = size } }),
            .calculated => unreachable,
        }
    }

    fn inside(position: anytype, box: Rect) Point {
        return .{ .x = position.x.resolve(box.w), .y = position.y.resolve(box.h) };
    }

    /// Moves the figure to where its box starts at the origin, and returns
    /// where that was.
    pub fn takeOrigin(figure: *Figure) Point {
        const x: *f32, const y: *f32 = switch (figure.*) {
            .box => |*box| .{ &box.corners.rect.x, &box.corners.rect.y },
            .oval => |*oval| .{ &oval.center.x, &oval.center.y },
            inline .polygon, .path, .calculated_polygon, .calculated_path => |*drawn| .{ &drawn.on.origin.x, &drawn.on.origin.y },
        };
        defer {
            x.* = 0;
            y.* = 0;
        }
        return .{ .x = x.*, .y = y.* };
    }

    /// `figure` with the lists it points at copied into `arena`, and with
    /// what a function gives worked out.
    pub fn dupe(figure: Figure, arena: std.mem.Allocator) std.mem.Allocator.Error!Figure {
        var copy = figure;
        switch (copy) {
            .polygon => |*drawn| drawn.shape.points = try arena.dupe(paint.Position, drawn.shape.points),
            .path => |*drawn| drawn.shape.commands = try arena.dupe(Shape.Command, drawn.shape.commands),
            .calculated_polygon => |drawn| {
                const points = try arena.alloc(paint.Position, drawn.shape.points.len);
                for (points, drawn.shape.points) |*to, from| to.* = from.in(drawn.on.size);
                return .{ .polygon = .{ .shape = .{ .points = points, .rule = drawn.shape.rule, .round = .pixels(drawn.shape.round.resolve(shapes.diagonalOf(drawn.on.size))) }, .on = drawn.on } };
            },
            .calculated_path => |drawn| {
                const commands = try arena.alloc(Shape.Command, drawn.shape.commands.len);
                for (commands, drawn.shape.commands) |*to, from| to.* = from.in(drawn.on.size);
                return .{ .path = .{ .shape = .{ .commands = commands, .rule = drawn.shape.rule }, .on = drawn.on } };
            },
            .box, .oval => {},
        }
        return copy;
    }

    /// The edge that is `insets` inside the box of `corners`, or outside it
    /// where an inset is below zero.
    pub fn ofCorners(corners: contour.Corners, insets: geometry.Edges) Figure {
        if (std.meta.eql(insets, .{})) return .{ .box = .{ .corners = corners } };
        for (corners.shapes, corners.radii) |shape, radius| {
            if (radius[0] != 0 and shape != paint.Contour.round and shape != paint.Contour.square) return .{ .box = .{ .corners = corners, .insets = insets } };
        }
        const box = corners.rect;
        var moved = corners;
        moved.rect = .{
            .x = box.x + insets.left,
            .y = box.y + insets.top,
            .w = @max(box.w - insets.left - insets.right, 0),
            .h = @max(box.h - insets.top - insets.bottom, 0),
        };
        for (&moved.radii, 0..) |*radius, corner| {
            if (radius.*[0] == 0) continue;
            const outset: Vec2 = .{
                if (contour.isLeft(corner)) -insets.left else -insets.right,
                if (contour.isTop(corner)) -insets.top else -insets.bottom,
            };
            radius.* = @max(contour.outsetRadius(.{ box.w, box.h }, radius.*, outset), @as(Vec2, @splat(0)));
            if (radius.*[0] == 0 or radius.*[1] == 0) radius.* = @splat(0);
        }
        return .{ .box = .{ .corners = moved } };
    }

    /// `figure` moved by `by`, and then with every length times `scale`
    /// about the origin.
    pub fn placed(figure: Figure, by: Point, scale: f32) Figure {
        var moved = figure;
        switch (moved) {
            .box => |*box| {
                const rect = &box.corners.rect;
                rect.* = .{ .x = (rect.x + by.x) * scale, .y = (rect.y + by.y) * scale, .w = rect.w * scale, .h = rect.h * scale };
                for (&box.corners.radii) |*radius| radius.* *= @splat(scale);
                inline for (@typeInfo(geometry.Edges).@"struct".field_names) |side| @field(box.insets, side) *= scale;
            },
            .oval => |*oval| {
                oval.center = .{ .x = (oval.center.x + by.x) * scale, .y = (oval.center.y + by.y) * scale };
                oval.radii = .{ .w = oval.radii.w * scale, .h = oval.radii.h * scale };
            },
            inline .polygon, .path, .calculated_polygon, .calculated_path => |*drawn| {
                drawn.on.origin = .{ .x = (drawn.on.origin.x + by.x) * scale, .y = (drawn.on.origin.y + by.y) * scale };
                drawn.on.scale *= scale;
            },
        }
        return moved;
    }

    /// The rectangle and the radius of each corner of a figure that is no
    /// more than those, or null.
    pub fn plain(figure: *const Figure) ?struct { Rect, geometry.Corners } {
        switch (figure.*) {
            .box => |box| {
                if (!std.meta.eql(box.insets, .{})) return null;
                return .{ box.corners.rect, box.corners.plain() orelse return null };
            },
            inline .polygon, .calculated_polygon => |drawn| {
                const rect = uprightRect(drawn.shape.points, drawn.on) orelse return null;
                const radius = drawn.shape.round.resolve(shapes.diagonalOf(drawn.on.size)) * drawn.on.scale;
                return .{ rect, .all(@min(radius, rect.w / 2, rect.h / 2)) };
            },
            .oval, .path, .calculated_path => return null,
        }
    }

    /// The rectangle that `points` are the corners of in their order, with
    /// sides along the axes, or null.
    fn uprightRect(points: anytype, on: Basis) ?Rect {
        if (points.len != 4) return null;
        const a, const b, const c, const d = .{ on.place(points[0]), on.place(points[1]), on.place(points[2]), on.place(points[3]) };
        const is_across = a.y == b.y and b.x == c.x and c.y == d.y and d.x == a.x;
        const is_down = a.x == b.x and b.y == c.y and c.x == d.x and d.y == a.y;
        if (!is_across and !is_down) return null;
        return .{ .x = @min(a.x, c.x), .y = @min(a.y, c.y), .w = @abs(c.x - a.x), .h = @abs(c.y - a.y) };
    }

    pub fn rule(figure: *const Figure) shapes.FillRule {
        return switch (figure.*) {
            .box, .oval => .nonzero,
            inline .polygon, .path, .calculated_polygon, .calculated_path => |drawn| drawn.shape.rule,
        };
    }

    /// Whether the outline ends where it starts.
    pub fn isClosed(figure: *const Figure) bool {
        return switch (figure.*) {
            inline .path, .calculated_path => |drawn| drawn.shape.commands.len != 0 and drawn.shape.commands[drawn.shape.commands.len - 1] == .close,
            .box, .oval, .polygon, .calculated_polygon => true,
        };
    }

    /// Where the outline starts.
    pub fn start(figure: *const Figure) Point {
        var pieces = figure.outline(.as_drawn);
        const first = pieces.next() orelse return switch (figure.*) {
            .box => |box| .{ .x = box.corners.rect.x, .y = box.corners.rect.y },
            .oval => |oval| oval.center,
            inline .polygon, .calculated_polygon => |drawn| if (drawn.shape.points.len == 0) drawn.on.origin else drawn.on.place(drawn.shape.points[0]),
            .path, .calculated_path => pieces.pen,
        };
        return first.from;
    }

    /// A rectangle that holds the figure and hardly more.
    pub fn bounds(figure: *const Figure) Rect {
        switch (figure.*) {
            .box => |box| if (std.meta.eql(box.insets, .{})) return box.corners.rect,
            .oval => |oval| return .{ .x = oval.center.x - oval.radii.w, .y = oval.center.y - oval.radii.h, .w = 2 * oval.radii.w, .h = 2 * oval.radii.h },
            .polygon, .path, .calculated_polygon, .calculated_path => {},
        }
        var low: Vec2 = @splat(std.math.inf(f32));
        var high: Vec2 = @splat(-std.math.inf(f32));
        var walk = figure.lines(.closed, slack);
        while (walk.next()) |line| for (line) |point| {
            low = @min(low, Vec2{ point.x, point.y });
            high = @max(high, Vec2{ point.x, point.y });
        };
        if (!(high[0] > low[0] and high[1] > low[1])) {
            const only = figure.start();
            return .{ .x = only.x, .y = only.y };
        }
        low -= @splat(slack);
        high += @splat(slack);
        return .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] };
    }

    const slack = 0.05;

    /// Whether `point` is inside, by the fill rule.
    pub fn contains(figure: *const Figure, point: Point) bool {
        if (figure.* == .oval) {
            const oval = figure.oval;
            const x = (point.x - oval.center.x) / oval.radii.w;
            const y = (point.y - oval.center.y) / oval.radii.h;
            return x * x + y * y < 1;
        }
        var winding: Winding = .{ .point = point };
        var walk = figure.lines(.closed, slack);
        while (walk.next()) |line| winding.add(line);
        return winding.isInside(figure.rule());
    }

    /// How the lines of an outline wind around a point.
    pub const Winding = struct {
        point: Point,
        turns: i32 = 0,

        pub fn add(winding: *Winding, line: [2]Point) void {
            const p = winding.point;
            const a, const b = line;
            const side = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
            if (a.y <= p.y) {
                if (b.y > p.y and side > 0) winding.turns += 1;
            } else if (b.y <= p.y and side < 0) {
                winding.turns -= 1;
            }
        }

        pub fn isInside(winding: Winding, by: shapes.FillRule) bool {
            return switch (by) {
                .nonzero => winding.turns != 0,
                .even_odd => @mod(winding.turns, 2) != 0,
            };
        }
    };

    /// How far it is along the whole outline.
    pub fn length(figure: *const Figure) f32 {
        var total: f32 = 0;
        var pieces = figure.outline(.as_drawn);
        while (pieces.next()) |segment| total += segment.length();
        return total;
    }

    /// A place on an outline, and the way the outline goes there, in degrees
    /// clockwise from the right.
    pub const Place = struct { point: Point, direction: f32 };

    /// The place that is `distance` along the outline, which past its ends
    /// is its start or its end.
    pub fn at(figure: *const Figure, distance: f32) Place {
        var left = @max(distance, 0);
        var pieces = figure.outline(.as_drawn);
        var last: ?Place = null;
        while (pieces.next()) |segment| {
            const long = segment.length();
            if (!(long > 0)) continue;
            if (left < long) return segment.at(left);
            left -= long;
            last = segment.at(long);
        }
        return last orelse .{ .point = figure.start(), .direction = 0 };
    }

    /// Whether each contour is walked back to its start, as a fill has it,
    /// or only where the shape draws there.
    pub const Ends = enum { as_drawn, closed };

    pub fn outline(figure: *const Figure, ends: Ends) Outline {
        return .{ .figure = figure, .ends = ends };
    }

    /// The outline as lines that stray from it by `tolerance` at most.
    pub fn lines(figure: *const Figure, ends: Ends, tolerance: f32) Lines {
        return .{ .outline = figure.outline(ends), .tolerance = tolerance };
    }

    /// Adds everything of the figure to `hasher` by what it holds.
    pub fn hash(figure: *const Figure, hasher: *std.hash.Wyhash) void {
        hashValue(hasher, figure.*);
    }
};

/// Adds everything of `value` to `hasher` by what it holds, not by where that
/// is.
pub fn hashValue(hasher: *std.hash.Wyhash, value: anytype) void {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .@"struct" => |info| inline for (info.field_names) |name| hashValue(hasher, @field(value, name)),
        .@"union" => switch (value) {
            inline else => |held, tag| {
                hashValue(hasher, tag);
                hashValue(hasher, held);
            },
        },
        .@"enum" => hashValue(hasher, @backingInt(value)),
        .bool => hashValue(hasher, @intFromBool(value)),
        .array => for (value) |held| hashValue(hasher, held),
        .vector => |vector| hashValue(hasher, @as([vector.len]vector.child, value)),
        .optional => if (value) |held| hashValue(hasher, held) else hasher.update(&.{0}),
        .pointer => |pointer| if (pointer.size == .one) hashValue(hasher, value.*) else for (value) |held| hashValue(hasher, held),
        .void => {},
        else => hasher.update(std.mem.asBytes(&value)),
    }
}

/// One piece of an outline.
pub const Segment = struct {
    from: Point,
    to: Point,
    bend: union(enum) {
        none,
        /// The control points.
        quad: Point,
        cubic: [2]Point,
        arc: curve.Arc,
    } = .none,

    /// The point at `t`, from 0 to 1.
    fn pointAt(segment: Segment, t: f32) Point {
        if (t <= 0) return segment.from;
        if (t >= 1) return segment.to;
        return switch (segment.bend) {
            .none => .{ .x = segment.from.x + (segment.to.x - segment.from.x) * t, .y = segment.from.y + (segment.to.y - segment.from.y) * t },
            .quad => |control| curve.quadAt(segment.from, control, segment.to, t),
            .cubic => |controls| curve.cubicAt(segment.from, controls[0], controls[1], segment.to, t),
            .arc => |arc| arc.at(t),
        };
    }

    /// How many lines follow it within `tolerance`.
    fn count(segment: Segment, tolerance: f32) usize {
        return switch (segment.bend) {
            .none => 1,
            .quad => |control| curve.quadPieces(segment.from, control, segment.to, tolerance),
            .cubic => |controls| curve.cubicPieces(segment.from, controls[0], controls[1], segment.to, tolerance),
            .arc => |arc| arc.count(tolerance),
        };
    }

    /// How close the chords that measure a curve follow it, in pixels.
    const fine = 0.001;

    pub fn length(segment: Segment) f32 {
        switch (segment.bend) {
            .none => return spanOf(segment.from, segment.to),
            .arc => |arc| if (arc.ellipse.rx == arc.ellipse.ry) return arc.ellipse.rx * @abs(arc.sweep),
            else => {},
        }
        const chords = segment.count(fine);
        var total: f32 = 0;
        var from = segment.from;
        for (1..chords + 1) |i| {
            const to = segment.pointAt(part(i, chords));
            total += spanOf(from, to);
            from = to;
        }
        return total;
    }

    /// The place `along` it, no farther than its length.
    fn at(segment: Segment, along: f32) Figure.Place {
        const t = segment.shareAt(along);
        return .{ .point = segment.pointAt(t), .direction = segment.directionAt(t) };
    }

    fn shareAt(segment: Segment, along: f32) f32 {
        switch (segment.bend) {
            .none => return along / spanOf(segment.from, segment.to),
            .arc => |arc| if (arc.ellipse.rx == arc.ellipse.ry) return along / (arc.ellipse.rx * @abs(arc.sweep)),
            else => {},
        }
        const chords = segment.count(fine);
        var left = along;
        var from = segment.from;
        for (1..chords + 1) |i| {
            const to = segment.pointAt(part(i, chords));
            const long = spanOf(from, to);
            if (left <= long and long > 0) return (@as(f32, @floatFromInt(i - 1)) + left / long) / @as(f32, @floatFromInt(chords));
            left -= long;
            from = to;
        }
        return 1;
    }

    /// The way it goes at `t`, in degrees clockwise from the right. Where a
    /// control point lies on an end, the way there is that of the next one.
    fn directionAt(segment: Segment, t: f32) f32 {
        const way: Point = switch (segment.bend) {
            .none => minus(segment.to, segment.from),
            .quad => |control| way: {
                const early = minus(control, segment.from);
                const late = minus(segment.to, control);
                break :way firstWay(&.{ between(early, late, t), minus(segment.to, segment.from) });
            },
            .cubic => |controls| way: {
                const early = minus(controls[0], segment.from);
                const middle = minus(controls[1], controls[0]);
                const late = minus(segment.to, controls[1]);
                const first = between(early, middle, t);
                const second = between(middle, late, t);
                break :way firstWay(&.{ between(first, second, t), if (t < 0.5) second else first, minus(segment.to, segment.from) });
            },
            .arc => |arc| way: {
                const tangent = arc.ellipse.tangent(arc.start + arc.sweep * t);
                break :way if (arc.sweep < 0) .{ .x = -tangent.x, .y = -tangent.y } else tangent;
            },
        };
        return std.math.radiansToDegrees(std.math.atan2(way.y, way.x));
    }

    fn firstWay(ways: []const Point) Point {
        for (ways) |way| {
            if (@abs(way.x) + @abs(way.y) > 1e-6) return way;
        }
        return .{ .x = 1 };
    }
};

fn part(i: usize, count: usize) f32 {
    return @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(count));
}

fn spanOf(a: Point, b: Point) f32 {
    return std.math.hypot(b.x - a.x, b.y - a.y);
}

fn minus(a: Point, b: Point) Point {
    return .{ .x = a.x - b.x, .y = a.y - b.y };
}

fn between(a: Point, b: Point, t: f32) Point {
    return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
}

/// Walks an outline piece by piece, clockwise around a box from the left
/// end of its straight top edge and around an oval from its rightmost point
/// (motion-1 §basic-shape-equivalent-path).
pub const Outline = struct {
    figure: *const Figure,
    ends: Figure.Ends,
    /// The next corner, quarter, point or command.
    index: usize = 0,
    /// Where the last piece ended.
    pen: Point = .{},
    /// Where the contour started.
    start: Point = .{},
    /// The points that lead around the corner at `index` of a box, how many
    /// there are, and which comes next.
    turn: [contour.max_points]Point = undefined,
    turn_len: usize = 0,
    turn_index: usize = 0,

    pub fn next(outline: *Outline) ?Segment {
        const segment = switch (outline.figure.*) {
            .box => outline.nextOfBox(),
            .oval => |oval| outline.nextOfOval(oval.center, oval.radii),
            inline .polygon, .calculated_polygon => |*drawn| if (drawn.shape.round.isNothing()) outline.nextOfPolygon(drawn) else outline.nextOfRounded(drawn),
            inline .path, .calculated_path => |*drawn| outline.nextOfPath(drawn),
        } orelse return null;
        outline.pen = segment.to;
        return segment;
    }

    fn lineTo(outline: *const Outline, to: Point) Segment {
        return .{ .from = outline.pen, .to = to };
    }

    fn nextOfBox(outline: *Outline) ?Segment {
        const corners = &outline.figure.box.corners;
        if (outline.index == 0) {
            if (!(corners.rect.w > 0 or corners.rect.h > 0)) return null;
            outline.enter(0);
            outline.pen = outline.turn[outline.turn_len - 1];
            outline.index = 1;
            outline.enter(1);
        }
        if (outline.turn_index == outline.turn_len) {
            if (outline.index == 4) return null;
            outline.index += 1;
            outline.enter(outline.index % 4);
        }
        defer outline.turn_index += 1;
        const to = outline.turn[outline.turn_index];
        const corner = outline.index % 4;
        if (outline.turn_index == 0 or !outline.isArc(corner)) return outline.lineTo(to);
        const rect = corners.rect;
        const radius = corners.radii[corner];
        return .{ .from = outline.pen, .to = to, .bend = .{ .arc = .{
            .ellipse = .{
                .cx = if (contour.isLeft(corner)) rect.x + radius[0] else rect.x + rect.w - radius[0],
                .cy = if (contour.isTop(corner)) rect.y + radius[1] else rect.y + rect.h - radius[1],
                .rx = radius[0],
                .ry = radius[1],
            },
            .start = (@as(f32, @floatFromInt(corner)) + 2) * right_angle,
            .sweep = right_angle,
        } } };
    }

    /// Whether `corner` of the box is a quarter of an ellipse.
    fn isArc(outline: *const Outline, corner: usize) bool {
        const box = &outline.figure.box;
        return box.corners.radii[corner][0] != 0 and box.corners.shapes[corner] == paint.Contour.round and std.meta.eql(box.insets, .{});
    }

    /// Finds the points around `corner` of the box, clockwise.
    fn enter(outline: *Outline, corner: usize) void {
        const box = &outline.figure.box;
        outline.turn_index = 0;
        var buffer: [contour.max_points][2]f32 = undefined;
        var points: std.ArrayList([2]f32) = .initBuffer(&buffer);
        const radius = box.corners.radii[corner];
        if (outline.isArc(corner)) {
            points.appendSliceAssumeCapacity(&.{ .{ 0, radius[1] }, .{ radius[0], 0 } });
        } else if (radius[0] != 0 and box.corners.shapes[corner] != paint.Contour.square) {
            box.corners.traceAt(corner, &points, box.insets, 1);
            trimEnds(points.items);
        }
        if (points.items.len == 0) points.appendAssumeCapacity(.{ 0, 0 });
        // A line of points goes from the left or the right side to the top or
        // the bottom one, which is clockwise at two of the corners.
        if (contour.isLeft(corner) != contour.isTop(corner)) std.mem.reverse([2]f32, points.items);
        const rect: Rect = .{
            .x = box.corners.rect.x + box.insets.left,
            .y = box.corners.rect.y + box.insets.top,
            .w = @max(box.corners.rect.w - box.insets.left - box.insets.right, 0),
            .h = @max(box.corners.rect.h - box.insets.top - box.insets.bottom, 0),
        };
        for (outline.turn[0..points.items.len], points.items) |*to, from| to.* = .{
            .x = if (contour.isLeft(corner)) rect.x + from[0] else rect.x + rect.w - from[0],
            .y = if (contour.isTop(corner)) rect.y + from[1] else rect.y + rect.h - from[1],
        };
        outline.turn_len = points.items.len;
    }

    /// Cuts the ends of the line of `points`, which may go on past the sides
    /// of the box, at those sides.
    fn trimEnds(points: [][2]f32) void {
        if (points.len < 2) return;
        const last = points.len - 1;
        points[0] = cutAt(points[0], points[1], 0);
        points[last] = cutAt(points[last], points[last - 1], 1);
    }

    /// `end` moved toward `inner` until its coordinate `axis` is not below 0.
    fn cutAt(end: [2]f32, inner: [2]f32, axis: u1) [2]f32 {
        if (end[axis] >= 0 or inner[axis] <= end[axis]) return end;
        const t = @min(-end[axis] / (inner[axis] - end[axis]), 1);
        return .{ end[0] + (inner[0] - end[0]) * t, end[1] + (inner[1] - end[1]) * t };
    }

    /// Four quarters.
    fn nextOfOval(outline: *Outline, center: Point, radii: Size) ?Segment {
        if (outline.index == 4 or !(radii.w > 0 and radii.h > 0)) return null;
        const arc: curve.Arc = .{
            .ellipse = .{ .cx = center.x, .cy = center.y, .rx = radii.w, .ry = radii.h },
            .start = @as(f32, @floatFromInt(outline.index)) * right_angle,
            .sweep = right_angle,
        };
        if (outline.index == 0) outline.pen = .{ .x = center.x + radii.w, .y = center.y };
        outline.index += 1;
        const to: Point = switch (outline.index) {
            1 => .{ .x = center.x, .y = center.y + radii.h },
            2 => .{ .x = center.x - radii.w, .y = center.y },
            3 => .{ .x = center.x, .y = center.y - radii.h },
            else => .{ .x = center.x + radii.w, .y = center.y },
        };
        return .{ .from = outline.pen, .to = to, .bend = .{ .arc = arc } };
    }

    const right_angle = std.math.pi / 2.0;

    fn nextOfPolygon(outline: *Outline, drawn: anytype) ?Segment {
        const points = drawn.shape.points;
        if (outline.index == points.len) return null;
        if (outline.index == 0) outline.pen = drawn.on.place(points[0]);
        outline.index += 1;
        return outline.lineTo(drawn.on.place(points[outline.index % points.len]));
    }

    /// Each side of a polygon and then the arc of the corner it ends in.
    fn nextOfRounded(outline: *Outline, drawn: anytype) ?Segment {
        const points = drawn.shape.points;
        if (outline.index == 2 * points.len) return null;
        if (outline.index == 0) outline.pen = roundedAt(drawn, 0).to;
        const corner = roundedAt(drawn, (outline.index / 2 + 1) % points.len);
        outline.index += 1;
        return if (outline.index % 2 == 1) outline.lineTo(corner.from) else corner;
    }

    /// The arc of the corner of the polygon `drawn` at point `index`. It
    /// starts no farther from the point than the middle of either side
    /// (css-shapes-1 §funcdef-basic-shape-polygon).
    fn roundedAt(drawn: anytype, index: usize) Segment {
        const points = drawn.shape.points;
        const point = drawn.on.place(points[index]);
        const before = minus(drawn.on.place(points[(index + points.len - 1) % points.len]), point);
        const after = minus(drawn.on.place(points[(index + 1) % points.len]), point);
        const back = std.math.hypot(before.x, before.y);
        const ahead = std.math.hypot(after.x, after.y);
        const sharp: Segment = .{ .from = point, .to = point };
        if (!(back > 0 and ahead > 0)) return sharp;
        const cross = (before.x * after.y - before.y * after.x) / (back * ahead);
        const cosine = (before.x * after.x + before.y * after.y) / (back * ahead);
        // The tangent of half the angle between the sides.
        const tangent = @abs(cross) / @max(1 + cosine, 1e-6);
        if (tangent < 1e-4) return sharp;
        const radius = drawn.shape.round.resolve(shapes.diagonalOf(drawn.on.size)) * drawn.on.scale;
        const reach = @min(radius / tangent, @min(back, ahead) / 2);
        const from = between(point, .{ .x = point.x + before.x / back, .y = point.y + before.y / back }, reach);
        const to = between(point, .{ .x = point.x + after.x / ahead, .y = point.y + after.y / ahead }, reach);
        const used = reach * tangent;
        const arc = curve.Arc.between(from, .{ .w = used, .h = used }, 0, false, cross < 0, to) orelse return sharp;
        return .{ .from = from, .to = to, .bend = .{ .arc = arc } };
    }

    fn nextOfPath(outline: *Outline, drawn: anytype) ?Segment {
        while (outline.index < drawn.shape.commands.len) {
            const command = drawn.shape.commands[outline.index];
            if (command == .move) if (outline.closing()) |segment| return segment;
            outline.index += 1;
            switch (command) {
                .move => |to| {
                    outline.start = drawn.on.place(to);
                    outline.pen = outline.start;
                },
                .line => |to| return outline.lineTo(drawn.on.place(to)),
                .quad => |points| return .{ .from = outline.pen, .to = drawn.on.place(points[1]), .bend = .{ .quad = drawn.on.place(points[0]) } },
                .cubic => |points| return .{ .from = outline.pen, .to = drawn.on.place(points[2]), .bend = .{
                    .cubic = .{ drawn.on.place(points[0]), drawn.on.place(points[1]) },
                } },
                .arc => |arc| {
                    const to = drawn.on.place(arc.to);
                    const size = arc.basisOfRadii(drawn.on.size);
                    const radii: Size = .{ .w = arc.radii.x.resolve(size.w) * drawn.on.scale, .h = arc.radii.y.resolve(size.h) * drawn.on.scale };
                    const bend = curve.Arc.between(outline.pen, radii, arc.degrees, arc.is_large, arc.is_clockwise, to) orelse return outline.lineTo(to);
                    return .{ .from = outline.pen, .to = to, .bend = .{ .arc = bend } };
                },
                .close => return outline.lineTo(outline.start),
            }
        }
        return outline.closing();
    }

    /// The line that a fill closes the open contour with, or null.
    fn closing(outline: *const Outline) ?Segment {
        if (outline.ends == .as_drawn or std.meta.eql(outline.pen, outline.start)) return null;
        return outline.lineTo(outline.start);
    }
};

/// Walks an outline as lines.
pub const Lines = struct {
    outline: Outline,
    tolerance: f32,
    segment: Segment = undefined,
    index: usize = 0,
    count: usize = 0,
    from: Point = .{},

    pub fn next(lines: *Lines) ?[2]Point {
        if (lines.index == lines.count) {
            lines.segment = lines.outline.next() orelse return null;
            lines.index = 0;
            lines.count = lines.segment.count(lines.tolerance);
            lines.from = lines.segment.from;
        }
        lines.index += 1;
        const to = lines.segment.pointAt(part(lines.index, lines.count));
        defer lines.from = to;
        return .{ lines.from, to };
    }
};

const testing = std.testing;

fn expectPlace(expected: Figure.Place, actual: Figure.Place) !void {
    try testing.expectApproxEqAbs(expected.point.x, actual.point.x, 0.01);
    try testing.expectApproxEqAbs(expected.point.y, actual.point.y, 0.01);
    try testing.expectApproxEqAbs(expected.direction, actual.direction, 0.1);
}

const given_box: Rect = .{ .x = 10, .y = 20, .w = 100, .h = 60 };

test "a box is walked clockwise from the left end of its straight top edge, and an oval from its rightmost point (motion-1 §basic-shape-equivalent-path)" {
    const rounded: Figure = .of(.{ .inset = .{ .radii = @splat(.{ .x = .pixels(10), .y = .pixels(10) }) } }, given_box);
    try testing.expectApproxEqAbs(80 * 2 + 40 * 2 + 20 * std.math.pi, rounded.length(), 0.01);
    try expectPlace(.{ .point = .{ .x = 20, .y = 20 }, .direction = 0 }, rounded.at(0));
    try expectPlace(.{ .point = .{ .x = 60, .y = 20 }, .direction = 0 }, rounded.at(40));
    // The middle of the top right corner.
    const middle = 10 * @sqrt(0.5);
    try expectPlace(.{ .point = .{ .x = 100 + middle, .y = 30 - middle }, .direction = 45 }, rounded.at(80 + 2.5 * std.math.pi));
    try expectPlace(.{ .point = .{ .x = 110, .y = 50 }, .direction = 90 }, rounded.at(80 + 5 * std.math.pi + 20));

    const oval: Figure = .of(.{ .circle = .{ .radius = .{ .length = .pixels(20) } } }, given_box);
    try testing.expectApproxEqAbs(40 * std.math.pi, oval.length(), 0.01);
    try expectPlace(.{ .point = .{ .x = 80, .y = 50 }, .direction = 90 }, oval.at(0));
    try expectPlace(.{ .point = .{ .x = 60, .y = 70 }, .direction = 180 }, oval.at(10 * std.math.pi));
    try testing.expect(oval.isClosed() and rounded.isClosed());
}

test "a corner of another shape is walked along the line that cuts it (css-borders-4 §corner-shape-value)" {
    const declared: paint.Contour = .{ .shapes = @splat(paint.Contour.bevel) };
    const boxes: shapes.Boxes = .{ .border = given_box, .radius = .all(10), .contour = declared };
    const beveled = boxes.figureOf(.border_box);
    try testing.expectApproxEqAbs(80 * 2 + 40 * 2 + 40 * @sqrt(2.0), beveled.length(), 0.01);
    try expectPlace(.{ .point = .{ .x = 20, .y = 20 }, .direction = 0 }, beveled.at(0));
    try expectPlace(.{ .point = .{ .x = 105, .y = 25 }, .direction = 45 }, beveled.at(80 + 5 * @sqrt(2.0)));
    try testing.expect(beveled.contains(.{ .x = 60, .y = 50 }) and !beveled.contains(.{ .x = 13, .y = 23 }));
}

test "a polygon rounds each corner no farther than the middle of a side (css-shapes-1 §funcdef-basic-shape-polygon)" {
    const points = [_]paint.Position{ .{ .x = .{}, .y = .{} }, .{ .x = .share(1), .y = .{} }, .{ .x = .share(1), .y = .share(1) }, .{ .x = .{}, .y = .share(1) } };
    const sharp: Figure = .of(.{ .polygon = .{ .points = &points } }, given_box);
    try testing.expectApproxEqAbs(320, sharp.length(), 0.01);
    try testing.expect(sharp.contains(.{ .x = 11, .y = 21 }));
    const round: Figure = .of(.{ .polygon = .{ .points = &points, .round = .pixels(10) } }, given_box);
    try testing.expectApproxEqAbs(80 * 2 + 40 * 2 + 20 * std.math.pi, round.length(), 0.01);
    try testing.expect(!round.contains(.{ .x = 11, .y = 21 }) and round.contains(.{ .x = 14, .y = 24 }));
    try testing.expectEqual(given_box, round.plain().?[0]);
    try testing.expectEqual(geometry.Corners.all(10), round.plain().?[1]);
    const most: Figure = .of(.{ .polygon = .{ .points = &points, .round = .pixels(500) } }, given_box);
    try testing.expectApproxEqAbs(40 * 2 + 60 * std.math.pi, most.length(), 0.01);
}

test "a path resolves its lengths in the box, and fills by its rule (css-shapes-1 §shape-function)" {
    const Command = Shape.Command;
    const ring = [_]Command{
        .{ .move = .{ .x = .{}, .y = .{} } },
        .{ .line = .{ .x = .share(1), .y = .{} } },
        .{ .line = .{ .x = .share(1), .y = .share(1) } },
        .{ .line = .{ .x = .{}, .y = .share(1) } },
        .close,
        .{ .move = .{ .x = .pixels(20), .y = .pixels(20) } },
        .{ .line = .{ .x = .pixels(80), .y = .pixels(20) } },
        .{ .line = .{ .x = .pixels(80), .y = .pixels(40) } },
        .{ .line = .{ .x = .pixels(20), .y = .pixels(40) } },
    };
    const holed: Figure = .of(.{ .path = .{ .commands = &ring, .rule = .even_odd } }, given_box);
    try testing.expect(holed.contains(.{ .x = 15, .y = 25 }) and !holed.contains(.{ .x = 60, .y = 50 }));
    const filled: Figure = .of(.{ .path = .{ .commands = &ring } }, given_box);
    try testing.expect(filled.contains(.{ .x = 60, .y = 50 }));
    // The way between two contours is no part of the length, nor is the end
    // that only a fill closes.
    try testing.expectApproxEqAbs(320 + 60 + 20 + 60, filled.length(), 0.01);
    try testing.expect(!filled.isClosed());
    const bounds = filled.bounds();
    try testing.expectApproxEqAbs(given_box.x, bounds.x, 0.1);
    try testing.expectApproxEqAbs(given_box.w, bounds.w, 0.2);

    const half = [_]Command{
        .{ .move = .{ .x = .{}, .y = .pixels(30) } },
        .{ .arc = .{ .to = .{ .x = .pixels(60), .y = .pixels(30) }, .radii = .{ .x = .pixels(30), .y = .pixels(30) }, .is_clockwise = true } },
        .{ .quad = .{ .{ .x = .pixels(60), .y = .pixels(60) }, .{ .x = .pixels(90), .y = .pixels(60) } } },
        .{ .cubic = .{ .{ .x = .pixels(100), .y = .pixels(60) }, .{ .x = .pixels(100), .y = .pixels(60) }, .{ .x = .pixels(100), .y = .pixels(50) } } },
    };
    const curved: Figure = .of(.{ .path = .{ .commands = &half } }, given_box);
    try expectPlace(.{ .point = .{ .x = 40, .y = 20 }, .direction = 0 }, curved.at(15 * std.math.pi));
    try expectPlace(.{ .point = .{ .x = 10, .y = 50 }, .direction = -90 }, curved.at(0));
    try expectPlace(.{ .point = .{ .x = 110, .y = 70 }, .direction = -90 }, curved.at(1000));
    // Every length grows alike, and moves first.
    const doubled = curved.placed(.{ .x = -10, .y = -20 }, 2);
    try testing.expectApproxEqAbs(2 * curved.length(), doubled.length(), 0.01);
    try expectPlace(.{ .point = .{ .x = 0, .y = 60 }, .direction = -90 }, doubled.at(0));
}

test "a figure within a box of rounded corners has radii as much smaller, and around it as much larger (css-shapes-1 §shape-box)" {
    const boxes: shapes.Boxes = .{ .border = given_box, .widths = .all(5), .insets = .all(12), .margin = .all(8), .radius = .all(10) };
    inline for (.{ .{ shapes.Box.padding_box, 5 }, .{ .content_box, 0 }, .{ .margin_box, 18 }, .{ .half_border_box, 7.5 } }) |case| {
        const rect, const radius = boxes.figureOf(case[0]).plain().?;
        try testing.expectEqual(boxes.rectOf(case[0]), rect);
        try testing.expectApproxEqAbs(case[1], radius.top_left, 0.01);
    }
}
