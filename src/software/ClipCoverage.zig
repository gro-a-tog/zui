//! How much of each pixel of the window a clip path covers. Ask along a row
//! at a time, since the coverage of a row of a polygon or a path is found at
//! once and kept until another is asked for.

const std = @import("std");
const Allocator = std.mem.Allocator;
const effects = @import("effects.zig");
const style = @import("../style.zig");
const Figure = style.shape.Figure;
const FillRule = style.shape.FillRule;
const Vec2 = @Vector(2, f32);

const ClipCoverage = @This();

/// Aligned as a pointer, and not as its vectors, so that the app's window,
/// which holds the renderer, keeps the alignment of its wake.
form: Form align(@alignOf(usize)) = .{ .lines = .nonzero },
/// The outline of `form.lines`, in device pixels.
lines: std.ArrayList([2]Vec2) = .empty,
crossings: std.ArrayList(Crossing) = .empty,
/// The coverage of the pixels of row `at` from column `left` on, by strips.
row: std.ArrayList(f32) = .empty,
/// The lines that may pass through a pixel of row `at`, or cross a row of
/// points that its coverage asks for.
near: std.ArrayList([2]Vec2) = .empty,
left: i32 = 0,
at: ?i32 = null,

const Form = union(enum) {
    rounded: struct { box: effects.Box, radii: [4]f32 },
    oval: struct { center: Vec2, radii: Vec2 },
    lines: FillRule,
};

/// Where a line meets the middle of a strip of a row, and which way it goes.
const Crossing = struct {
    x: f32,
    turn: i32,

    fn isBefore(_: void, a: Crossing, b: Crossing) bool {
        return a.x < b.x;
    }
};

/// The strips that a row is cut into. A strip is covered as its middle is.
const strips = 16;
/// How far the lines stray from a curve at most, in device pixels.
const tolerance = 0.025;
/// How near a line comes to the middle of a pixel that it passes through.
const reach = 0.75;
/// How far past a line `ofLines` looks for what is on either side of it.
const beside = 0.01;

pub fn deinit(cut: *ClipCoverage, gpa: Allocator) void {
    cut.lines.deinit(gpa);
    cut.crossings.deinit(gpa);
    cut.row.deinit(gpa);
    cut.near.deinit(gpa);
    cut.* = undefined;
}

/// How many bytes its lists hold.
pub fn capacityBytes(cut: *const ClipCoverage) usize {
    return ((cut.lines.capacity + cut.near.capacity) * @sizeOf([2]Vec2)) + (cut.crossings.capacity * @sizeOf(Crossing)) + (cut.row.capacity * @sizeOf(f32));
}

/// Makes `cut` the coverage of `figure`, in device pixels, over the `width`
/// columns from `left` on.
pub fn set(cut: *ClipCoverage, gpa: Allocator, figure: Figure, left: i32, width: usize) Allocator.Error!void {
    cut.at = null;
    if (figure.plain()) |plain| {
        const rect, const r = plain;
        cut.form = .{ .rounded = .{
            .box = .{ .min = .{ rect.x, rect.y }, .max = .{ rect.x + rect.w, rect.y + rect.h } },
            .radii = .{ r.top_left, r.top_right, r.bottom_right, r.bottom_left },
        } };
        return;
    }
    if (figure == .oval) {
        const oval = figure.oval;
        cut.form = .{ .oval = .{ .center = .{ oval.center.x, oval.center.y }, .radii = .{ oval.radii.w, oval.radii.h } } };
        return;
    }
    cut.form = .{ .lines = figure.rule() };
    cut.lines.clearRetainingCapacity();
    var walk = figure.lines(.closed, tolerance);
    while (walk.next()) |line| try cut.lines.append(gpa, .{ .{ line[0].x, line[0].y }, .{ line[1].x, line[1].y } });
    try cut.crossings.ensureTotalCapacity(gpa, cut.lines.items.len);
    try cut.near.ensureTotalCapacity(gpa, cut.lines.items.len);
    try cut.row.resize(gpa, width);
    cut.left = left;
}

/// How much of the pixel whose middle is `center` it covers, from 0 to 1.
pub fn coverage(cut: *ClipCoverage, center: Vec2) f32 {
    switch (cut.form) {
        .rounded => |rounded| return effects.roundedCoverage(rounded.box, rounded.radii, center),
        .oval => |oval| {
            if (!(oval.radii[0] > 0 and oval.radii[1] > 0)) return 0;
            const from = center - oval.center;
            const distance = if (oval.radii[0] == oval.radii[1]) effects.length(from) - oval.radii[0] else effects.ellipseDistance(from, oval.radii);
            return std.math.clamp(0.5 - distance, 0, 1);
        },
        .lines => |rule| {
            const row: i32 = @floor(center[1]);
            const column = @as(i32, @floor(center[0])) - cut.left;
            if (column < 0 or column >= cut.row.items.len) return 0;
            if (cut.at != row) cut.fill(row, rule);
            return cut.ofLines(center, rule) orelse cut.row.items[@intCast(column)];
        },
    }
}

/// The coverage of a pixel that one line passes through, or two that meet,
/// by the distance to the nearest, as a rounded corner is measured, or null.
fn ofLines(cut: *const ClipCoverage, center: Vec2, rule: FillRule) ?f32 {
    var nearest: f32 = reach;
    var on_line = center;
    var way: Vec2 = .{ 1, 0 };
    var passing: ?[2]Vec2 = null;
    var count: usize = 0;
    for (cut.near.items) |line| {
        const a, const b = line;
        if (@min(a[0], b[0]) - reach > center[0] or @max(a[0], b[0]) + reach < center[0]) continue;
        const edge = b - a;
        const along = std.math.clamp(@reduce(.Add, (center - a) * edge) / @max(@reduce(.Add, edge * edge), 1e-12), 0, 1);
        const to = a + edge * splat(along) - center;
        const distance = effects.length(to);
        if (distance >= reach) continue;
        if (distance < nearest) {
            nearest = distance;
            on_line = center + to;
            // A line through the middle has no way to it but its normal.
            way = if (distance > 1e-3) to / splat(distance) else Vec2{ -edge[1], edge[0] } / splat(@max(effects.length(edge), 1e-6));
        }
        count += 1;
        if (passing) |last| if (count > 2 or !(@reduce(.And, a == last[1]) or @reduce(.And, b == last[0]))) return null;
        passing = line;
    }
    if (count == 0) return null;
    const is_inside = cut.contains(on_line - way * splat(beside), rule);
    if (count == 1 and is_inside == cut.contains(on_line + way * splat(beside), rule)) return if (is_inside) 1 else 0;
    return std.math.clamp(if (is_inside) 0.5 + nearest else 0.5 - nearest, 0, 1);
}

fn splat(length: f32) Vec2 {
    return @splat(length);
}

/// Whether `point`, which is at most `reach` and `beside` from the middle of
/// row `at`, is inside the outline.
fn contains(cut: *const ClipCoverage, point: Vec2, rule: FillRule) bool {
    var winding: Figure.Winding = .{ .point = .{ .x = point[0], .y = point[1] } };
    for (cut.near.items) |line| winding.add(.{ .{ .x = line[0][0], .y = line[0][1] }, .{ .x = line[1][0], .y = line[1][1] } });
    return winding.isInside(rule);
}

/// Finds the coverage of every pixel of `row`, and the lines near it.
fn fill(cut: *ClipCoverage, row: i32, rule: FillRule) void {
    cut.at = row;
    const middle = @as(f32, @floatFromInt(row)) + 0.5;
    cut.near.clearRetainingCapacity();
    // Twice as far past a line as `ofLines` looks, for the rounding.
    const around = reach + 2 * beside;
    for (cut.lines.items) |line| {
        if (@min(line[0][1], line[1][1]) - around < middle and @max(line[0][1], line[1][1]) + around > middle) cut.near.appendAssumeCapacity(line);
    }
    @memset(cut.row.items, 0);
    for (0..strips) |strip| {
        const y = @as(f32, @floatFromInt(row)) + (@as(f32, @floatFromInt(strip)) + 0.5) / strips;
        cut.crossings.clearRetainingCapacity();
        for (cut.near.items) |line| {
            const a, const b = line;
            if ((a[1] <= y) == (b[1] <= y)) continue;
            cut.crossings.appendAssumeCapacity(.{ .x = a[0] + (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1]), .turn = if (a[1] <= y) 1 else -1 });
        }
        std.mem.sortUnstable(Crossing, cut.crossings.items, {}, Crossing.isBefore);
        var turns: i32 = 0;
        for (cut.crossings.items, 0..) |crossing, i| {
            turns += crossing.turn;
            const is_inside = switch (rule) {
                .nonzero => turns != 0,
                .even_odd => @mod(turns, 2) != 0,
            };
            if (is_inside and i + 1 < cut.crossings.items.len) cut.cover(crossing.x, cut.crossings.items[i + 1].x);
        }
    }
}

/// Adds the strip from `from` to `to` to the pixels it crosses.
fn cover(cut: *ClipCoverage, from: f32, to: f32) void {
    const origin: f32 = @floatFromInt(cut.left);
    const width: f32 = @floatFromInt(cut.row.items.len);
    const start = std.math.clamp(from - origin, 0, width);
    const end = std.math.clamp(to - origin, 0, width);
    if (!(end > start)) return;
    var column: usize = @floor(start);
    const last: usize = @ceil(end);
    while (column < last) : (column += 1) {
        const x: f32 = @floatFromInt(column);
        cut.row.items[column] += (@min(end, x + 1) - @max(start, x)) / strips;
    }
}

const testing = std.testing;

fn expectCovered(shape: style.Shape, cases: []const struct { f32, Vec2 }) !void {
    var cut: ClipCoverage = .{};
    defer cut.deinit(testing.allocator);
    try cut.set(testing.allocator, .of(shape, .{ .w = 100, .h = 50 }), 0, 100);
    for (cases) |case| {
        const expected, const center = case;
        try testing.expectApproxEqAbs(expected, cut.coverage(center), 1e-4);
    }
}

test "a clip path covers what css-shapes-1 says of each shape" {
    // The closest side of the center is 25 away.
    try expectCovered(.{ .circle = .{} }, &.{ .{ 1, .{ 50, 25 } }, .{ 1, .{ 70, 25 } }, .{ 0, .{ 80, 25 } } });
    try expectCovered(.{ .inset = .{ .left = .pixels(10), .top = .share(0.2) } }, &.{ .{ 0, .{ 5.5, 30 } }, .{ 1, .{ 12.5, 30 } }, .{ 0, .{ 50, 5.5 } } });
    try expectCovered(.{ .ellipse = .{} }, &.{ .{ 1, .{ 90.5, 25.5 } }, .{ 0, .{ 95.5, 5.5 } } });
    const triangle = [_]style.paint.Position{ .{ .x = .share(0.5), .y = .{} }, .{ .x = .share(1), .y = .share(1) }, .{ .x = .{}, .y = .share(1) } };
    try expectCovered(.{ .polygon = .{ .points = &triangle } }, &.{ .{ 1, .{ 50.5, 40.5 } }, .{ 0, .{ 5.5, 5.5 } } });
}

test "a polygon covers a pixel by the share of it that is inside, and no line shows where it overlaps itself" {
    const quarter = [_]style.paint.Position{ .{ .x = .pixels(10.25), .y = .pixels(10) }, .{ .x = .pixels(40), .y = .pixels(10) }, .{ .x = .pixels(40), .y = .pixels(20) }, .{ .x = .pixels(39), .y = .pixels(30.5) }, .{ .x = .pixels(10.25), .y = .pixels(30.5) } };
    try expectCovered(.{ .polygon = .{ .points = &quarter } }, &.{ .{ 0.75, .{ 10.5, 20.5 } }, .{ 1, .{ 11.5, 10.5 } }, .{ 0.5, .{ 20.5, 30.5 } }, .{ 0, .{ 20.5, 9.5 } } });
    // A line through the middle of each pixel it passes.
    const half = [_]style.paint.Position{ .{ .x = .pixels(10), .y = .pixels(0) }, .{ .x = .pixels(50), .y = .pixels(40) }, .{ .x = .pixels(10), .y = .pixels(40) } };
    try expectCovered(.{ .polygon = .{ .points = &half } }, &.{ .{ 0.5, .{ 20.5, 10.5 } }, .{ 0.5, .{ 30.5, 20.5 } }, .{ 1, .{ 20.5, 12.5 } } });
    // Three lines in one pixel, a strip half as wide as it with an end in it.
    const strip = [_]style.paint.Position{ .{ .x = .pixels(20.25), .y = .pixels(10) }, .{ .x = .pixels(20.75), .y = .pixels(10) }, .{ .x = .pixels(20.75), .y = .pixels(20.5) }, .{ .x = .pixels(20.25), .y = .pixels(20.5) }, .{ .x = .pixels(20.25), .y = .pixels(15) } };
    try expectCovered(.{ .polygon = .{ .points = &strip } }, &.{ .{ 0.5, .{ 20.5, 12.5 } }, .{ 0.25, .{ 20.5, 20.5 } }, .{ 0, .{ 21.5, 12.5 } } });
    const twice = [_]style.paint.Position{ .{ .x = .pixels(0), .y = .pixels(0) }, .{ .x = .pixels(60), .y = .pixels(0) }, .{ .x = .pixels(60), .y = .pixels(40) }, .{ .x = .pixels(20.5), .y = .pixels(40) }, .{ .x = .pixels(20.5), .y = .pixels(10) }, .{ .x = .pixels(40), .y = .pixels(10) }, .{ .x = .pixels(40), .y = .pixels(20) }, .{ .x = .pixels(0), .y = .pixels(20) } };
    try expectCovered(.{ .polygon = .{ .points = &twice } }, &.{ .{ 1, .{ 20.5, 15.5 } }, .{ 1, .{ 30.5, 19.5 } } });
    try expectCovered(.{ .polygon = .{ .points = &twice, .rule = .even_odd } }, &.{ .{ 0.5, .{ 20.5, 15.5 } }, .{ 0, .{ 30.5, 19.5 } }, .{ 1, .{ 30.5, 25.5 } } });
}
