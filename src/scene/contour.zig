//! The contour of a box whose corners a single radius does not say:
//! radii that differ across and down, and css-borders-4's `corner-shape`
//! and `border-shape`. `Corners` finds the radii a box uses and traces the
//! edge of the box, or of the box moved in or out from it, as a line of
//! points at each corner (css-borders-4 §corner-shape-rendering), and
//! `Outline` traces a shape that is no box. `Shape.coverage` then says how
//! much of a pixel is inside, as both renderers and the hit test ask it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const space = @import("../space.zig");
const Outline = @import("Outline.zig");
const Figure = style.shape.Figure;
const Rect = geometry.Rect;
const Contour = style.paint.Contour;

/// Two lengths, across and down.
pub const Vec2 = @Vector(2, f32);
const zero2: Vec2 = @splat(0);

/// A traced edge: a rectangle and what is cut out of each of its corners, or
/// an outline that the rectangle holds.
pub const Shape = struct {
    rect: Rect,
    cuts: [4]Cut = @splat(.{}),
    /// Whether the cut of each corner goes on along the side clockwise of it.
    cuts_sides: bool = false,
    outline: ?Outline = null,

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
        if (shape.outline) |outline| return outline.coverage(points, (point - low) * by, scale);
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

    /// The edge with its rectangle at `corner` and its points, those of
    /// `points`, in `into`.
    pub fn moved(shape: Shape, gpa: Allocator, points: []const [2]f32, into: *std.ArrayList([2]f32), corner: geometry.Point) Allocator.Error!Shape {
        var result = shape;
        result.rect.x = corner.x;
        result.rect.y = corner.y;
        if (result.outline) |*outline| {
            outline.first = @intCast(into.items.len);
            try into.appendSlice(gpa, points[shape.outline.?.first..][0 .. 2 * @as(usize, outline.len)]);
        }
        for (&result.cuts, shape.cuts) |*to, from| {
            to.first = @intCast(into.items.len);
            try into.appendSlice(gpa, points[from.first..][0..from.len]);
        }
        return result;
    }

    /// The edge that this one, whose points are in `points`, makes on the
    /// screen, where `map` takes it and makes a length `by` times as long.
    /// Appends its points to `into`. The sides of the rectangle count when
    /// `has_sides`, as in `coverage`.
    pub fn through(shape: *const Shape, gpa: Allocator, points: []const [2]f32, into: *std.ArrayList([2]f32), map: space.Homography, by: f32, scale: f32, has_sides: bool) Allocator.Error!Shape {
        const corner: Vec2 = .{ shape.rect.x, shape.rect.y };
        var buffer: [8 * (max_points + 2)][2]f32 = undefined;
        var lines: std.ArrayList([2]f32) = .initBuffer(&buffer);
        const outline, const rect = if (shape.outline) |*outline|
            try outline.through(gpa, points, corner, into, map, by, scale)
        else
            try shape.around(points, &lines, if (has_sides or shape.cuts_sides) 0 else 2 / @max(by, 0.01)).through(gpa, lines.items, corner, into, map, by, scale);
        return .{ .rect = rect, .outline = outline };
    }

    /// The outline of what the corners leave of the rectangle, clockwise
    /// from the top left, with its lines in `lines`. Each side lies `past`
    /// the rectangle's.
    fn around(shape: *const Shape, points: []const [2]f32, lines: *std.ArrayList([2]f32), past: f32) Outline {
        const size: Vec2 = .{ shape.rect.w, shape.rect.h };
        for (shape.cuts, 0..) |cut, corner| {
            const goes_down = corner % 2 != 0;
            var line = points[cut.first..][0..cut.len];
            if (shape.cuts_sides) line = line[if (goes_down) 2 else 1 .. line.len - @as(usize, if (goes_down) 1 else 2)];
            const count = line.len + 2;
            for (0..count) |i| {
                const at = if (goes_down) count - 1 - i else i;
                // The ends go straight out of the box.
                const from: Vec2 = if (line.len == 0)
                    @splat(-past)
                else if (at == 0)
                    .{ -past, @max(line[0][1], 0) }
                else if (at == count - 1)
                    .{ @max(line[line.len - 1][0], 0), -past }
                else
                    @max(@as(Vec2, line[at - 1]), zero2);
                const point: [2]f32 = .{ if (isLeft(corner)) from[0] else size[0] - from[0], if (isTop(corner)) from[1] else size[1] - from[1] };
                if (lines.items.len != 0) lines.appendAssumeCapacity(point);
                lines.appendAssumeCapacity(point);
            }
        }
        lines.appendAssumeCapacity(lines.items[0]);
        const len: u32 = @intCast(lines.items.len / 2);
        return .{ .len = len, .drawn = len };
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
            const declared: Contour.Radius = switch (given) {
                .box => .{ .x = .pixels(length), .y = .pixels(length) },
                .radius => |held| held,
                .calculated => |calculated| calculated.in(size),
            };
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

    /// Whether no corner is anything but the point where two sides meet.
    pub fn isSquare(corners: *const Corners) bool {
        for (corners.radii, corners.shapes) |radius, shape| {
            if (radius[0] != 0 and shape != Contour.square) return false;
        }
        return true;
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
        for (&shape.cuts, corners.radii, corners.shapes, 0..) |*cut, radius, curve, corner| {
            if (radius[0] == 0 or curve == Contour.square) continue;
            const first = points.items.len;
            try points.ensureUnusedCapacity(gpa, max_points);
            corners.traceAt(corner, points, insets, scale);
            const traced = points.items[first..];
            if (traced.len == 0) continue;
            cut.first = @intCast(first);
            cut.len = @intCast(traced.len);
            for (traced) |point| cut.reach = @max(cut.reach, @as(Vec2, point));
        }
        return shape;
    }

    /// Appends the points that `trace` takes for `corner`, which has a radius
    /// and is not square, to `points`, which has room for `max_points`.
    pub fn traceAt(corners: Corners, corner: usize, points: *std.ArrayList([2]f32), insets: geometry.Edges, scale: f32) void {
        const radius = corners.radii[corner];
        const curve = corners.shapes[corner];
        const size: Vec2 = .{ @max(corners.rect.w, 0), @max(corners.rect.h, 0) };
        const inset: Vec2 = .{
            if (isLeft(corner)) insets.left else insets.right,
            if (isTop(corner)) insets.top else insets.bottom,
        };
        traceCorner(points, radius, radius - outsetRadius(size, radius, -inset), curve, scale);
    }

    /// As `trace`, for what fills `around`, whose sides may lie past those of
    /// the edge. Each corner then cuts the side clockwise of it as well, so
    /// that no side is cut twice.
    pub fn traceIn(corners: Corners, gpa: Allocator, points: *std.ArrayList([2]f32), insets: geometry.Edges, scale: f32, around: Rect) Allocator.Error!Shape {
        const own = try corners.trace(gpa, points, insets, scale);
        if (own.rect.x <= around.x and own.rect.y <= around.y and own.rect.x + own.rect.w >= around.x + around.w and own.rect.y + own.rect.h >= around.y + around.h) return own;
        const far: Vec2 = .{ around.w + 1, around.h + 1 };
        var shape: Shape = .{ .rect = around, .cuts_sides = true };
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

/// One edge of an element with a contour: a box with its corners, or a
/// figure that is no box, and how far from it the edge is.
pub const Side = union(enum) {
    box: struct {
        corners: Corners,
        /// How far inside the box the edge is.
        insets: geometry.Edges = .{},
    },
    figure: struct { figure: Figure, form: Outline.Form },

    /// The edge that is `by` outside `figure`. A sharp corner stays one.
    pub fn of(figure: Figure, by: f32) Side {
        var corners: Corners = switch (figure) {
            .box => |placed| placed.corners,
            .oval => |oval| .{
                .rect = figure.bounds(),
                .radii = @splat(if (oval.radii.w == 0 or oval.radii.h == 0) zero2 else .{ oval.radii.w, oval.radii.h }),
                .shapes = @splat(Contour.round),
            },
            .polygon, .path, .calculated_polygon, .calculated_path => rounded: {
                const rect, const radii = figure.plain() orelse return .{ .figure = .{ .figure = figure, .form = .{ .edge = by } } };
                break :rounded .init(rect, .{}, radii);
            },
        };
        const rect = &corners.rect;
        rect.* = .{ .x = rect.x - by, .y = rect.y - by, .w = rect.w + 2 * by, .h = rect.h + 2 * by };
        for (&corners.radii) |*radius| {
            if (radius.*[0] != 0) radius.* += @splat(by);
        }
        return .{ .box = .{ .corners = corners } };
    }

    /// The edge `by` inside this one. A figure's moves in by the same at
    /// every side.
    pub fn movedIn(side: Side, by: geometry.Edges) Side {
        var moved = side;
        switch (moved) {
            .box => |*box| {
                const from = box.insets;
                box.insets = .{ .top = from.top + by.top, .right = from.right + by.right, .bottom = from.bottom + by.bottom, .left = from.left + by.left };
            },
            .figure => |*drawn| drawn.form.edge -= by.top,
        }
        return moved;
    }

    /// Traces the edge, whose points it appends to `points`, close enough
    /// together for `scale` device pixels to a length. The sides of a box cut
    /// nothing, unless `held`, which holds all that the edge cuts, lies past
    /// one.
    pub fn trace(side: *const Side, gpa: Allocator, points: *std.ArrayList([2]f32), scale: f32, held: ?Rect) Allocator.Error!Shape {
        switch (side.*) {
            .box => |*box| return if (held) |rect|
                box.corners.traceIn(gpa, points, box.insets, scale, rect)
            else
                box.corners.trace(gpa, points, box.insets, scale),
            .figure => |*drawn| {
                const outline, const rect, _ = try Outline.trace(&drawn.figure, gpa, points, drawn.form, scale);
                return .{ .rect = rect, .outline = outline };
            },
        }
    }

    /// The box whose corners the edge has, or for a figure that has none the
    /// box around it.
    pub fn boxOf(side: *const Side) Corners {
        return switch (side.*) {
            .box => |box| box.corners,
            .figure => |*drawn| .{ .rect = Outline.boundsOf(&drawn.figure, drawn.form), .radii = @splat(zero2), .shapes = @splat(Contour.round) },
        };
    }

    /// The smallest rectangle that holds the edge.
    pub fn bounds(side: *const Side) Rect {
        const rect = side.boxOf().rect;
        const insets: geometry.Edges = if (side.* == .box) side.box.insets else .{};
        return .{
            .x = rect.x + insets.left,
            .y = rect.y + insets.top,
            .w = @max(rect.w - insets.left - insets.right, 0),
            .h = @max(rect.h - insets.top - insets.bottom, 0),
        };
    }

    /// Whether `point` is inside the edge.
    pub fn contains(side: *const Side, point: geometry.Point) bool {
        if (side.* == .box) {
            const rect = side.box.corners.rect;
            const insets = side.box.insets;
            if (point.x < rect.x + insets.left or point.x >= rect.x + rect.w - insets.right) return false;
            if (point.y < rect.y + insets.top or point.y >= rect.y + rect.h - insets.bottom) return false;
        }
        return side.holds(point);
    }

    /// `contains` where the sides of a box do not count, only what its
    /// corners cut away.
    pub fn holds(side: *const Side, point: geometry.Point) bool {
        return switch (side.*) {
            .box => |*box| box.corners.holds(box.insets, point),
            .figure => |*drawn| Outline.holds(&drawn.figure, drawn.form.edge, point),
        };
    }
};

/// The edges of an element with a contour, between which its border is.
pub const Edge = struct {
    outer: Side,
    inner: Side,
    /// How wide the border is at each side of a box. Two shapes that differ
    /// in more than their size leave them zero.
    widths: geometry.Edges,
    shaped: ?Shaped = null,

    /// What a border shape says past its edges.
    pub const Shaped = struct {
        /// The side whose color the border takes.
        relevant: BoxSide,
        /// The shape that the border is a stroke along, and null where the
        /// border fills what is between two.
        stroked: ?Figure,
        /// Whether one of the shapes encloses nothing, for which the element
        /// shows no background.
        is_collapsed: bool,
        /// Whether a box draws what is between the edges.
        is_box: bool,

        /// The style that the border takes from `styles`: that of the
        /// relevant side along a stroke, and none that shows between two
        /// shapes, which the border fills.
        pub fn styleIn(shaped: Shaped, styles: style.BorderStyles) style.BorderStyle {
            return if (shaped.stroked == null) .solid else shaped.relevant.styleIn(styles);
        }
    };

    /// The edges of the element at `rect` whose corners `declared` gives,
    /// with the radii `own` of `Box.radius` and a border of `widths`.
    pub fn ofBox(rect: Rect, declared: Contour, own: geometry.Corners, widths: geometry.Edges) Edge {
        const corners: Corners = .init(rect, declared, own);
        return .{ .outer = .{ .box = .{ .corners = corners } }, .inner = .{ .box = .{ .corners = corners, .insets = widths } }, .widths = widths };
    }

    /// The edges that `declared` gives an element of `boxes`, whose border
    /// takes its width and its color from `relevant`.
    pub fn ofShape(declared: *const style.paint.BorderShape, boxes: style.shape.Boxes, relevant: BoxSide) Edge {
        const figure = declared.outer.figureIn(boxes);
        const bounds = figure.bounds();
        var shaped: Shaped = .{ .relevant = relevant, .stroked = null, .is_collapsed = !(bounds.w > 0 and bounds.h > 0), .is_box = false };
        if (declared.inner) |inner| {
            const from: Side = .of(figure, 0);
            const inside = inner.figureIn(boxes);
            const held = inside.bounds();
            shaped.is_collapsed = shaped.is_collapsed or !(held.w > 0 and held.h > 0);
            const to: Side = .of(inside, 0);
            const widths = widthsBetween(&from, &to);
            shaped.is_box = widths != null;
            return .{ .outer = from, .inner = to, .widths = widths orelse .{}, .shaped = shaped };
        }
        const width = relevant.of(boxes.widths);
        const outer: Side = .of(figure, width / 2);
        shaped.stroked = figure;
        shaped.is_box = outer == .box;
        return .{ .outer = outer, .inner = outer.movedIn(.all(width)), .widths = .all(width), .shaped = shaped };
    }

    /// The edge of what a row or a column paints under a cell of these
    /// edges: its outer edge, or the shape that its border is drawn along.
    pub fn underCell(edge: *const Edge) Side {
        const shaped = edge.shaped orelse return edge.outer;
        return if (shaped.stroked) |figure| .of(figure, 0) else edge.outer;
    }

    /// How wide the border is that a box draws between two edges, or null
    /// where they are not those of one box.
    fn widthsBetween(outer: *const Side, inner: *const Side) ?geometry.Edges {
        if (outer.* != .box or inner.* != .box) return null;
        const from = outer.box.corners;
        const to = inner.box.corners;
        const widths: geometry.Edges = .{
            .top = to.rect.y - from.rect.y,
            .right = from.rect.x + from.rect.w - to.rect.x - to.rect.w,
            .bottom = from.rect.y + from.rect.h - to.rect.y - to.rect.h,
            .left = to.rect.x - from.rect.x,
        };
        if (@min(widths.top, widths.right, widths.bottom, widths.left) < 0) return null;
        for (from.radii, to.radii, 0..) |radius, inside, corner| {
            const rest = @max(radius - Vec2{ if (isLeft(corner)) widths.left else widths.right, if (isTop(corner)) widths.top else widths.bottom }, zero2);
            if (@reduce(.Max, @abs(rest - inside)) > 1.0 / 64.0) return null;
        }
        return widths;
    }

    /// `Corners.plain` where the edges are those of the box `rect` with a
    /// border of `widths`, or null.
    pub fn plainOf(edge: *const Edge, rect: Rect, widths: geometry.Edges) ?geometry.Corners {
        if (edge.shaped) |shaped| if (!shaped.is_box) return null;
        const corners = &edge.outer.box.corners;
        if (!std.meta.eql(corners.rect, rect) or !std.meta.eql(edge.widths, widths)) return null;
        return corners.plain();
    }
};

/// A side of a box, numbered as `BorderColors.sides` has them.
pub const BoxSide = enum(u2) {
    top,
    right,
    bottom,
    left,

    /// The side of an element that says what the border of its border shape
    /// is like: the first with a style, of its block start, its inline
    /// start, its block end and its inline end (css-borders-4
    /// §border-shape-relevant-side).
    pub fn relevant(styles: style.BorderStyles, is_right_to_left: bool) BoxSide {
        const start: BoxSide, const end: BoxSide = if (is_right_to_left) .{ .right, .left } else .{ .left, .right };
        for ([_]BoxSide{ .top, start, .bottom, end }) |side| {
            if (side.styleIn(styles) != .none) return side;
        }
        return .top;
    }

    pub fn styleIn(side: BoxSide, styles: style.BorderStyles) style.BorderStyle {
        return switch (side) {
            .top => styles.top,
            .right => styles.right,
            .bottom => styles.bottom,
            .left => styles.left,
        };
    }

    pub fn of(side: BoxSide, edges: geometry.Edges) f32 {
        return switch (side) {
            .top => edges.top,
            .right => edges.right,
            .bottom => edges.bottom,
            .left => edges.left,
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
pub const max_points = max_steps + 3;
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

pub fn isLeft(corner: usize) bool {
    return corner == 0 or corner == 3;
}

pub fn isTop(corner: usize) bool {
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
    const wide: Corners = .init(.{ .w = 100, .h = 50 }, .{ .radii = @splat(.{ .radius = half }) }, .{});
    try testing.expectEqual(null, wide.plain());
    try testing.expectEqual(Vec2{ 50, 25 }, wide.radii[2]);
    const square: Corners = .init(.{ .w = 60, .h = 60 }, .{ .radii = @splat(.{ .radius = half }) }, .{});
    try testing.expectEqual(geometry.Corners.all(30), square.plain().?);
    // Radii larger than a side shrink together.
    const over: Corners = .init(.{ .w = 100, .h = 50 }, .{ .radii = @splat(.{ .radius = .{ .x = .pixels(100), .y = .pixels(20) } }) }, .{});
    try testing.expectEqual(Vec2{ 50, 10 }, over.radii[0]);
}

test "concave corners across from each other shrink until they do not meet (css-borders-4 §corner-shape-constrain-radii)" {
    const large: Contour.AnyRadius = .{ .radius = .{ .x = .share(0.8), .y = .share(0.8) } };
    const declared: Contour = .{ .radii = .{ large, .{ .radius = .{} }, large, .{ .radius = .{} } }, .shapes = @splat(Contour.notch) };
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
    const boxes: style.shape.Boxes = .{ .border = rect, .widths = .all(10), .insets = .all(10) };
    const circle: style.Shape = .{ .circle = .{ .radius = .{ .length = .pixels(20) } } };
    const alone: BorderShape = .{ .outer = .{ .shape = circle, .box = .half_border_box } };
    const stroked: Edge = .ofShape(&alone, boxes, .top);
    try testing.expectEqual(Rect{ .x = 25, .y = 5, .w = 50, .h = 50 }, stroked.outer.box.corners.rect);
    try testing.expectEqual(@as([4]Vec2, @splat(.{ 25, 25 })), stroked.outer.box.corners.radii);
    try testing.expectEqual(geometry.Edges.all(10), stroked.inner.box.insets);
    const small: style.Shape = .{ .circle = .{ .radius = .{ .length = .pixels(12) } } };
    const two: BorderShape = .{ .outer = .{ .shape = circle, .box = .border_box }, .inner = .{ .shape = small, .box = .padding_box } };
    const between: Edge = .ofShape(&two, boxes, .top);
    try testing.expectEqual(Rect{ .x = 30, .y = 10, .w = 40, .h = 40 }, between.outer.box.corners.rect);
    try testing.expectEqual(geometry.Edges.all(8), between.widths);
    // A shape with sharp corners keeps them under the stroke.
    const sharp: BorderShape = .{ .outer = .{ .shape = .{ .inset = .{} }, .box = .half_border_box } };
    const square: Edge = .ofShape(&sharp, boxes, .top);
    try testing.expectEqual(geometry.Corners{}, square.plainOf(rect, .all(10)).?);
    // So does a polygon that is the same box, and any other has no corners.
    const diamond = [_]style.paint.Position{ .{ .x = .share(0.5), .y = .{} }, .{ .x = .share(1), .y = .share(0.5) }, .{ .x = .share(0.5), .y = .share(1) }, .{ .x = .{}, .y = .share(0.5) } };
    const turned: BorderShape = .{ .outer = .{ .shape = .{ .polygon = .{ .points = &diamond } }, .box = .half_border_box } };
    const drawn: Edge = .ofShape(&turned, boxes, .left);
    try testing.expectEqual(null, drawn.plainOf(rect, .all(10)));
    try testing.expectEqual(5, drawn.outer.figure.form.edge);
    try testing.expectEqual(-5, drawn.inner.figure.form.edge);
    try testing.expect(drawn.outer.holds(.{ .x = 50, .y = 1 }) and !drawn.inner.holds(.{ .x = 50, .y = 9 }) and drawn.inner.holds(.{ .x = 50, .y = 12 }));
    // Two shapes that no box has the border of say no widths.
    const apart: BorderShape = .{ .outer = .{ .shape = circle, .box = .border_box }, .inner = .{ .shape = .{ .inset = .{} }, .box = .padding_box } };
    try testing.expect(!Edge.ofShape(&apart, boxes, .top).shaped.?.is_box);
}

test "the relevant side is the first with a style, by the way the element reads (css-borders-4 §border-shape-relevant-side)" {
    try testing.expectEqual(.top, BoxSide.relevant(.{}, false));
    try testing.expectEqual(.top, BoxSide.relevant(.all(.none), false));
    var styles: style.BorderStyles = .{ .top = .none };
    try testing.expectEqual(.left, BoxSide.relevant(styles, false));
    try testing.expectEqual(.right, BoxSide.relevant(styles, true));
    styles.left = .none;
    styles.right = .none;
    try testing.expectEqual(.bottom, BoxSide.relevant(styles, true));
    // A hidden side counts, and is none wide.
    try testing.expectEqual(.top, BoxSide.relevant(.{ .top = .hidden }, false));
}
