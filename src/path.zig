//! Vector paths that a view's code builds: lines and curves, filled or
//! stroked, drawn at any size.
//!
//! A body fills a `Builder` with `moveTo`, `lineTo`, `quadTo`, `cubicTo`,
//! `arcTo`, `arc` and `close`, and hands its `Path` to `Ui.path`, which
//! keeps a copy in the view's tape. A path draws as a glyph does: it is
//! rasterized on an atlas miss at its exact device size into the `a8`
//! atlas, and drawn as one glyph record in its color. A frame that draws
//! the same path at the same size rasterizes nothing and uploads nothing,
//! and the room of a raster that no segment draws goes back to the atlas.
//! `Cache` keeps the rasters.
//!
//! The core turns a path into device pixels and cuts its dashes, and a
//! backend fills it, as the native one does with FreeType in
//! `src/backend/freetype/Paths.zig`, as icons are filled in
//! `src/backend/freetype/Icons.zig`. So the core holds no rasterizer.
//!
//! The builder follows std/array_list.zig: `empty`, the allocator on each
//! call that grows it, capacity kept by `clearRetainingCapacity`, and
//! `toOwnedPath` that hands the contents on, as `toOwnedSlice` does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("geometry.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;

pub const Cache = @import("path/Cache.zig");
pub const Declared = @import("path/Declared.zig");
pub const dash = @import("path/dash.zig").dash;
pub const element = @import("path/element.zig");

/// One step of a path, which takes the points that `pointCount` says.
pub const Verb = enum(u8) {
    /// Starts a contour at its point.
    move,
    /// A straight line to its point.
    line,
    /// A quadratic curve through a control point to its second point.
    quad,
    /// A cubic curve through two control points to its third point.
    cubic,
    /// A straight line back to where the contour started, which ends it
    /// closed. It takes no point.
    close,

    pub fn pointCount(verb: Verb) u2 {
        return switch (verb) {
            .move, .line => 1,
            .quad => 2,
            .cubic => 3,
            .close => 0,
        };
    }
};

/// A path: its verbs, and the points they take, in order. It does not own
/// them unless `Builder.toOwnedPath` made it.
pub const Path = struct {
    verbs: []const Verb = &.{},
    points: []const Point = &.{},

    pub const empty: Path = .{};

    /// Frees a path that `Builder.toOwnedPath` returned.
    pub fn deinit(path: Path, gpa: Allocator) void {
        gpa.free(path.verbs);
        gpa.free(path.points);
    }

    /// A hash of the verbs and the points. Two paths with the same hash
    /// share their rasters.
    pub fn hash(path: Path) u64 {
        var hasher: std.hash.Wyhash = .init(0);
        hasher.update(std.mem.sliceAsBytes(path.verbs));
        hasher.update(std.mem.sliceAsBytes(path.points));
        return hasher.final();
    }

    /// The smallest rectangle that holds every point, control points
    /// included, so it holds the path. Empty for a path with no point.
    pub fn bounds(path: Path) Rect {
        if (path.points.len == 0) return .{};
        var low: @Vector(2, f32) = @splat(std.math.inf(f32));
        var high: @Vector(2, f32) = @splat(-std.math.inf(f32));
        for (path.points) |point| {
            const at: @Vector(2, f32) = .{ point.x, point.y };
            low = @min(low, at);
            high = @max(high, at);
        }
        return .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] };
    }

    pub fn iterator(path: Path) Iterator {
        return .{ .path = path };
    }
};

/// One step of a path with its points.
pub const Segment = union(Verb) {
    move: Point,
    line: Point,
    quad: struct { control: Point, to: Point },
    cubic: struct { control_0: Point, control_1: Point, to: Point },
    close,
};

/// Walks a path step by step, as std/mem.zig's `TokenIterator` walks a
/// slice.
pub const Iterator = struct {
    path: Path,
    verb: usize = 0,
    point: usize = 0,

    pub fn next(it: *Iterator) ?Segment {
        if (it.verb == it.path.verbs.len) return null;
        const verb = it.path.verbs[it.verb];
        const points = it.path.points[it.point..][0..verb.pointCount()];
        it.verb += 1;
        it.point += points.len;
        return switch (verb) {
            .move => .{ .move = points[0] },
            .line => .{ .line = points[0] },
            .quad => .{ .quad = .{ .control = points[0], .to = points[1] } },
            .cubic => .{ .cubic = .{ .control_0 = points[0], .control_1 = points[1], .to = points[2] } },
            .close => .close,
        };
    }
};

/// Builds a path step by step. A step before the first `moveTo`, or after
/// a `close`, starts a contour where the last one started, as SVG's path
/// data does.
pub const Builder = struct {
    verbs: std.ArrayList(Verb) = .empty,
    points: std.ArrayList(Point) = .empty,
    /// Where the contour being built started.
    start: Point = .{},
    /// Where the last step ended.
    current: Point = .{},
    /// Whether a contour is open for the next step to continue.
    is_open: bool = false,

    pub const empty: Builder = .{};

    pub fn deinit(builder: *Builder, gpa: Allocator) void {
        builder.verbs.deinit(gpa);
        builder.points.deinit(gpa);
        builder.* = undefined;
    }

    /// Empties the builder and keeps its capacity, so that a path built
    /// again no larger allocates nothing.
    pub fn clearRetainingCapacity(builder: *Builder) void {
        builder.verbs.clearRetainingCapacity();
        builder.points.clearRetainingCapacity();
        builder.* = .{ .verbs = builder.verbs, .points = builder.points };
    }

    /// The path built so far, which the builder owns and its next step may
    /// move.
    pub fn path(builder: *const Builder) Path {
        return .{ .verbs = builder.verbs.items, .points = builder.points.items };
    }

    /// The caller owns the returned path and frees it with `Path.deinit`.
    /// Empties the builder.
    pub fn toOwnedPath(builder: *Builder, gpa: Allocator) Allocator.Error!Path {
        const points = try builder.points.toOwnedSlice(gpa);
        errdefer gpa.free(points);
        const verbs = try builder.verbs.toOwnedSlice(gpa);
        builder.* = .empty;
        return .{ .verbs = verbs, .points = points };
    }

    /// Starts a contour at `to`.
    pub fn moveTo(builder: *Builder, gpa: Allocator, to: Point) Allocator.Error!void {
        try builder.verbs.ensureUnusedCapacity(gpa, 1);
        try builder.points.ensureUnusedCapacity(gpa, 1);
        builder.verbs.appendAssumeCapacity(.move);
        builder.points.appendAssumeCapacity(to);
        builder.start = to;
        builder.current = to;
        builder.is_open = true;
    }

    pub fn lineTo(builder: *Builder, gpa: Allocator, to: Point) Allocator.Error!void {
        try builder.add(gpa, .line, &.{to});
    }

    pub fn quadTo(builder: *Builder, gpa: Allocator, control: Point, to: Point) Allocator.Error!void {
        try builder.add(gpa, .quad, &.{ control, to });
    }

    pub fn cubicTo(builder: *Builder, gpa: Allocator, control_0: Point, control_1: Point, to: Point) Allocator.Error!void {
        try builder.add(gpa, .cubic, &.{ control_0, control_1, to });
    }

    /// Ends the contour with a line back to where it started.
    pub fn close(builder: *Builder, gpa: Allocator) Allocator.Error!void {
        if (!builder.is_open) return;
        try builder.verbs.append(gpa, .close);
        builder.current = builder.start;
        builder.is_open = false;
    }

    /// An elliptical arc to `to`, as SVG's `A` command draws it: `radii`
    /// before the ellipse turns `degrees` clockwise, the larger of the two
    /// arcs when `is_large`, and clockwise on the screen when `is_clockwise`,
    /// which SVG calls the sweep flag. Radii too small to reach `to` grow
    /// until they do, and a zero radius draws a line. It follows the
    /// conversion from endpoints to a center in the SVG implementation
    /// notes, section B.2.4.
    pub fn arcTo(
        builder: *Builder,
        gpa: Allocator,
        radii: geometry.Size,
        degrees: f32,
        is_large: bool,
        is_clockwise: bool,
        to: Point,
    ) Allocator.Error!void {
        const from = builder.current;
        if (from.x == to.x and from.y == to.y) return;
        var rx = @abs(radii.w);
        var ry = @abs(radii.h);
        if (rx == 0 or ry == 0) return builder.lineTo(gpa, to);

        const phi = std.math.degreesToRadians(degrees);
        const cos_phi = @cos(phi);
        const sin_phi = @sin(phi);
        const half_x = (from.x - to.x) / 2;
        const half_y = (from.y - to.y) / 2;
        const x1 = cos_phi * half_x + sin_phi * half_y;
        const y1 = -sin_phi * half_x + cos_phi * half_y;
        const lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry);
        if (lambda > 1) {
            rx *= @sqrt(lambda);
            ry *= @sqrt(lambda);
        }
        const numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
        const denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1;
        var factor = @sqrt(@max(0, numerator / denominator));
        if (is_large == is_clockwise) factor = -factor;
        const cx1 = factor * rx * y1 / ry;
        const cy1 = -factor * ry * x1 / rx;
        const ellipse: Ellipse = .{
            .cx = cos_phi * cx1 - sin_phi * cy1 + (from.x + to.x) / 2,
            .cy = sin_phi * cx1 + cos_phi * cy1 + (from.y + to.y) / 2,
            .rx = rx,
            .ry = ry,
            .cos_phi = cos_phi,
            .sin_phi = sin_phi,
        };
        const start = std.math.atan2((y1 - cy1) / ry, (x1 - cx1) / rx);
        var sweep = std.math.atan2((-y1 - cy1) / ry, (-x1 - cx1) / rx) - start;
        if (is_clockwise and sweep < 0) sweep += std.math.tau;
        if (!is_clockwise and sweep > 0) sweep -= std.math.tau;
        try builder.addArc(gpa, ellipse, start, sweep, to);
    }

    /// An arc of the circle about `center`, from `start` to `end` radians,
    /// clockwise on the screen from the x axis unless `is_counterclockwise`,
    /// as the canvas's `arc` draws one. It goes by a line from where the
    /// last step ended to where it starts, or starts a contour there.
    /// A turn or more draws the whole circle.
    pub fn arc(
        builder: *Builder,
        gpa: Allocator,
        center: Point,
        radius: f32,
        start: f32,
        end: f32,
        is_counterclockwise: bool,
    ) Allocator.Error!void {
        const ellipse: Ellipse = .{ .cx = center.x, .cy = center.y, .rx = @abs(radius), .ry = @abs(radius), .cos_phi = 1, .sin_phi = 0 };
        var sweep = end - start;
        if (is_counterclockwise) {
            sweep = if (sweep <= -std.math.tau) -std.math.tau else -@mod(-sweep, std.math.tau);
        } else {
            sweep = if (sweep >= std.math.tau) std.math.tau else @mod(sweep, std.math.tau);
        }
        const first = ellipse.point(start);
        if (builder.is_open) try builder.lineTo(gpa, first) else try builder.moveTo(gpa, first);
        if (sweep == 0 or radius == 0) return;
        try builder.addArc(gpa, ellipse, start, sweep, ellipse.point(start + sweep));
    }

    /// Appends a step, after starting a contour if none is open.
    fn add(builder: *Builder, gpa: Allocator, verb: Verb, points: []const Point) Allocator.Error!void {
        if (!builder.is_open) try builder.moveTo(gpa, builder.current);
        try builder.verbs.ensureUnusedCapacity(gpa, 1);
        try builder.points.ensureUnusedCapacity(gpa, points.len);
        builder.verbs.appendAssumeCapacity(verb);
        builder.points.appendSliceAssumeCapacity(points);
        builder.current = points[points.len - 1];
    }

    /// Appends cubic curves of at most a quarter turn each along `ellipse`,
    /// from parameter `start` through `sweep`, ending exactly at `to`.
    fn addArc(builder: *Builder, gpa: Allocator, ellipse: Ellipse, start: f32, sweep: f32, to: Point) Allocator.Error!void {
        const count: u32 = @max(1, @as(u32, @intFromFloat(@ceil(@abs(sweep) / (std.math.pi / 2.0) - 1e-4))));
        const step = sweep / @as(f32, @floatFromInt(count));
        // The handle of a cubic that follows a circle through `step`.
        const handle = 4.0 / 3.0 * @tan(step / 4);
        for (0..count) |i| {
            const a0 = start + step * @as(f32, @floatFromInt(i));
            const a1 = a0 + step;
            const p0 = ellipse.point(a0);
            const p1 = ellipse.point(a1);
            const d0 = ellipse.tangent(a0);
            const d1 = ellipse.tangent(a1);
            try builder.cubicTo(
                gpa,
                .{ .x = p0.x + handle * d0.x, .y = p0.y + handle * d0.y },
                .{ .x = p1.x - handle * d1.x, .y = p1.y - handle * d1.y },
                if (i + 1 == count) to else p1,
            );
        }
    }
};

/// An ellipse turned by an angle, to walk along by its parameter.
const Ellipse = struct {
    cx: f32,
    cy: f32,
    rx: f32,
    ry: f32,
    cos_phi: f32,
    sin_phi: f32,

    fn point(e: Ellipse, angle: f32) Point {
        const x = e.rx * @cos(angle);
        const y = e.ry * @sin(angle);
        return .{ .x = e.cx + x * e.cos_phi - y * e.sin_phi, .y = e.cy + x * e.sin_phi + y * e.cos_phi };
    }

    fn tangent(e: Ellipse, angle: f32) Point {
        const x = -e.rx * @sin(angle);
        const y = e.ry * @cos(angle);
        return .{ .x = x * e.cos_phi - y * e.sin_phi, .y = x * e.sin_phi + y * e.cos_phi };
    }
};

/// Which points a fill covers, as SVG's `fill-rule` says.
pub const FillRule = enum(u8) {
    /// Those that the contours wind around other than zero times.
    nonzero,
    /// Those that a ray from them crosses the contours an odd number of
    /// times.
    even_odd,
};

/// How a stroke turns a corner, as SVG's `stroke-linejoin` says.
pub const Join = enum(u8) {
    /// The outer edges meet in a point, or in a bevel past the miter limit.
    miter,
    round,
    bevel,
};

/// How a stroke ends an open contour, as SVG's `stroke-linecap` says.
pub const Cap = enum(u8) {
    /// At the end, square.
    butt,
    /// In a half circle past the end.
    round,
    /// Square, half the width past the end.
    square,
};

/// Lines along a path.
pub const Stroke = struct {
    color: geometry.Color,
    /// In the path's units, as every length here is.
    width: f32 = 1,
    join: Join = .miter,
    cap: Cap = .butt,
    /// The longest a miter may be, as a multiple of `width`, past which the
    /// corner is beveled.
    miter_limit: f32 = 4,
    /// The lengths of the dashes and the gaps between them, in turns, from
    /// the start of each contour, as SVG's `stroke-dasharray` says. A list of
    /// odd length repeats once more, and an empty list, one with a negative
    /// length or one whose lengths add up to zero draws solid lines.
    dashes: []const f32 = &.{},
    /// How far into the dashes each contour starts.
    dash_offset: f32 = 0,
};

/// How `Ui.path` draws a path.
pub const Look = struct {
    /// What the path encloses is filled with this color, or with nothing
    /// when it is null.
    fill: ?geometry.Color = null,
    fill_rule: FillRule = .nonzero,
    /// The lines along it, drawn over the fill.
    stroke: ?Stroke = null,
    /// The rectangle of the path's units that the element's content box
    /// shows, scaled the same along both axes until it fits and centered,
    /// as SVG's `viewBox` with its default `preserveAspectRatio`. With
    /// none, a unit is a logical pixel from the content box's top-left
    /// corner. The content box cuts what reaches past it.
    view_box: ?Rect = null,
};

/// What a backend draws a path with, its lengths in device pixels.
pub const Paint = union(enum) {
    fill: FillRule,
    stroke: Lines,

    pub const Lines = struct {
        width: f32,
        join: Join,
        cap: Cap,
        miter_limit: f32,
    };
};

/// The size the element of a path takes when its box leaves a side to its
/// content: its view box, or else as far right and down as the path and
/// half its stroke reach from the content box's corner.
pub fn contentSize(drawn: Path, look: Look) geometry.Size {
    if (look.view_box) |box| return .{ .w = @max(box.w, 0), .h = @max(box.h, 0) };
    if (drawn.points.len == 0) return .{};
    const bounds = drawn.bounds();
    const reach = if (look.stroke) |stroke| stroke.width / 2 else 0;
    return .{ .w = @max(bounds.x + bounds.w + reach, 0), .h = @max(bounds.y + bounds.h + reach, 0) };
}

const testing = std.testing;

fn expectPoint(expected: Point, actual: Point) !void {
    try testing.expectApproxEqAbs(expected.x, actual.x, 1e-3);
    try testing.expectApproxEqAbs(expected.y, actual.y, 1e-3);
}

test "a builder records each step with its points, and hands the path on" {
    const gpa = testing.allocator;
    var builder: Builder = .empty;
    defer builder.deinit(gpa);
    try builder.moveTo(gpa, .{ .x = 1, .y = 2 });
    try builder.lineTo(gpa, .{ .x = 3, .y = 2 });
    try builder.quadTo(gpa, .{ .x = 4, .y = 3 }, .{ .x = 3, .y = 4 });
    try builder.cubicTo(gpa, .{ .x = 2, .y = 5 }, .{ .x = 1, .y = 5 }, .{ .x = 1, .y = 4 });
    try builder.close(gpa);
    // A step after a close starts a contour where the last one started.
    try builder.lineTo(gpa, .{ .x = 9, .y = 9 });

    const path = builder.path();
    try testing.expectEqualSlices(Verb, &.{ .move, .line, .quad, .cubic, .close, .move, .line }, path.verbs);
    try testing.expectEqual(9, path.points.len);
    try expectPoint(.{ .x = 1, .y = 2 }, path.points[7]);
    try testing.expectEqual(Rect{ .x = 1, .y = 2, .w = 8, .h = 7 }, path.bounds());

    var it = path.iterator();
    try testing.expectEqual(Segment{ .move = .{ .x = 1, .y = 2 } }, it.next().?);
    _ = it.next();
    try testing.expectEqual(Segment{ .quad = .{ .control = .{ .x = 4, .y = 3 }, .to = .{ .x = 3, .y = 4 } } }, it.next().?);
    _ = it.next();
    try testing.expectEqual(Segment.close, it.next().?);

    const hash = path.hash();
    const owned = try builder.toOwnedPath(gpa);
    defer owned.deinit(gpa);
    try testing.expectEqual(hash, owned.hash());
    try testing.expectEqual(0, builder.path().verbs.len);
}

test "a path built again no larger allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = failing.allocator();
    var builder: Builder = .empty;
    defer builder.deinit(gpa);
    for (0..3) |round| {
        builder.clearRetainingCapacity();
        for (0..100) |i| {
            const point: Point = .{ .x = @floatFromInt(i), .y = @floatFromInt(round) };
            if (i == 0) try builder.moveTo(gpa, point) else try builder.lineTo(gpa, point);
        }
        if (round == 0) {
            failing.fail_index = failing.alloc_index;
            failing.resize_fail_index = failing.resize_index;
        }
    }
    try testing.expectEqual(100, builder.path().points.len);
}

test "an arc follows its circle, the way its flags say" {
    const gpa = testing.allocator;
    var builder: Builder = .empty;
    defer builder.deinit(gpa);
    // From the left end of a circle of radius 8 about 12,12 to its right
    // end, clockwise on the screen: over the top.
    try builder.moveTo(gpa, .{ .x = 4, .y = 12 });
    try builder.arcTo(gpa, .{ .w = 8, .h = 8 }, 0, false, true, .{ .x = 20, .y = 12 });
    var path = builder.path();
    try testing.expectEqualSlices(Verb, &.{ .move, .cubic, .cubic }, path.verbs);
    try expectPoint(.{ .x = 12, .y = 4 }, path.points[3]);
    try expectPoint(.{ .x = 20, .y = 12 }, path.points[6]);

    // Counterclockwise from there, the larger arc under a smaller radius
    // grows to reach: the bottom half.
    builder.clearRetainingCapacity();
    try builder.moveTo(gpa, .{ .x = 4, .y = 12 });
    try builder.arcTo(gpa, .{ .w = 2, .h = 2 }, 0, true, false, .{ .x = 20, .y = 12 });
    path = builder.path();
    try expectPoint(.{ .x = 12, .y = 20 }, path.points[3]);

    // The canvas's arc: a whole turn is four quarters that end where they
    // start, on the circle.
    builder.clearRetainingCapacity();
    try builder.arc(gpa, .{ .x = 10, .y = 10 }, 5, 0, std.math.tau, false);
    path = builder.path();
    try testing.expectEqualSlices(Verb, &.{ .move, .cubic, .cubic, .cubic, .cubic }, path.verbs);
    try expectPoint(.{ .x = 15, .y = 10 }, path.points[0]);
    try expectPoint(.{ .x = 10, .y = 15 }, path.points[3]);
    try expectPoint(.{ .x = 15, .y = 10 }, path.points[12]);
}

test "a path's content size is its view box, or how far it and its stroke reach" {
    var builder: Builder = .empty;
    defer builder.deinit(testing.allocator);
    try builder.moveTo(testing.allocator, .{ .x = 10, .y = 4 });
    try builder.lineTo(testing.allocator, .{ .x = 30, .y = 20 });
    try testing.expectEqual(geometry.Size{ .w = 30, .h = 20 }, contentSize(builder.path(), .{ .fill = .rgb(0) }));
    try testing.expectEqual(geometry.Size{ .w = 32, .h = 22 }, contentSize(builder.path(), .{ .stroke = .{ .color = .rgb(0), .width = 4 } }));
    try testing.expectEqual(geometry.Size{ .w = 24, .h = 12 }, contentSize(builder.path(), .{ .view_box = .{ .w = 24, .h = 12 } }));
    try testing.expectEqual(geometry.Size{}, contentSize(.empty, .{}));
}

test {
    _ = @import("path/test.zig");
}
