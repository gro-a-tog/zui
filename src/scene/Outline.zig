//! An edge that follows the lines of a figure: on them, beside them as the
//! edge of a stroke is, or the stroke itself, with or without dashes. The
//! lines are measured once, in lengths from the corner of a rectangle that
//! holds the edge, and `coverage` says how much of a pixel is inside, as
//! both renderers measure it. `holds` asks a figure without tracing it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const shape = @import("../style/shape.zig");
const space = @import("../space.zig");
const Figure = shape.Figure;
const FillRule = shape.FillRule;
const Rect = geometry.Rect;

const Outline = @This();

/// Two lengths, across and down.
pub const Vec2 = @Vector(2, f32);
const zero2: Vec2 = @splat(0);

/// Where its lines start among the points, two points to a line.
first: u32 = 0,
/// How many lines it has, and how many of those the figure draws. The rest
/// close a contour that the figure leaves open, as its fill does.
len: u32 = 0,
drawn: u32 = 0,
rule: FillRule = .nonzero,
form: Form = .{ .edge = 0 },
/// How long a miter is at most where two lines meet, as a multiple of the
/// stroke's width, and 0 where the joins are round.
miter: f32 = no_limit,
/// The left, the top, the right and the bottom of a rectangle that no line
/// comes near, and whether it is inside the edge. A pixel with its middle
/// there needs no measuring.
calm: [4]f32 = @splat(0),
is_calm_inside: bool = false,

pub const Form = union(enum) {
    /// How far outside the lines the edge is, below zero for inside them.
    edge: f32,
    stroke: Stroke,

    /// What the form is measured by at the scale `scale`.
    fn scaled(form: Form, scale: f32) Form {
        return switch (form) {
            .edge => |by| .{ .edge = by * scale },
            .stroke => |stroke| .{ .stroke = .{
                .half = stroke.half * scale,
                .out = stroke.out * scale,
                .dash = if (stroke.dash) |dash| .{ .on = dash.on * scale, .period = dash.period * scale, .is_dotted = dash.is_dotted } else null,
            } },
        };
    }

    /// How far outside its lines it goes at most, but for miters.
    fn outward(form: Form) f32 {
        return switch (form) {
            .edge => |by| @max(by, 0),
            .stroke => |stroke| stroke.half,
        };
    }

    /// Half the width of the stroke that ends at the edge.
    fn reach(form: Form) f32 {
        return switch (form) {
            .edge => |by| @abs(by),
            .stroke => |stroke| stroke.half,
        };
    }
};

pub const Stroke = struct {
    /// Half its width.
    half: f32,
    /// How far outside the figure the line that it runs along is.
    out: f32 = 0,
    dash: ?Dash = null,
};

/// Dashes along a stroke, the first with its middle where the stroke starts.
pub const Dash = struct {
    /// How long each is, or for dots how wide.
    on: f32,
    /// From the start of one to the start of the next. `trace` changes it to
    /// what goes a whole number of times into the longest contour.
    period: f32,
    is_dotted: bool = false,

    /// The dashes of a line of `width`, in Chrome's proportions, which
    /// `border-shape-outline-dashed` and `-dotted` of css-borders need.
    pub fn of(width: f32, is_dotted: bool) Dash {
        if (is_dotted) return .{ .on = width, .period = 2 * width, .is_dotted = width > 3 };
        return if (width >= 3) .{ .on = 2 * width, .period = 3 * width } else .{ .on = 3 * width, .period = 5 * width };
    }

    /// The dashes that a contour of `length` holds a whole number of, or
    /// null for one too short to have a gap.
    fn fitted(dash: Dash, length: f32) ?Dash {
        var fit = dash;
        const gap = dash.period - dash.on;
        if (length < 2 * dash.period) {
            if (!dash.is_dotted) {
                if (length <= 2 * dash.on) return null;
                fit.on *= length / (2 * dash.period);
                fit.period = length / 2;
            } else fit.period = length;
            return fit;
        }
        const fewer = @floor(length / dash.period);
        const wider = length / fewer - dash.on;
        const closer = length / (fewer + 1) - dash.on;
        fit.period = dash.on + if (closer <= 0 or @abs(wider - gap) < @abs(closer - gap)) wider else closer;
        return fit;
    }
};

/// The limit of the joins of a figure that has only lines. A miter much
/// longer than any window ends as one cut short does.
pub const no_limit: f32 = 4096;

/// The limit of the joins of a figure that has a curve, SVG's.
pub const curved_limit: f32 = 4;

/// How far the lines stray from a curve at most, in device pixels.
const tolerance = 0.05;

/// Two lines that are this near to equally far from a point are as near to
/// it, in device pixels.
const tie = 1.0 / 1024.0;

/// How far from its box, in lengths, the lines of a figure are its own. Past
/// it the steps of an `f32` are longer than `tolerance`.
const farthest = 1 << 20;

/// The longest miter of a stroke along `figure`.
pub fn miterOf(figure: *const Figure) f32 {
    switch (figure.*) {
        .box, .oval => return curved_limit,
        .polygon => |drawn| return if (drawn.shape.round.px == 0 and drawn.shape.round.percent == 0) no_limit else 0,
        .path => |drawn| {
            for (drawn.shape.commands) |command| switch (command) {
                .quad, .cubic, .arc => return curved_limit,
                .move, .line, .close => {},
            };
            return no_limit;
        },
    }
}

/// Appends the lines of `figure` to `points`, close enough to it for `scale`
/// device pixels to a length, and returns the edge that `form` says, a
/// rectangle that holds it with a pixel around, from whose corner the lines
/// are measured, and one that holds it with nothing around.
pub fn trace(figure: *const Figure, gpa: Allocator, points: *std.ArrayList([2]f32), form: Form, scale: f32) Allocator.Error!struct { Outline, Rect, Rect } {
    var outline: Outline = .{ .first = @intCast(points.items.len), .rule = figure.rule(), .form = form, .miter = miterOf(figure) };
    const shown: Shown = .of(figure, form.reach() * @max(outline.miter, 1));
    // The sides of `shown` that the last line lies past.
    var past: Shown.Sides = @splat(false);
    var lines = figure.lines(.as_drawn, tolerance / scale);
    while (lines.next()) |line| {
        if (std.meta.eql(line[0], line[1])) continue;
        const from, const to = .{ vec2(line[0]), vec2(line[1]) };
        const sides = shown.past(from) & shown.past(to);
        const shared = past & sides;
        // Lines past one side go around nothing that shows, and neither does
        // one line from the first to the last of them, unless it has no length.
        if (@reduce(.Or, shared)) {
            const last = points.items[points.items.len - 2 ..][0..2];
            if (@reduce(.And, @as(Vec2, last[1]) == from) and @reduce(.Or, @as(Vec2, last[0]) != to)) {
                last[1] = to;
                past = shared;
                continue;
            }
        }
        try points.appendSlice(gpa, &[2][2]f32{ from, to });
        past = sides;
    }
    if (form == .stroke and form.stroke.out != 0) try outline.moveOut(gpa, points, form.stroke.out);
    const rect, const bounds = try outline.finish(gpa, points, scale) orelse {
        const start: Rect = .{ .x = figure.start().x, .y = figure.start().y };
        return .{ outline, start, start };
    };
    return .{ outline, rect, bounds };
}

/// The sides of what a figure can show, and which of them a point is past.
const Shown = struct {
    /// The least of `inward` of a point that is past none.
    least: @Vector(4, f32),

    const Sides = @Vector(4, bool);

    /// Those of `figure`, whose edge reaches `around` from its lines.
    fn of(figure: *const Figure, around: f32) Shown {
        const on = switch (figure.*) {
            // Their corners have few lines, whatever their size.
            .box, .oval => return .{ .least = @splat(-std.math.inf(f32)) },
            inline .polygon, .path => |drawn| drawn.on,
        };
        const from = vec2(on.origin);
        const to = from + Vec2{ on.size.w, on.size.h } * splat(on.scale);
        return .{ .least = @min(inward(from), inward(to)) - @as(@Vector(4, f32), @splat(farthest + around)) };
    }

    /// What grows as `point` goes in from each side: left, top, right, bottom.
    fn inward(point: Vec2) @Vector(4, f32) {
        return .{ point[0], point[1], -point[0], -point[1] };
    }

    /// A number that is none is past every side.
    fn past(shown: Shown, point: Vec2) Sides {
        return (inward(point) >= shown.least) != @as(Sides, @splat(true));
    }
};

/// The edge that `outline`, whose lines in `points` are measured from
/// `corner`, makes on the screen, where `map` takes it. Appends its lines to
/// `into`, and returns the edge and the rectangle with a pixel around, as
/// `trace` does. A stroke is as wide at every place as the map makes it, `by`
/// times its width, in the middle.
pub fn through(outline: *const Outline, gpa: Allocator, points: []const [2]f32, corner: Vec2, into: *std.ArrayList([2]f32), map: space.Homography, by: f32, scale: f32) Allocator.Error!struct { Outline, Rect } {
    var mapped: Outline = .{ .first = @intCast(into.items.len), .rule = outline.rule, .form = outline.form.scaled(by), .miter = outline.miter };
    const drawn = points[outline.first..][0 .. 2 * @as(usize, outline.drawn)];
    try into.ensureUnusedCapacity(gpa, drawn.len);
    var at: usize = 0;
    while (at < drawn.len) : (at += 2) {
        const line: [2][2]f32 = .{ placed(map, corner + @as(Vec2, drawn[at])), placed(map, corner + @as(Vec2, drawn[at + 1])) };
        if (!std.meta.eql(line[0], line[1])) into.appendSliceAssumeCapacity(&line);
    }
    const start = placed(map, corner);
    const rect, _ = try mapped.finish(gpa, into, scale) orelse return .{ mapped, .{ .x = start[0], .y = start[1] } };
    return .{ mapped, rect };
}

/// Where `map` takes `point`. One behind the viewer goes far away.
fn placed(map: space.Homography, point: Vec2) Vec2 {
    const x, const y, const w = map.apply(point[0], point[1]);
    return Vec2{ x, y } / splat(@max(w, space.Bsp.near_w));
}

/// Fits the dashes of `outline`, whose drawn lines are the last of `points`,
/// closes its contours, and measures the lines from the corner of the first
/// of the rectangles that it returns, those of `trace`, or null where there
/// are none.
fn finish(outline: *Outline, gpa: Allocator, points: *std.ArrayList([2]f32), scale: f32) Allocator.Error!?struct { Rect, Rect } {
    if (outline.form == .stroke) {
        if (outline.form.stroke.dash) |dash| outline.form.stroke.dash = dash.fitted(longestOf(points.items[outline.first..]));
    }
    var extent: Extent = .{ .outward = outline.form.outward(), .miter = outline.miter };
    const drawn = points.items[outline.first..].len / 2;
    for (0..drawn) |i| {
        const line = points.items[outline.first..][2 * i ..][0..2];
        extent.add(line[0], line[1]);
    }
    try outline.close(gpa, points);
    outline.drawn = @intCast(drawn);
    outline.len = @intCast(points.items[outline.first..].len / 2);
    if (outline.len == 0) return null;
    const bounds = extent.rect(0);
    const rect = extent.rect(1 / scale);
    for (points.items[outline.first..]) |*point| point.* = @as(Vec2, point.*) - Vec2{ rect.x, rect.y };
    outline.calm = outline.calmOf(points.items[outline.first..], .{ rect.w, rect.h }, 1 / scale);
    const middle = Vec2{ outline.calm[0] + outline.calm[2], outline.calm[1] + outline.calm[3] } * splat(scale / 2);
    outline.is_calm_inside = outline.measured(points.items, middle, scale) > 0.5;
    return .{ rect, bounds };
}

/// What stays of the rectangle of `size` that holds `outline` once each of
/// its `lines` has cut off a side of it, with `around` between them. The long
/// lines cut first, since the side that they cut off holds many short ones.
fn calmOf(outline: *const Outline, lines: []const [2]f32, size: Vec2, around: f32) [4]f32 {
    var low = zero2;
    var high = size;
    const half = outline.form.reach();
    const long = @max(size[0], size[1]) / 4;
    for ([2]f32{ long * long, 0 }) |shortest| {
        var at: usize = 0;
        while (at < lines.len) : (at += 2) {
            const from: Vec2 = lines[at];
            const to: Vec2 = lines[at + 1];
            if (dot(to - from, to - from) >= shortest) cutOff(&low, &high, @min(from, to) - splat(half + around), @max(from, to) + splat(half + around));
        }
    }
    // The miters of a stroke reach past its lines.
    if (half != 0) {
        var walk: Walk = .{};
        var at: usize = 0;
        while (at < lines.len) : (at += 2) cutOffMiter(&low, &high, walk.add(lines[at], lines[at + 1], wayOf(lines[at..][0..2])), half, outline.miter, around);
        cutOffMiter(&low, &high, walk.finish(), half, outline.miter, around);
    }
    return .{ low[0], low[1], high[0], high[1] };
}

/// Cuts from the rectangle between `low` and `high` the side that holds what
/// of the box from `from` to `to` is in it, the one that leaves most.
fn cutOff(low: *Vec2, high: *Vec2, from: Vec2, to: Vec2) void {
    if (@reduce(.Or, from >= high.*) or @reduce(.Or, to <= low.*)) return;
    const size = high.* - low.*;
    const after = @max(high.* - to, zero2) / size;
    const before = @max(from - low.*, zero2) / size;
    const most = @max(@reduce(.Max, after), @reduce(.Max, before));
    inline for (0..2) |axis| {
        if (after[axis] == most) {
            low[axis] = @min(to[axis], high[axis]);
            return;
        }
        if (before[axis] == most) {
            high[axis] = @max(from[axis], low[axis]);
            return;
        }
    }
}

/// `cutOff` for the miter of `joint`.
fn cutOffMiter(low: *Vec2, high: *Vec2, joint: ?Joint, half: f32, limit: f32, around: f32) void {
    const tip = (joint orelse return).tipOf(half, limit) orelse return;
    const at = joint.?.bend.at;
    cutOff(low, high, @min(at, tip) - splat(half + around), @max(at, tip) + splat(half + around));
}

/// A rectangle that holds the edge that `form` says of `figure`.
pub fn boundsOf(figure: *const Figure, form: Form) Rect {
    var extent: Extent = .{ .outward = form.outward(), .miter = miterOf(figure) };
    var lines = figure.lines(.as_drawn, tolerance);
    while (lines.next()) |line| {
        if (!std.meta.eql(line[0], line[1])) extent.add(vec2(line[0]), vec2(line[1]));
    }
    return if (extent.walk.is_empty) .{ .x = figure.start().x, .y = figure.start().y } else extent.rect(0);
}

/// How far a stroke that reaches `outward` from lines goes.
const Extent = struct {
    outward: f32,
    miter: f32,
    low: Vec2 = @splat(std.math.inf(f32)),
    high: Vec2 = @splat(-std.math.inf(f32)),
    walk: Walk = .{},

    fn add(extent: *Extent, from: Vec2, to: Vec2) void {
        const around = splat(extent.outward);
        extent.hold(@min(from, to) - around);
        extent.hold(@max(from, to) + around);
        extent.join(extent.walk.add(from, to, normalized(to - from)));
    }

    fn hold(extent: *Extent, point: Vec2) void {
        extent.low = @min(extent.low, point);
        extent.high = @max(extent.high, point);
    }

    fn join(extent: *Extent, joint: ?Joint) void {
        if (extent.outward == 0) return;
        if ((joint orelse return).tipOf(extent.outward, extent.miter)) |tip| extent.hold(tip);
    }

    fn rect(extent: *Extent, around: f32) Rect {
        extent.join(extent.walk.finish());
        const low = extent.low - splat(around);
        const size = extent.high + splat(around) - low;
        return .{ .x = low[0], .y = low[1], .w = size[0], .h = size[1] };
    }
};

/// Where the contour that starts at `start` of `points` ends, two points to
/// a line.
fn endOf(points: []const [2]f32, start: usize) usize {
    var end = start + 2;
    while (end < points.len and std.meta.eql(points[end], points[end - 1])) end += 2;
    return end;
}

/// How long the longest contour of `points` is.
fn longestOf(points: []const [2]f32) f32 {
    var longest: f32 = 0;
    var start: usize = 0;
    while (start < points.len) {
        const end = endOf(points, start);
        var length: f32 = 0;
        var at = start;
        while (at < end) : (at += 2) length += lengthOf(@as(Vec2, points[at + 1]) - @as(Vec2, points[at]));
        longest = @max(longest, length);
        start = end;
    }
    return longest;
}

/// Moves the lines of `outline`, the last of `points`, `by` away from what
/// they enclose. Two that meet meet again where both have moved to, or have
/// a line between them where a miter would be too long.
fn moveOut(outline: *const Outline, gpa: Allocator, points: *std.ArrayList([2]f32), by: f32) Allocator.Error!void {
    const first = outline.first;
    const drawn = points.items.len;
    try outline.close(gpa, points);
    const closed = points.items.len;
    try points.ensureUnusedCapacity(gpa, 2 * (drawn - first));
    const enclosing: Scaled = .{ .points = points.items[first..closed], .scale = @splat(1) };
    var start: usize = first;
    while (start < drawn) {
        const contour = points.items[start..endOf(points.items[0..drawn], start)];
        start += contour.len;
        const out = splat(by * enclosing.wayOut(outline.rule, contour));
        const is_closed = std.meta.eql(contour[0], contour[contour.len - 1]);
        var before: ?Vec2 = if (is_closed) wayOf(contour[contour.len - 2 ..][0..2]) else null;
        var at: usize = 0;
        while (at < contour.len) : (at += 2) {
            const way = wayOf(contour[at..][0..2]);
            const after: ?Vec2 = if (at + 2 < contour.len) wayOf(contour[at + 2 ..][0..2]) else if (is_closed) wayOf(contour[0..2]) else null;
            _, const from = outline.movedJoint(contour[at], before orelse way, way, out);
            const to, const next = outline.movedJoint(contour[at + 1], way, after orelse way, out);
            if (!std.meta.eql(from, to)) points.appendSliceAssumeCapacity(&[2][2]f32{ from, to });
            if (!std.meta.eql(to, next)) points.appendSliceAssumeCapacity(&[2][2]f32{ to, next });
            before = way;
        }
    }
    const moved = points.items[closed..];
    @memmove(points.items[first..][0..moved.len], moved);
    points.shrinkRetainingCapacity(first + moved.len);
}

/// Where a line that goes the way `in` ends and one that goes the way `out`
/// starts, which met at `at`, once each has moved `by` to its left.
fn movedJoint(outline: *const Outline, at: Vec2, in: Vec2, out: Vec2, by: Vec2) [2][2]f32 {
    const from: Vec2 = .{ in[1], -in[0] };
    const to: Vec2 = .{ out[1], -out[0] };
    const cosine = dot(in, out);
    // Lines that follow a curve turn too little to need a line between them.
    if (!Joint.isMitered(cosine, @max(outline.miter, 1.01))) return .{ at + from * by, at + to * by };
    const met = at + (from + to) * by / splat(1 + cosine);
    return .{ met, met };
}

/// Adds to `hasher` what the points do not say of the edge.
pub fn hash(outline: *const Outline, hasher: *std.hash.Wyhash) void {
    const dash: ?Dash = if (outline.form == .stroke) outline.form.stroke.dash else null;
    const numbers = [_]f32{
        outline.miter,
        @floatFromInt(outline.drawn),
        @floatFromInt(@backingInt(outline.rule)),
        @floatFromInt(@backingInt(outline.form)),
        switch (outline.form) {
            .edge => |by| by,
            .stroke => |stroke| stroke.half,
        },
        if (dash) |given| given.on else 0,
        if (dash) |given| given.period else 0,
        if (dash) |given| @floatFromInt(@intFromBool(given.is_dotted)) else 0,
    };
    hasher.update(std.mem.asBytes(&numbers));
}

/// Appends a line from the end of each contour of the lines of `outline` that
/// ends away from its start back to it.
fn close(outline: *const Outline, gpa: Allocator, points: *std.ArrayList([2]f32)) Allocator.Error!void {
    const end = points.items.len;
    var start = outline.first;
    var at = outline.first;
    while (at < end) : (at += 2) {
        const to = points.items[at + 1];
        const is_last = at + 2 == end or !std.meta.eql(points.items[at + 2], to);
        if (!is_last) continue;
        const from = points.items[start];
        if (!std.meta.eql(from, to)) try points.appendSlice(gpa, &[2][2]f32{ to, from });
        start = at + 2;
    }
}

/// How much of the pixel centered on `point` is inside the edge, from the
/// points of `points`, with `scale` device pixels to a length. `point` is in
/// device pixels from the corner that the lines are measured from.
pub fn coverage(outline: Outline, points: []const [2]f32, point: Vec2, scale: f32) f32 {
    const calm = @as(@Vector(4, f32), outline.calm) * @as(@Vector(4, f32), @splat(scale));
    if (point[0] > calm[0] and point[1] > calm[1] and point[0] < calm[2] and point[1] < calm[3]) return @floatFromInt(@intFromBool(outline.is_calm_inside));
    return outline.measured(points, point, scale);
}

/// `coverage` by every line.
fn measured(outline: *const Outline, points: []const [2]f32, point: Vec2, scale: f32) f32 {
    const lines: Scaled = .{ .points = points[outline.first..][0 .. 2 * @as(usize, outline.len)], .scale = @splat(scale) };
    const form = outline.form.scaled(scale);
    const reach = form.reach();
    if (form == .edge and reach == 0) return lines.filled(outline.rule, point);
    var meter: Meter = .{ .point = point, .half = reach, .miter = outline.miter };
    for (0..outline.drawn) |i| meter.add(lines.at(i));
    meter.finish();
    const by = switch (form) {
        .stroke => |stroke| return strokeCoverage(stroke, meter),
        .edge => |by| by,
    };
    const is_inside = lines.isInside(outline.rule, point);
    const is_open = outline.drawn != outline.len;
    if (0.5 + reach - meter.nearest <= 0) return if (is_open) lines.filled(outline.rule, point) else @intFromBool(is_inside);
    const share = std.math.clamp(0.5 + by + (if (is_inside) meter.nearest else -meter.nearest), 0, 1);
    if (!is_open) return share;
    // The line that closes a contour is no part of the stroke, and the fill
    // ends on it.
    const fill = lines.filled(outline.rule, point);
    return if (by > 0) @max(share, fill) else @min(share, fill);
}

/// Whether `point` is inside the edge `by` outside the lines of `figure`.
pub fn holds(figure: *const Figure, by: f32, point: geometry.Point) bool {
    if (by == 0) return figure.contains(point);
    const at = vec2(point);
    var meter: Meter = .{ .point = at, .half = @abs(by), .miter = miterOf(figure) };
    var lines = figure.lines(.as_drawn, tolerance);
    while (lines.next()) |line| meter.add(.{ vec2(line[0]), vec2(line[1]) });
    meter.finish();
    const is_near = meter.nearest <= @abs(by);
    return if (by > 0) is_near or figure.contains(point) else !is_near and figure.contains(point);
}

/// Lines in device pixels.
const Scaled = struct {
    points: []const [2]f32,
    scale: Vec2,

    fn at(lines: Scaled, i: usize) [2]Vec2 {
        return .{ @as(Vec2, lines.points[2 * i]) * lines.scale, @as(Vec2, lines.points[(2 * i) + 1]) * lines.scale };
    }

    fn isInside(lines: Scaled, rule: FillRule, point: Vec2) bool {
        var winding: Figure.Winding = .{ .point = .{ .x = point[0], .y = point[1] } };
        for (0..lines.points.len / 2) |i| {
            const from, const to = lines.at(i);
            winding.add(.{ .{ .x = from[0], .y = from[1] }, .{ .x = to[0], .y = to[1] } });
        }
        return winding.isInside(rule);
    }

    /// Which side of `contour`, one of theirs, is away from what they
    /// enclose: 1 for the left of the way it goes, and -1 for the right.
    fn wayOut(lines: Scaled, rule: FillRule, contour: []const [2]f32) f32 {
        var longest: f32 = 0;
        var middle: Vec2 = zero2;
        var left: Vec2 = zero2;
        var turns: f32 = 0;
        var start: usize = 0;
        while (start < contour.len) : (start += 2) {
            const from: Vec2 = contour[start];
            const to: Vec2 = contour[start + 1];
            turns += cross(from - @as(Vec2, contour[0]), to - from);
            const length = lengthOf(to - from);
            if (length <= longest) continue;
            longest = length;
            middle = (from + to) * splat(0.5);
            left = Vec2{ to[1] - from[1], from[0] - to[0] } / splat(length);
        }
        const step = left * splat(@min(longest, 1) / 16);
        const is_left_inside = lines.isInside(rule, middle + step);
        if (is_left_inside != lines.isInside(rule, middle - step)) return if (is_left_inside) -1 else 1;
        return if (turns < 0) -1 else 1;
    }

    /// How much of the pixel centered on `point` they cover, as
    /// `linesCoverage` of `shaders/curves.glsl` measures it.
    fn filled(lines: Scaled, rule: FillRule, point: Vec2) f32 {
        var nearest = std.math.inf(f32);
        var on_line = point;
        var way: Vec2 = .{ 1, 0 };
        var last: ?[2]Vec2 = null;
        var passing: usize = 0;
        var is_joined = true;
        for (0..lines.points.len / 2) |i| {
            const line = lines.at(i);
            const edge = line[1] - line[0];
            const along = std.math.clamp(dot(point - line[0], edge) / @max(dot(edge, edge), 1e-12), 0, 1);
            const to = line[0] + edge * splat(along) - point;
            const distance = lengthOf(to);
            if (distance < nearest) {
                nearest = distance;
                on_line = point + to;
                // A line through the middle has no way to it but its normal.
                way = if (distance > 1e-3) to / splat(distance) else Vec2{ -edge[1], edge[0] } / splat(@max(lengthOf(edge), 1e-6));
            }
            if (distance >= 0.75) continue;
            passing += 1;
            if (last) |before| {
                if (!@reduce(.And, line[0] == before[1]) and !@reduce(.And, line[1] == before[0])) is_joined = false;
            }
            last = line;
        }
        if (passing == 0) return @intFromBool(lines.isInside(rule, point));
        if (passing <= 2 and is_joined) {
            const is_inside = lines.isInside(rule, on_line - way * splat(0.01));
            if (passing == 1 and is_inside == lines.isInside(rule, on_line + way * splat(0.01))) return @intFromBool(is_inside);
            return std.math.clamp(0.5 + (if (is_inside) nearest else -nearest), 0, 1);
        }
        var inside: f32 = 0;
        for (0..16) |i| {
            const at_sixteenth: Vec2 = .{ @floatFromInt(i & 3), @floatFromInt(i >> 2) };
            if (lines.isInside(rule, point + (at_sixteenth - splat(1.5)) * splat(0.25))) inside += 1.0 / 16.0;
        }
        return inside;
    }
};

/// Where two lines of an outline meet, or where a contour of it ends.
const Joint = union(enum) {
    /// The place, and the ways of the line that ends there and of the one
    /// that starts.
    bend: struct { at: Vec2, in: Vec2, out: Vec2 },
    /// The two ends of a contour that is open, and the ways out of it there.
    ends: [2]struct { at: Vec2, way: Vec2 },

    /// The tip of the miter of a stroke that reaches `half` from its lines,
    /// or null where the join has none.
    fn tipOf(joint: Joint, half: f32, limit: f32) ?Vec2 {
        const bend = switch (joint) {
            .bend => |bend| bend,
            .ends => return null,
        };
        const cosine = dot(bend.in, bend.out);
        if (!isMitered(cosine, limit)) return null;
        return bend.at + normalized(bend.in - bend.out) * splat(half * @sqrt(2 / (1 + cosine)));
    }

    /// Whether a join has a miter where the ways of its lines are apart by
    /// an angle of `cosine`. A miter is one over the cosine of half of it as
    /// long as the stroke is wide.
    fn isMitered(cosine: f32, limit: f32) bool {
        return limit * limit * (1 + cosine) >= 2;
    }
};

/// Tells where lines meet that come one after another.
const Walk = struct {
    start: Vec2 = zero2,
    start_way: Vec2 = zero2,
    end: Vec2 = zero2,
    way: Vec2 = zero2,
    is_empty: bool = true,

    /// The joint before the line from `from` to `to`: where it goes on from
    /// the last, or the end of the contour that the last was of.
    fn add(walk: *Walk, from: Vec2, to: Vec2, way: Vec2) ?Joint {
        defer {
            walk.end = to;
            walk.way = way;
            walk.is_empty = false;
        }
        if (!walk.is_empty and @reduce(.And, from == walk.end)) return .{ .bend = .{ .at = from, .in = walk.way, .out = way } };
        defer {
            walk.start = from;
            walk.start_way = way;
        }
        return walk.finish();
    }

    /// The end of the last contour.
    fn finish(walk: *const Walk) ?Joint {
        if (walk.is_empty) return null;
        if (@reduce(.And, walk.end == walk.start)) return .{ .bend = .{ .at = walk.end, .in = walk.way, .out = walk.start_way } };
        return .{ .ends = .{ .{ .at = walk.start, .way = -walk.start_way }, .{ .at = walk.end, .way = walk.way } } };
    }
};

/// Measures how far a point is from lines, as a stroke along them reaches
/// it: beside a line by the way to it, and past the end of one by the join
/// there. The point is in a stroke that reaches at least that far.
const Meter = struct {
    point: Vec2,
    /// How far the stroke reaches, where a join is cut short by it.
    half: f32,
    miter: f32,
    nearest: f32 = std.math.inf(f32),
    /// How far along its contour the nearest place is, and how far the last
    /// line ended.
    along: f32 = 0,
    walked: f32 = 0,
    walk: Walk = .{},

    fn add(meter: *Meter, line: [2]Vec2) void {
        const from, const to = line;
        const edge = to - from;
        const length = lengthOf(edge);
        if (!(length > 0)) return;
        const way = edge / splat(length);
        if (meter.walk.add(from, to, way)) |joint| meter.join(joint);
        const off = meter.point - from;
        const t = dot(off, way);
        if (t >= 0 and t <= length) meter.take(@abs(cross(way, off)), meter.walked + t);
        meter.walked += length;
    }

    fn finish(meter: *Meter) void {
        if (meter.walk.finish()) |joint| meter.join(joint);
    }

    /// The line before keeps a point that is as near to both, so that no
    /// rounding decides which it is.
    fn take(meter: *Meter, distance: f32, along: f32) void {
        if (distance + tie >= meter.nearest) return;
        meter.nearest = distance;
        meter.along = along;
    }

    fn join(meter: *Meter, joint: Joint) void {
        const bend = switch (joint) {
            .ends => |ends| {
                // The stroke ends square there, smoothed over a pixel.
                for (ends, [2]f32{ 0, meter.walked }) |end, along| {
                    const off = meter.point - end.at;
                    const past = dot(off, end.way);
                    if (past > 0 and past < 1) meter.take(@max(@abs(cross(end.way, off)), meter.half + past), along);
                }
                return;
            },
            .bend => |bend| bend,
        };
        const off = meter.point - bend.at;
        // Between the ends of the two lines, on the outer side of the bend.
        if (!(dot(off, bend.in) > 0 and dot(off, bend.out) < 0)) return;
        if (meter.miter == 0) return meter.take(lengthOf(off), meter.walked);
        const outward: f32 = if (cross(bend.in, bend.out) > 0) -1 else 1;
        var distance = @max(outward * cross(bend.in, off), outward * cross(bend.out, off));
        const cosine = dot(bend.in, bend.out);
        if (!Joint.isMitered(cosine, meter.miter)) {
            const short = meter.half * (1 - @sqrt(@max((1 + cosine) / 2, 0)));
            distance = @max(distance, dot(normalized(bend.in - bend.out), off) + short);
        }
        meter.take(distance, meter.walked);
    }
};

fn strokeCoverage(stroke: Stroke, meter: Meter) f32 {
    const share = std.math.clamp(0.5 + stroke.half - meter.nearest, 0, 1);
    const dash = stroke.dash orelse return share;
    // How far along it is from the middle of the nearest dash.
    const from = @abs(meter.along - dash.period * @round(meter.along / dash.period));
    if (dash.is_dotted) return std.math.clamp(0.5 + dash.on / 2 - lengthOf(.{ from, meter.nearest }), 0, 1);
    return share * std.math.clamp(0.5 + dash.on / 2 - from, 0, 1);
}

fn vec2(point: geometry.Point) Vec2 {
    return .{ point.x, point.y };
}

fn splat(length: f32) Vec2 {
    return @splat(length);
}

fn dot(a: Vec2, b: Vec2) f32 {
    return @reduce(.Add, a * b);
}

fn cross(a: Vec2, b: Vec2) f32 {
    return a[0] * b[1] - a[1] * b[0];
}

fn lengthOf(v: Vec2) f32 {
    return @sqrt(dot(v, v));
}

fn wayOf(line: *const [2][2]f32) Vec2 {
    return normalized(@as(Vec2, line[1]) - @as(Vec2, line[0]));
}

fn normalized(v: Vec2) Vec2 {
    const length = lengthOf(v);
    return if (length > 0) v / splat(length) else v;
}

const testing = std.testing;
const Position = @import("../style/paint.zig").Position;

fn place(x: f32, y: f32) Position {
    return .{ .x = .pixels(x), .y = .pixels(y) };
}

/// The share of the pixel at `x` and `y` inside the edge that `form` says of
/// `drawn` in a box 100 square.
fn shareAt(drawn: shape.Shape, form: Form, x: f32, y: f32) !f32 {
    const figure: Figure = .of(drawn, .{ .w = 100, .h = 100 });
    var points: std.ArrayList([2]f32) = .empty;
    defer points.deinit(testing.allocator);
    const outline, const rect, _ = try trace(&figure, testing.allocator, &points, form, 1);
    return outline.coverage(points.items, .{ x - rect.x, y - rect.y }, 1);
}

const square = [_]Position{ place(20, 20), place(80, 20), place(80, 80), place(20, 80) };

test "an edge beside a polygon keeps its corners sharp, and the same distance from each side" {
    const drawn: shape.Shape = .{ .polygon = .{ .points = &square } };
    for ([_]struct { f32, f32, f32, f32 }{
        // On the lines, outside them and inside them, by a side and by a corner.
        .{ 0, 50, 20.5, 1 },     .{ 0, 50, 20, 0.5 },      .{ 0, 50, 19.5, 0 },
        .{ 10, 50, 10.5, 1 },    .{ 10, 50, 10.25, 0.75 }, .{ 10, 50, 9.5, 0 },
        .{ 10, 10.5, 10.5, 1 },  .{ 10, 9.5, 9.5, 0 },     .{ 10, 50, 50, 1 },
        .{ -10, 50, 30.5, 1 },   .{ -10, 50, 29.5, 0 },    .{ -10, 30.5, 30.5, 1 },
        .{ -10, 29.5, 29.5, 0 }, .{ -10, 5, 5, 0 },
    }) |case| {
        const by, const x, const y, const expected = case;
        try testing.expectApproxEqAbs(expected, try shareAt(drawn, .{ .edge = by }, x, y), 0.001);
    }
}

test "a stroke is as heavy along a slope as along a side" {
    const slope: shape.Shape = .{ .polygon = .{ .points = &.{ place(10, 10), place(90, 50), place(10, 90) } } };
    const side: shape.Shape = .{ .polygon = .{ .points = &square } };
    const line: Form = .{ .stroke = .{ .half = 0.5 } };
    // What a column of pixels across the line holds of it, on average over
    // where in a pixel the line lies.
    var by_side: f32 = 0;
    var by_slope: f32 = 0;
    for (0..12 * 8) |i| {
        const y = 14 + @as(f32, @floatFromInt(i)) / 8;
        by_side += try shareAt(side, line, 50.5, y) / 8;
        by_slope += try shareAt(slope, line, 28.5, y) / 8;
    }
    try testing.expectApproxEqAbs(1, by_side, 0.001);
    try testing.expectApproxEqAbs(1, by_slope * @cos(std.math.atan(@as(f32, 0.5))), 0.01);
}

test "a miter is as long as its corner asks, a curve's ends at SVG's limit, and round corners join round" {
    const sharp = [_]Position{ place(20, 40), place(80, 50), place(20, 60) };
    const line: Form = .{ .stroke = .{ .half = 5 } };
    // The tip is over six times as far out as the stroke is thick there.
    try testing.expectEqual(1, try shareAt(.{ .polygon = .{ .points = &sharp } }, line, 105, 50));
    try testing.expectEqual(0, try shareAt(.{ .polygon = .{ .points = &sharp, .round = .pixels(1) } }, line, 90, 50));
    const curved = [_]shape.Shape.Command{ .{ .move = place(20, 40) }, .{ .line = place(80, 50) }, .{ .line = place(20, 60) }, .{ .quad = .{ place(18, 50), place(20, 40) } }, .close };
    try testing.expectEqual(0, try shareAt(.{ .path = .{ .commands = &curved } }, line, 84, 50));
    try testing.expectEqual(1, try shareAt(.{ .path = .{ .commands = &curved } }, line, 80, 50));
}

test "the line that closes an open path is filled to and not stroked" {
    const open = [_]shape.Shape.Command{ .{ .move = place(20, 20) }, .{ .line = place(80, 20) }, .{ .line = place(80, 80) } };
    const drawn: shape.Shape = .{ .path = .{ .commands = &open } };
    // The outer edge is out by the stroke at the top, and on the slope.
    try testing.expectEqual(1, try shareAt(drawn, .{ .edge = 4 }, 50, 17));
    try testing.expectApproxEqAbs(0.5, try shareAt(drawn, .{ .edge = 4 }, 50, 50), 0.01);
    try testing.expectEqual(0, try shareAt(drawn, .{ .edge = 4 }, 48, 52));
    try testing.expectEqual(0, try shareAt(drawn, .{ .edge = -4 }, 50, 23));
    try testing.expectEqual(1, try shareAt(drawn, .{ .edge = -4 }, 52, 48));
    try testing.expectEqual(0, try shareAt(drawn, .{ .stroke = .{ .half = 4 } }, 50, 50));
    try testing.expectEqual(1, try shareAt(drawn, .{ .stroke = .{ .half = 4 } }, 50, 22));
}

test "a tab takes eight lines for each of its round corners, and eleven or twelve at twice the scale" {
    const Arc = shape.Shape.Command.Arc;
    const round: @FieldType(Arc, "radii") = .{ .x = .pixels(10), .y = .pixels(10) };
    const tab = [_]shape.Shape.Command{
        .{ .move = place(0, 100) }, .{ .arc = .{ .to = place(10, 90), .radii = round } },
        .{ .line = place(10, 10) }, .{ .arc = .{ .to = place(20, 0), .radii = round, .is_clockwise = true } },
        .{ .line = place(80, 0) },  .{ .arc = .{ .to = place(90, 10), .radii = round, .is_clockwise = true } },
        .{ .line = place(90, 90) }, .{ .arc = .{ .to = place(100, 100), .radii = round } },
    };
    const drawn: shape.Shape = .{ .path = .{ .commands = &tab } };
    const figure: Figure = .of(drawn, .{ .w = 100, .h = 100 });
    // Three sides that it draws, and one that closes it.
    for ([_]f32{ 1, 2 }, [_]u32{ 4 * 8 + 4, 4 * 12 + 4 }) |scale, count| {
        var points: std.ArrayList([2]f32) = .empty;
        defer points.deinit(testing.allocator);
        const outline, _, _ = try trace(&figure, testing.allocator, &points, .{ .edge = 0 }, scale);
        try testing.expectEqual(count, outline.len);
        try testing.expectEqual(count - 1, outline.drawn);
    }
}

test "a figure far wider than its box takes few lines out there, and fills the box as before" {
    // Squares of longer lines than the last overflow.
    for ([_]f32{ 3e4, 1e6, 1e12, 1e18 }) |far| {
        const lobe = [_]shape.Shape.Command{ .{ .move = place(20, 0) }, .{ .cubic = .{ place(far, 0), place(far, far), place(20, far) } }, .close, .{ .move = place(far, far) }, .{ .cubic = .{ place(2 * far, far), place(far, 2 * far), place(far, far) } } };
        const drawn: shape.Shape = .{ .path = .{ .commands = &lobe } };
        const figure: Figure = .of(drawn, .{ .w = 100, .h = 100 });
        var points: std.ArrayList([2]f32) = .empty;
        defer points.deinit(testing.allocator);
        const outline, _, _ = try trace(&figure, testing.allocator, &points, .{ .edge = 0 }, 1);
        if (far > farthest) try testing.expect(outline.len < 8);
        // The second contour comes back to where it starts.
        for (0..outline.len) |i| try testing.expect(!std.meta.eql(points.items[2 * i], points.items[2 * i + 1]));
        for ([_]Form{ .{ .edge = 0 }, .{ .edge = 6 }, .{ .stroke = .{ .half = 4 } } }) |form| {
            const is_filled = form == .edge;
            const out = if (is_filled) form.edge else 4;
            try testing.expectEqual(0, try shareAt(drawn, form, 20 - out - 2, 50));
            try testing.expectEqual(1, try shareAt(drawn, form, 20 - out + 2, 50));
            try testing.expectEqual(@as(f32, if (is_filled) 1 else 0), try shareAt(drawn, form, 60, 50));
            try testing.expectEqual(0, try shareAt(drawn, form, 60, -out - 2));
        }
    }
}

test "a figure holds what its traced edge covers" {
    const curved = [_]shape.Shape.Command{ .{ .move = place(10, 90) }, .{ .cubic = .{ place(40, 90), place(20, 10), place(50, 10) } }, .{ .line = place(90, 90) }, .close };
    for ([_]shape.Shape{ .{ .polygon = .{ .points = &square } }, .{ .path = .{ .commands = &curved } } }) |drawn| {
        const figure: Figure = .of(drawn, .{ .w = 100, .h = 100 });
        for ([_]f32{ -6, 0, 6 }) |by| for (0..11) |row| for (0..11) |column| {
            const x = @as(f32, @floatFromInt(column)) * 10 + 0.3;
            const y = @as(f32, @floatFromInt(row)) * 10 + 0.7;
            const share = try shareAt(drawn, .{ .edge = by }, x, y);
            if (share > 0.1 and share < 0.9) continue;
            try testing.expectEqual(share > 0.5, holds(&figure, by, .{ .x = x, .y = y }));
        };
    }
}

test "the calm rectangle of an edge holds most of a tab, and only pixels that no line comes near" {
    const tab = [_]shape.Shape.Command{
        .{ .move = place(0, 100) },                   .{ .quad = .{ place(10, 100), place(10, 90) } },   .{ .line = place(10, 10) },
        .{ .quad = .{ place(10, 0), place(20, 0) } }, .{ .line = place(35, 0) },                         .{ .line = place(40, 6) },
        .{ .line = place(45, 0) },                    .{ .line = place(80, 0) },                         .{ .quad = .{ place(90, 0), place(90, 10) } },
        .{ .line = place(90, 90) },                   .{ .quad = .{ place(90, 100), place(100, 100) } },
    };
    const ring = [_]shape.Shape.Command{
        .{ .move = place(0, 0) },   .{ .line = place(100, 0) }, .{ .line = place(100, 100) }, .{ .line = place(0, 100) }, .close,
        .{ .move = place(20, 20) }, .{ .line = place(80, 20) }, .{ .line = place(80, 80) },   .{ .line = place(20, 80) }, .close,
    };
    const notched = [_]Position{ place(0, 0), place(50, 60), place(100, 0), place(100, 100), place(0, 100) };
    const Case = struct { shape.Shape, f32, bool };
    for ([_]Case{
        .{ .{ .path = .{ .commands = &tab } }, 0.3, true },
        .{ .{ .path = .{ .commands = &ring, .rule = .even_odd } }, 0.2, false },
        .{ .{ .polygon = .{ .points = &notched } }, 0.08, true },
    }) |case| {
        const drawn, const least, const is_inside = case;
        const figure: Figure = .of(drawn, .{ .w = 100, .h = 100 });
        for ([_]Form{ .{ .edge = 0 }, .{ .edge = 6 }, .{ .edge = -6 }, .{ .stroke = .{ .half = 0.5 } }, .{ .stroke = .{ .half = 3, .out = 2, .dash = .of(6, false) } } }) |form| {
            for ([_]f32{ 1, 1.5 }) |scale| {
                var points: std.ArrayList([2]f32) = .empty;
                defer points.deinit(testing.allocator);
                const outline, const rect, _ = try trace(&figure, testing.allocator, &points, form, scale);
                const left, const top, const right, const bottom = outline.calm;
                try testing.expect((right - left) * (bottom - top) > least * 100 * 100);
                try testing.expectEqual(is_inside and form == .edge, outline.is_calm_inside);
                for (0..@trunc(rect.h * scale)) |row| for (0..@trunc(rect.w * scale)) |column| {
                    const at: Vec2 = .{ @as(f32, @floatFromInt(column)) + 0.3, @as(f32, @floatFromInt(row)) + 0.7 };
                    try testing.expectEqual(outline.measured(points.items, at, scale), outline.coverage(points.items, at, scale));
                };
            }
        }
    }
}

test "dashes run along a stroke, square or round" {
    const drawn: shape.Shape = .{ .polygon = .{ .points = &square } };
    const dashed: Form = .{ .stroke = .{ .half = 5, .dash = .{ .on = 10, .period = 20 } } };
    // The first dash has its middle at the first corner, and the third side
    // starts in the middle of a dash too.
    try testing.expectEqual(1, try shareAt(drawn, dashed, 24, 16));
    try testing.expectEqual(0, try shareAt(drawn, dashed, 30, 20));
    try testing.expectEqual(1, try shareAt(drawn, dashed, 40, 20));
    try testing.expectEqual(1, try shareAt(drawn, dashed, 83, 82));
    const dotted: Form = .{ .stroke = .{ .half = 5, .dash = .{ .on = 10, .period = 20, .is_dotted = true } } };
    try testing.expectEqual(1, try shareAt(drawn, dotted, 40, 16));
    try testing.expectEqual(0, try shareAt(drawn, dotted, 44, 16));
}

test "dashes go a whole number of times around, and leave none where they do not fit" {
    const ten: Dash = .of(10, false);
    try testing.expectEqual(Dash{ .on = 20, .period = 30 }, ten);
    // 11 and 12 periods fit about as well, and 12 leaves the gap closer to 10.
    try testing.expectApproxEqAbs(345.6 / 12.0, ten.fitted(345.6).?.period, 0.001);
    try testing.expectApproxEqAbs(20, ten.fitted(345.6).?.on, 0.001);
    try testing.expectEqual(Dash{ .on = 15, .period = 22.5 }, ten.fitted(45).?);
    try testing.expectEqual(null, ten.fitted(39));
    try testing.expectApproxEqAbs(345.6 / 17.0, Dash.of(10, true).fitted(345.6).?.period, 0.001);
    // A dot on a line that has room for one.
    try testing.expectEqual(15, Dash.of(10, true).fitted(15).?.period);
}

test "a stroke outside a figure moves its corners out, and that of a hole into the hole" {
    const drawn: shape.Shape = .{ .polygon = .{ .points = &square } };
    const beside: Form = .{ .stroke = .{ .half = 2, .out = 10 } };
    try testing.expectEqual(1, try shareAt(drawn, beside, 50, 10));
    try testing.expectEqual(1, try shareAt(drawn, beside, 10, 10));
    try testing.expectEqual(1, try shareAt(drawn, beside, 8.5, 8.5));
    try testing.expectEqual(0, try shareAt(drawn, beside, 50, 20));
    const hole = [_]shape.Shape.Command{
        .{ .move = place(10, 10) }, .{ .line = place(90, 10) }, .{ .line = place(90, 90) }, .{ .line = place(10, 90) }, .close,
        .{ .move = place(30, 30) }, .{ .line = place(70, 30) }, .{ .line = place(70, 70) }, .{ .line = place(30, 70) }, .close,
    };
    const ring: shape.Shape = .{ .path = .{ .commands = &hole, .rule = .even_odd } };
    const close_by: Form = .{ .stroke = .{ .half = 1, .out = 5 } };
    try testing.expectEqual(1, try shareAt(ring, close_by, 50, 5));
    try testing.expectEqual(1, try shareAt(ring, close_by, 50, 35));
    try testing.expectEqual(0, try shareAt(ring, close_by, 50, 25));
    // A line lies where a miter ends too far out.
    const sharp = [_]Position{ place(20, 40), place(80, 50), place(20, 60) };
    try testing.expectEqual(0, try shareAt(.{ .polygon = .{ .points = &sharp, .round = .pixels(1) } }, beside, 120, 50));
}
