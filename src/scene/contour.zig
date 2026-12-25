//! The contour of a box whose corners a single radius does not say:
//! radii that differ across and down, and css-borders-4's `corner-shape`.
//! `Corners` finds the radii a box uses and traces the edge of the box, or
//! of the box moved in or out from it, as a line of points at each corner
//! (css-borders-4 §corner-shape-rendering). `Shape.coverage` then says how
//! much of a pixel is inside, as both renderers and the hit test ask it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Rect = geometry.Rect;
const Contour = style.paint.Contour;

/// Two lengths, across and down.
pub const Vec2 = @Vector(2, f32);
const zero2: Vec2 = @splat(0);

/// A traced edge: a rectangle and what is cut out of each of its corners.
pub const Shape = struct {
    rect: Rect,
    cuts: [4]Cut = @splat(.{}),

    /// What is cut out of one corner: everything on the corner's side of a
    /// line of points, which runs from past the side at its left or right
    /// to past the side at its top or bottom. The points are measured from
    /// the corner toward the middle of the box.
    pub const Cut = struct {
        first: u32 = 0,
        len: u32 = 0,
        /// The farthest the line comes from the corner across and down.
        reach: Vec2 = zero2,
    };

    /// How much of the pixel centered on `point` is inside the edge, from
    /// the points of `points`, with `scale` device pixels to a length. The
    /// sides of the rectangle count when `has_sides`, and otherwise only
    /// what the corners cut away does.
    pub fn coverage(shape: Shape, points: []const [2]f32, point: Vec2, scale: f32, has_sides: bool) f32 {
        const low: Vec2 = .{ shape.rect.x, shape.rect.y };
        const high = low + Vec2{ shape.rect.w, shape.rect.h };
        const by: Vec2 = @splat(scale);
        var share: f32 = 1;
        if (has_sides) {
            const half: Vec2 = @splat(0.5);
            const past = std.math.clamp((point - low) * by + half, zero2, @as(Vec2, @splat(1))) + std.math.clamp((high - point) * by + half, zero2, @as(Vec2, @splat(1)));
            const along = @max(past - @as(Vec2, @splat(1)), zero2);
            share = along[0] * along[1];
        }
        for (shape.cuts, 0..) |cut, corner| {
            if (cut.len == 0) continue;
            const from: Vec2 = .{
                if (isLeft(corner)) point[0] - low[0] else high[0] - point[0],
                if (isTop(corner)) point[1] - low[1] else high[1] - point[1],
            };
            const near: Vec2 = @as(Vec2, @splat(1)) / by;
            if (from[0] > cut.reach[0] + near[0] or from[1] > cut.reach[1] + near[1]) continue;
            share *= std.math.clamp(0.5 + distanceTo(points[cut.first..][0..cut.len], from) * scale, 0, 1);
        }
        return share;
    }
};

/// How far `from` is from the line of `points` of one corner, negative on
/// the corner's side of it.
fn distanceTo(points: []const [2]f32, from: Vec2) f32 {
    var nearest = std.math.inf(f32);
    // The line goes on straight out of the box at both ends, so a ray away
    // from the corner's side crosses its last end above that point.
    const last = points[points.len - 1];
    var is_cut = from[1] < last[1] and from[0] < last[0];
    for (points[0 .. points.len - 1], points[1..]) |start, end| {
        const a: Vec2 = start;
        const edge = @as(Vec2, end) - a;
        const to = from - a;
        const length = dot(edge, edge);
        const t = if (length > 0) std.math.clamp(dot(to, edge) / length, 0, 1) else 0;
        const away = to - edge * @as(Vec2, @splat(t));
        nearest = @min(nearest, dot(away, away));
        if ((a[1] <= from[1]) != (end[1] <= from[1])) {
            if (from[0] < a[0] + edge[0] * (from[1] - a[1]) / edge[1]) is_cut = !is_cut;
        }
    }
    // A line through the middle of a pixel halves it, whatever the last bits
    // of the distance say.
    if (nearest < 1e-8) return 0;
    const distance = @sqrt(nearest);
    return if (is_cut) -distance else distance;
}

/// The corners a border box draws: the radii of a `Contour`, resolved and
/// scaled so that no two of them overlap.
pub const Corners = struct {
    rect: Rect,
    radii: [4]Vec2,
    shapes: [4]f32,

    /// The corners of the border box `rect` that declares `contour` and the
    /// radii `own` of `Box.radius`.
    pub fn init(rect: Rect, contour: Contour, own: geometry.Corners) Corners {
        const size: Vec2 = .{ @max(rect.w, 0), @max(rect.h, 0) };
        var radii: [4]Vec2 = undefined;
        for (&radii, contour.radii, [4]f32{ own.top_left, own.top_right, own.bottom_right, own.bottom_left }) |*radius, given, length| {
            const declared = given orelse Contour.Radius{ .x = .pixels(length), .y = .pixels(length) };
            radius.* = @max(Vec2{ declared.x.resolve(size[0]), declared.y.resolve(size[1]) }, zero2);
            // css-backgrounds-3 §border-radius: a corner with one radius
            // of zero is square.
            if (radius.*[0] == 0 or radius.*[1] == 0) radius.* = zero2;
        }
        const factor = @min(adjacentScale(size, radii), oppositeScale(size, radii, contour.shapes));
        if (factor < 1) {
            for (&radii) |*radius| radius.* *= @splat(factor);
        }
        return .{ .rect = rect, .radii = radii, .shapes = contour.shapes };
    }

    /// The radius of each corner where `Box.radius` says the same corners,
    /// or null.
    pub fn plain(corners: Corners) ?geometry.Corners {
        var radii: [4]f32 = undefined;
        for (&radii, corners.radii, corners.shapes) |*radius, both, shape| {
            const is_square = both[0] == 0 or shape == Contour.square;
            if (!is_square and (shape != Contour.round or @abs(both[0] - both[1]) > 1.0 / 64.0)) return null;
            radius.* = if (is_square) 0 else both[0];
        }
        return .{ .top_left = radii[0], .top_right = radii[1], .bottom_right = radii[2], .bottom_left = radii[3] };
    }

    /// Traces the edge that is `insets` inside the border box, or outside it
    /// where an inset is negative, and appends its points to `points`, close
    /// enough together for `scale` device pixels to a length.
    pub fn trace(corners: Corners, gpa: Allocator, points: *std.ArrayList([2]f32), insets: geometry.Edges, scale: f32) Allocator.Error!Shape {
        const box = corners.rect;
        var shape: Shape = .{ .rect = .{
            .x = box.x + insets.left,
            .y = box.y + insets.top,
            .w = @max(box.w - insets.left - insets.right, 0),
            .h = @max(box.h - insets.top - insets.bottom, 0),
        } };
        const size: Vec2 = .{ @max(box.w, 0), @max(box.h, 0) };
        for (&shape.cuts, corners.radii, corners.shapes, 0..) |*cut, radius, curve, corner| {
            if (radius[0] == 0 or curve == Contour.square) continue;
            const inset: Vec2 = .{
                if (isLeft(corner)) insets.left else insets.right,
                if (isTop(corner)) insets.top else insets.bottom,
            };
            const first = points.items.len;
            try points.ensureUnusedCapacity(gpa, max_points);
            traceCorner(points, radius, radius - outsetRadius(size, radius, -inset), curve, scale);
            const traced = points.items[first..];
            if (traced.len == 0) continue;
            cut.first = @intCast(first);
            cut.len = @intCast(traced.len);
            for (traced) |point| cut.reach = @max(cut.reach, @as(Vec2, point));
        }
        return shape;
    }

    /// As `trace`, for what fills `around`, whose sides may lie past those of
    /// the edge. Each corner then cuts the side clockwise of it as well, so
    /// that no side is cut twice.
    pub fn traceIn(corners: Corners, gpa: Allocator, points: *std.ArrayList([2]f32), insets: geometry.Edges, scale: f32, around: Rect) Allocator.Error!Shape {
        const own = try corners.trace(gpa, points, insets, scale);
        if (own.rect.x <= around.x and own.rect.y <= around.y and own.rect.x + own.rect.w >= around.x + around.w and own.rect.y + own.rect.h >= around.y + around.h) return own;
        const far: Vec2 = .{ around.w + 1, around.h + 1 };
        var shape: Shape = .{ .rect = around };
        for (&shape.cuts, own.cuts, 0..) |*cut, curve, corner| {
            const beside: Vec2 = .{
                if (isLeft(corner)) own.rect.x - around.x else around.x + around.w - own.rect.x - own.rect.w,
                if (isTop(corner)) own.rect.y - around.y else around.y + around.h - own.rect.y - own.rect.h,
            };
            const first = points.items.len;
            try points.ensureUnusedCapacity(gpa, curve.len + 4);
            const takes_across = corner % 2 == 0;
            const outside = @min(beside, zero2) - @as(Vec2, @splat(1));
            const line: []const [2]f32 = if (curve.len == 0) &.{.{ 0, 0 }} else points.items[curve.first..][0..curve.len];
            const start = beside + @max(@as(Vec2, line[0]), zero2);
            const end = beside + @max(@as(Vec2, line[line.len - 1]), zero2);
            if (!takes_across) points.appendAssumeCapacity(.{ outside[0], far[1] });
            points.appendAssumeCapacity(if (takes_across) .{ outside[0], start[1] } else .{ start[0], far[1] });
            for (line) |point| points.appendAssumeCapacity(beside + @max(@as(Vec2, point), zero2));
            points.appendAssumeCapacity(if (takes_across) .{ far[0], end[1] } else .{ end[0], outside[1] });
            if (takes_across) points.appendAssumeCapacity(.{ far[0], outside[1] });
            cut.* = .{ .first = @intCast(first), .len = @intCast(points.items.len - first), .reach = if (takes_across) .{ far[0], end[1] } else .{ start[0], far[1] } };
            for (points.items[first + 1 .. points.items.len - 1]) |point| cut.reach = @max(cut.reach, @as(Vec2, point));
        }
        return shape;
    }

    /// Whether `point` is inside the edge `insets` inside the border box.
    pub fn holds(corners: Corners, insets: geometry.Edges, point: geometry.Point) bool {
        var buffer: [4 * max_points][2]f32 = undefined;
        var points: std.ArrayList([2]f32) = .initBuffer(&buffer);
        const shape = corners.trace(.failing, &points, insets, 1) catch unreachable;
        return shape.coverage(points.items, .{ point.x, point.y }, 1, false) >= 0.5;
    }

    /// How much the radii of the corners at the two ends of a side shrink
    /// to fit it, css-backgrounds-3 §corner-overlap.
    fn adjacentScale(size: Vec2, radii: [4]Vec2) f32 {
        var factor: f32 = 1;
        const sums = [_]f32{ radii[0][0] + radii[1][0], radii[1][1] + radii[2][1], radii[2][0] + radii[3][0], radii[3][1] + radii[0][1] };
        for (sums, [_]f32{ size[0], size[1], size[0], size[1] }) |sum, length| {
            if (sum > length) factor = @min(factor, length / sum);
        }
        return factor;
    }

    /// How much the radii of two corners across the box from each other
    /// shrink so that their concave curves do not meet, css-borders-4
    /// §corner-shape-constrain-radii.
    fn oppositeScale(size: Vec2, radii: [4]Vec2, shapes: [4]f32) f32 {
        var factor: f32 = 1;
        for ([_][2]usize{ .{ 0, 2 }, .{ 1, 3 } }) |pair| {
            if (shapes[pair[0]] >= 0 and shapes[pair[1]] >= 0) continue;
            if (radii[pair[0]][0] == 0 or radii[pair[1]][0] == 0) continue;
            const a = Hull.init(pair[0], size, radii[pair[0]], shapes[pair[0]]);
            const b = Hull.init(pair[1], size, radii[pair[1]], shapes[pair[1]]);
            factor = @min(factor, a.scaleBeside(b));
        }
        return @max(factor, 0);
    }
};

/// The edge of an element with a contour, and how far inside it the border
/// ends.
pub const Edge = struct {
    corners: Corners,
    widths: geometry.Edges,

    /// The edge of the element at `rect` that declares `contour`, the radii
    /// `own` of `Box.radius` and a border of `widths`. `insets` are its
    /// border and its padding.
    pub fn init(rect: Rect, contour: Contour, own: geometry.Corners, widths: geometry.Edges, insets: geometry.Edges) Edge {
        const declared = contour.border_shape orelse return .{ .corners = .init(rect, contour, own), .widths = widths };
        var outer = shaped(declared.outer, rect, widths, insets);
        if (declared.inner) |edge| {
            const from = outer.rect;
            const to = shaped(edge, rect, widths, insets).rect;
            return .{ .corners = outer, .widths = .{
                .top = @max(to.y - from.y, 0),
                .right = @max(from.x + from.w - to.x - to.w, 0),
                .bottom = @max(from.y + from.h - to.y - to.h, 0),
                .left = @max(to.x - from.x, 0),
            } };
        }
        // css-borders-4 §border-shape-prop: the stroke is as wide as the
        // first side that has a border.
        const width = for ([_]f32{ widths.top, widths.left, widths.bottom, widths.right }) |width| {
            if (width > 0) break width;
        } else 0;
        const half = width / 2;
        outer.rect = .{ .x = outer.rect.x - half, .y = outer.rect.y - half, .w = outer.rect.w + width, .h = outer.rect.h + width };
        for (&outer.radii) |*radius| {
            if (radius.*[0] != 0) radius.* += @splat(half);
        }
        return .{ .corners = outer, .widths = .all(width) };
    }

    /// Whether a border shape of `contour` has no area in the element at
    /// `rect`, which then shows no background.
    pub fn isCollapsed(rect: Rect, contour: Contour, widths: geometry.Edges, insets: geometry.Edges) bool {
        const declared = contour.border_shape orelse return false;
        for ([_]?style.paint.BorderShape.Edge{ declared.outer, declared.inner }) |edge| {
            const box = shaped(edge orelse continue, rect, widths, insets).rect;
            if (box.w <= 0 or box.h <= 0) return true;
        }
        return false;
    }

    /// The corners that the border of the element at `rect` ends at, where
    /// the second shape of its `contour` gives others than those of the edge
    /// moved in by its widths, or null. The rest is as `init` takes it.
    pub fn innerOf(edge: Edge, rect: Rect, contour: Contour, widths: geometry.Edges, insets: geometry.Edges) ?Corners {
        const shape = contour.border_shape orelse return null;
        const inner = shaped(shape.inner orelse return null, rect, widths, insets);
        const size: Vec2 = .{ @max(edge.corners.rect.w, 0), @max(edge.corners.rect.h, 0) };
        for (inner.radii, edge.corners.radii, 0..) |own, outer, corner| {
            const inset: Vec2 = .{
                if (isLeft(corner)) edge.widths.left else edge.widths.right,
                if (isTop(corner)) edge.widths.top else edge.widths.bottom,
            };
            const moved = if (outer[0] == 0) zero2 else @max(outsetRadius(size, outer, -inset), zero2);
            if (@reduce(.Max, @abs(own - moved)) > 1.0 / 64.0) return inner;
        }
        return null;
    }

    /// `Corners.plain` where the edge is that of the box `rect` with a
    /// border of `widths`, or null.
    pub fn plainOf(edge: Edge, rect: Rect, widths: geometry.Edges) ?geometry.Corners {
        if (!std.meta.eql(edge.corners.rect, rect) or !std.meta.eql(edge.widths, widths)) return null;
        return edge.corners.plain();
    }

    /// The rounded box that `edge` draws for the element at `rect`.
    fn shaped(edge: style.paint.BorderShape.Edge, rect: Rect, widths: geometry.Edges, insets: geometry.Edges) Corners {
        const box = switch (edge.box) {
            .border_box => rect,
            .padding_box => shrunk(rect, widths),
            .content_box => shrunk(rect, insets),
            .half_border_box => shrunk(rect, .{ .top = widths.top / 2, .right = widths.right / 2, .bottom = widths.bottom / 2, .left = widths.left / 2 }),
        };
        switch (edge.shape) {
            .inset => |inset| return .init(shrunk(box, .{
                .top = inset.top.resolve(box.h),
                .right = inset.right.resolve(box.w),
                .bottom = inset.bottom.resolve(box.h),
                .left = inset.left.resolve(box.w),
            }), .{}, inset.radius),
            .circle => |circle| {
                const center: geometry.Point = .{ .x = circle.center.x.resolve(box.w), .y = circle.center.y.resolve(box.h) };
                return oval(box, center, @splat(circle.radius.ofCircle(center, .{ .w = box.w, .h = box.h })));
            },
            .ellipse => |ellipse| {
                const center: geometry.Point = .{ .x = ellipse.center.x.resolve(box.w), .y = ellipse.center.y.resolve(box.h) };
                const size: geometry.Size = .{ .w = box.w, .h = box.h };
                return oval(box, center, .{ ellipse.x.ofEllipse(false, center, size), ellipse.y.ofEllipse(true, center, size) });
            },
            .polygon => return .init(box, .{}, .{}),
        }
    }

    fn oval(box: Rect, center: geometry.Point, given: Vec2) Corners {
        const radii = @max(given, zero2);
        return .{
            .rect = .{ .x = box.x + center.x - radii[0], .y = box.y + center.y - radii[1], .w = 2 * radii[0], .h = 2 * radii[1] },
            .radii = @splat(if (radii[0] == 0 or radii[1] == 0) zero2 else radii),
            .shapes = @splat(Contour.round),
        };
    }

    fn shrunk(rect: Rect, by: geometry.Edges) Rect {
        return .{
            .x = rect.x + by.left,
            .y = rect.y + by.top,
            .w = @max(rect.w - by.left - by.right, 0),
            .h = @max(rect.h - by.top - by.bottom, 0),
        };
    }
};

/// The convex polygon around what a corner cuts out, css-borders-4's
/// "normalized inner corner hull" placed in its box.
const Hull = struct {
    /// The corner of the box, which the polygon scales about.
    corner: Vec2,
    /// The other points, from the corner.
    points: [4]Vec2,

    fn init(corner: usize, size: Vec2, radius: Vec2, shape: f32) Hull {
        const toward: Vec2 = .{ if (isLeft(corner)) 1 else -1, if (isTop(corner)) 1 else -1 };
        const center = radius * toward;
        // From the center of the corner's curve, whose axes are 1 at the
        // sides. A convex corner's polygon is a triangle.
        const cut = if (shape < 0) 1 - 2 * halfCorner(shape) else 0;
        const across: Vec2 = .{ center[0], 0 };
        const down: Vec2 = .{ 0, center[1] };
        const share: Vec2 = @splat(cut);
        return .{
            .corner = .{ if (isLeft(corner)) 0 else size[0], if (isTop(corner)) 0 else size[1] },
            .points = .{ across, across + down * share, down + across * share, down },
        };
    }

    /// The largest factor up to 1 that both polygons can be scaled by, each
    /// about its corner, and not overlap. Two convex polygons are apart
    /// where a line along an edge of one of them parts them, and how far
    /// each reaches along that line's normal grows with the factor.
    fn scaleBeside(a: Hull, b: Hull) f32 {
        var best: f32 = 0;
        for ([_]Hull{ a, b }) |hull| {
            var from = zero2;
            for (0..hull.points.len + 1) |i| {
                const to = if (i < hull.points.len) hull.points[i] else zero2;
                defer from = to;
                const edge = to - from;
                for ([_]Vec2{ .{ -edge[1], edge[0] }, .{ edge[1], -edge[0] } }) |normal| {
                    if (dot(normal, normal) == 0) continue;
                    const gap = dot(normal, b.corner - a.corner);
                    if (gap < 0) continue;
                    var reach: f32 = 0;
                    for (a.points) |point| reach = @max(reach, dot(normal, point));
                    var back: f32 = 0;
                    for (b.points) |point| back = @min(back, dot(normal, point));
                    best = @max(best, if (reach - back > 0) gap / (reach - back) else 1);
                }
            }
        }
        return @min(best, 1);
    }
};

/// The most points one corner has: a curve of `max_steps` steps, and the
/// miter at each end of it.
const max_points = max_steps + 3;
const max_steps = 48;

/// Appends the line that cuts a corner of the used radius `radius` out of
/// an edge `inset` inside the border box, css-borders-4's "border-aligned
/// corner clip-out path", as lengths from the edge's corner into the box.
/// Nothing is appended where nothing is cut.
fn traceCorner(points: *std.ArrayList([2]f32), radius: Vec2, inset: Vec2, shape: f32, scale: f32) void {
    // The specification's start is the end on the box's left or right
    // side, and its V3 and V2 are down and across here.
    const down: Vec2 = .{ 0, 1 };
    const across: Vec2 = .{ 1, 0 };
    const start_inset, const end_inset = inset;
    const start_radius, const end_radius = radius;
    const origin = -inset;
    const original_start = origin + Vec2{ 0, end_radius };
    const original_end = origin + Vec2{ start_radius, 0 };

    const control = std.math.clamp((@sqrt(2.0) + 1.0) * halfCorner(shape) - 1.0 / @sqrt(2.0), 0, 1);
    const skew = std.math.clamp(end_inset - start_inset, -start_radius, end_radius);
    if (shape <= 0 and (skew == -start_radius or skew == end_radius)) return;
    var start_control = control;
    var end_control = control;
    if (skew != 0) {
        const root = @sqrt(@max(start_radius * start_radius + end_radius * end_radius - skew * skew, 0));
        const bevel_x = end_radius * skew + start_radius * root;
        const bevel_y = -start_radius * skew + end_radius * root;
        const bevel = start_radius * bevel_y / (start_radius * bevel_y + end_radius * bevel_x);
        start_control = if (shape < 0) bevel * (2 * control) else 1 - (1 - bevel) * (2 * (1 - control));
        end_control = 2 * control - start_control;
    }
    const start_normal = normalized(down * @as(Vec2, @splat((1 - start_control) * start_radius)) + across * @as(Vec2, @splat(start_control * end_radius)));
    const end_normal = normalized(down * @as(Vec2, @splat(end_control * start_radius)) + across * @as(Vec2, @splat((1 - end_control) * end_radius)));
    var start = original_start + start_normal * @as(Vec2, @splat(start_inset));
    var end = original_end + end_normal * @as(Vec2, @splat(end_inset));
    const start_tangent: Vec2 = .{ start_normal[1], -start_normal[0] };
    const end_tangent: Vec2 = .{ end_normal[1], -end_normal[0] };

    var miter_start = start;
    var miter_end = end;
    if (start_inset < 0) {
        miter_start = crossing(start, start_tangent, zero2, down) orelse start;
        if (shape >= 0) start = miter_start;
    }
    if (end_inset < 0) {
        miter_end = crossing(end, end_tangent, zero2, across) orelse end;
        if (shape >= 0) end = miter_end;
    }

    points.appendAssumeCapacity(miter_start);
    if (shape < 0 and start_inset < 0 and end_inset < 0) {
        if (selfCrossing(miter_start, start, miter_end, end, radius, inset)) |met| {
            points.appendAssumeCapacity(met);
            points.appendAssumeCapacity(miter_end);
            return;
        }
    }
    const inner: Vec2 = .{ end[0], start[1] };
    if (shape == Contour.notch) {
        points.appendAssumeCapacity(inner);
    } else if (shape != 0) {
        // Between a bevel and a scoop the curve is a quarter of an ellipse
        // whose center is where the tangents at its ends meet.
        const is_shallow = shape < 0 and shape > -1;
        const center: Vec2 = if (is_shallow)
            crossing(start, start_tangent, end, end_tangent) orelse start
        else if (shape < 0)
            .{ start[0], end[1] }
        else
            inner;
        const power = 2 / @exp2(@abs(shape));
        const steps = stepsOf(radius, scale);
        for (0..steps + 1) |i| {
            const angle = std.math.pi / 2.0 * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
            const sine = @max(@sin(angle), 0);
            const cosine = @max(@cos(angle), 0);
            const x, const y = if (is_shallow)
                .{ 1 - cosine, 1 - sine }
            else
                .{ std.math.pow(f32, sine, power), std.math.pow(f32, cosine, power) };
            points.appendAssumeCapacity(center + (end - center) * @as(Vec2, @splat(x)) + (start - center) * @as(Vec2, @splat(y)));
        }
    }
    points.appendAssumeCapacity(miter_end);
}

/// Where the straight ends of a concave corner far outside the border box
/// meet before its curve starts, or null where they do not.
fn selfCrossing(miter_start: Vec2, start: Vec2, miter_end: Vec2, end: Vec2, radius: Vec2, inset: Vec2) ?Vec2 {
    if (-inset[1] >= radius[0]) {
        if (crossingWithin(miter_start, start, miter_end, end)) |met| return met;
    }
    if (-inset[0] >= radius[1]) return crossingWithin(miter_end, end, miter_start, start);
    return null;
}

/// How many steps a curve of `radius` takes so that none leaves it by more
/// than about a twentieth of a device pixel.
fn stepsOf(radius: Vec2, scale: f32) usize {
    const steps = @ceil(2.5 * @sqrt(@max(radius[0], radius[1]) * scale));
    return @intFromFloat(std.math.clamp(steps, 4, max_steps));
}

/// The point of a superellipse of parameter `shape` on the diagonal of its
/// corner, css-borders-4's "normalized superellipse half corner".
pub fn halfCorner(shape: f32) f32 {
    if (shape == Contour.square) return 1;
    if (shape == Contour.notch) return 0;
    const convex = @exp2(-1 / @exp2(@abs(shape)));
    return if (shape < 0) 1 - convex else convex;
}

/// The radius of an edge `outset` outside a box of `size`, whose corner has
/// `radius`: a small radius grows by less than the outset, css-borders-4's
/// "outset-adjusted border radius". An outset may be negative.
pub fn outsetRadius(size: Vec2, radius: Vec2, outset: Vec2) Vec2 {
    if (size[0] <= 0 or size[1] <= 0) return radius + outset;
    const share = 2 * @min(radius[0] / size[0], radius[1] / size[1]);
    var grown: [2]f32 = undefined;
    for (&grown, @as([2]f32, radius), @as([2]f32, outset)) |*to, from, by| {
        if (from > by or share > 1) {
            to.* = from + by;
            continue;
        }
        const rest = 1 - from / by;
        to.* = from + by * (1 - rest * rest * rest * (1 - share * share * share));
    }
    return grown;
}

/// Where the line through `a` along `a_way` meets the one through `b` along
/// `b_way`, or null where they are parallel.
fn crossing(a: Vec2, a_way: Vec2, b: Vec2, b_way: Vec2) ?Vec2 {
    const across = cross(a_way, b_way);
    if (@abs(across) < 1e-6) return null;
    return a + a_way * @as(Vec2, @splat(cross(b - a, b_way) / across));
}

/// Where the segment from `a` to `b` meets the line through `c` and `d`.
fn crossingWithin(a: Vec2, b: Vec2, c: Vec2, d: Vec2) ?Vec2 {
    const across = cross(b - a, d - c);
    if (@abs(across) < 1e-6) return null;
    const t = cross(c - a, d - c) / across;
    return if (t >= 0 and t <= 1) a + (b - a) * @as(Vec2, @splat(t)) else null;
}

fn dot(a: Vec2, b: Vec2) f32 {
    return @reduce(.Add, a * b);
}

fn cross(a: Vec2, b: Vec2) f32 {
    return a[0] * b[1] - a[1] * b[0];
}

fn normalized(v: Vec2) Vec2 {
    const length = @sqrt(dot(v, v));
    return if (length > 0) v / @as(Vec2, @splat(length)) else v;
}

fn isLeft(corner: usize) bool {
    return corner == 0 or corner == 3;
}

fn isTop(corner: usize) bool {
    return corner < 2;
}

const testing = std.testing;

/// The share of the pixel at `x` and `y` inside the edge `insets` inside a
/// box 100 by 80 with every corner `radius` and of `shape`.
fn shareAt(radius: f32, shape: f32, insets: geometry.Edges, x: f32, y: f32) !f32 {
    var points: std.ArrayList([2]f32) = .empty;
    defer points.deinit(testing.allocator);
    const corners: Corners = .init(.{ .w = 100, .h = 80 }, .{
        .shapes = @splat(shape),
    }, .all(radius));
    const traced = try corners.trace(testing.allocator, &points, insets, 1);
    return traced.coverage(points.items, .{ x, y }, 1, true);
}

test "a contour cuts each corner by its shape (css-borders-4 §corner-shape-value)" {
    // A point 6 across and 6 down from the corner is inside a circle of
    // radius 20, and outside a bevel and a notch.
    try testing.expectEqual(1, try shareAt(20, Contour.round, .{}, 7, 7));
    try testing.expectEqual(0, try shareAt(20, Contour.round, .{}, 5, 5));
    try testing.expectEqual(0, try shareAt(20, Contour.bevel, .{}, 7, 7));
    try testing.expectEqual(1, try shareAt(20, Contour.bevel, .{}, 11, 11));
    try testing.expectEqual(0, try shareAt(20, Contour.scoop, .{}, 13, 13));
    try testing.expectEqual(1, try shareAt(20, Contour.scoop, .{}, 15, 15));
    try testing.expectEqual(0, try shareAt(20, Contour.notch, .{}, 19.5, 19.5));
    try testing.expectEqual(1, try shareAt(20, Contour.notch, .{}, 20.5, 19.5));
    try testing.expectEqual(1, try shareAt(20, Contour.squircle, .{}, 4, 4));
    try testing.expectEqual(0, try shareAt(20, Contour.squircle, .{}, 2, 2));
    try testing.expectEqual(1, try shareAt(20, Contour.square, .{}, 0.5, 0.5));
    // The other corners mirror the first.
    try testing.expectEqual(0, try shareAt(20, Contour.notch, .{}, 80.5, 60.5));
    try testing.expectEqual(1, try shareAt(20, Contour.notch, .{}, 79.5, 60.5));
    try testing.expectEqual(0, try shareAt(20, Contour.notch, .{}, 19.5, 60.5));
    try testing.expectEqual(0, try shareAt(20, Contour.notch, .{}, 80.5, 19.5));
}

test "an inner edge keeps the border's width along a corner (css-borders-4 §corner-shape-rendering)" {
    const border: geometry.Edges = .all(10);
    // A circle's inner edge has the radius less the width.
    try testing.expectEqual(0, try shareAt(40, Contour.round, border, 18, 18));
    try testing.expectEqual(1, try shareAt(40, Contour.round, border, 20, 20));
    // A scoop's has its radius and the width, about the same center.
    try testing.expectEqual(0, try shareAt(20, Contour.scoop, border, 20, 20));
    try testing.expectEqual(1, try shareAt(20, Contour.scoop, border, 22.5, 22.5));
    // A bevel's moves in along its normal: it crosses the diagonal at half
    // the radius and the width over the square root of two.
    try testing.expectEqual(0, try shareAt(20, Contour.bevel, border, 16, 16));
    try testing.expectEqual(1, try shareAt(20, Contour.bevel, border, 18, 18));
    // A notch's moves in along both axes.
    try testing.expectEqual(0, try shareAt(20, Contour.notch, border, 29.5, 29.5));
    try testing.expectEqual(1, try shareAt(20, Contour.notch, border, 30.5, 15));
}

test "radii across and down draw an ellipse, and equal ones an ordinary corner (css-backgrounds-3 §border-radius)" {
    const half: Contour.Radius = .{ .x = .share(0.5), .y = .share(0.5) };
    const wide: Corners = .init(.{ .w = 100, .h = 50 }, .{ .radii = @splat(half) }, .{});
    try testing.expectEqual(null, wide.plain());
    try testing.expectEqual(Vec2{ 50, 25 }, wide.radii[2]);
    const square: Corners = .init(.{ .w = 60, .h = 60 }, .{ .radii = @splat(half) }, .{});
    try testing.expectEqual(geometry.Corners.all(30), square.plain().?);
    // Radii larger than a side shrink together.
    const over: Corners = .init(.{ .w = 100, .h = 50 }, .{ .radii = @splat(.{ .x = .pixels(100), .y = .pixels(20) }) }, .{});
    try testing.expectEqual(Vec2{ 50, 10 }, over.radii[0]);
}

test "concave corners across from each other shrink until they do not meet (css-borders-4 §corner-shape-constrain-radii)" {
    const large: Contour.Radius = .{ .x = .share(0.8), .y = .share(0.8) };
    const declared: Contour = .{ .radii = .{ large, .{}, large, .{} }, .shapes = @splat(Contour.notch) };
    const notched: Corners = .init(.{ .w = 100, .h = 100 }, declared, .{});
    try testing.expectApproxEqAbs(@as(f32, 50), notched.radii[0][0], 0.01);
    // Convex corners stay as they are.
    var round = declared;
    round.shapes = @splat(Contour.round);
    try testing.expectApproxEqAbs(@as(f32, 80), Corners.init(.{ .w = 100, .h = 100 }, round, .{}).radii[0][0], 0.01);
}

test "a small corner grows by less than its outset (css-borders-4 §corner-shaping)" {
    const size: Vec2 = .{ 100, 100 };
    try testing.expectEqual(Vec2{ 30, 30 }, outsetRadius(size, .{ 20, 20 }, .{ 10, 10 }));
    const grown = outsetRadius(size, .{ 5, 5 }, .{ 20, 20 });
    try testing.expect(grown[0] > 5 and grown[0] < 25);
    try testing.expectEqual(Vec2{ 10, 10 }, outsetRadius(size, .{ 20, 20 }, .{ -10, -10 }));
}

test "a border shape alone is stroked by the border, and two hold it between them (css-borders-4 §border-shape-prop)" {
    const BorderShape = style.paint.BorderShape;
    const rect: Rect = .{ .w = 100, .h = 60 };
    const border: geometry.Edges = .all(10);
    const circle: style.ClipPath = .{ .circle = .{ .radius = .{ .length = .pixels(20) } } };
    const alone: BorderShape = .{ .outer = .{ .shape = circle, .box = .half_border_box } };
    const stroked: Edge = .init(rect, .{ .border_shape = &alone }, .all(4), border, border);
    try testing.expectEqual(Rect{ .x = 25, .y = 5, .w = 50, .h = 50 }, stroked.corners.rect);
    try testing.expectEqual(@as([4]Vec2, @splat(.{ 25, 25 })), stroked.corners.radii);
    try testing.expectEqual(border, stroked.widths);
    const small: style.ClipPath = .{ .circle = .{ .radius = .{ .length = .pixels(12) } } };
    const two: BorderShape = .{ .outer = .{ .shape = circle, .box = .border_box }, .inner = .{ .shape = small, .box = .padding_box } };
    const between: Edge = .init(rect, .{ .border_shape = &two }, .{}, border, border);
    try testing.expectEqual(Rect{ .x = 30, .y = 10, .w = 40, .h = 40 }, between.corners.rect);
    try testing.expectEqual(geometry.Edges.all(8), between.widths);
    // A shape with sharp corners keeps them under the stroke.
    const sharp: BorderShape = .{ .outer = .{ .shape = .{ .inset = .{} }, .box = .half_border_box } };
    const square: Edge = .init(rect, .{ .border_shape = &sharp }, .all(4), border, border);
    try testing.expectEqual(geometry.Corners{}, square.plainOf(rect, border).?);
}
