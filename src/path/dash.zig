//! Cuts a path into dashes, as SVG's `stroke-dasharray` and
//! `stroke-dashoffset` say, for a backend whose stroker draws no dashes, as
//! FreeType's does not.
//!
//! Curves become runs of lines first, within a tolerance. Each dash is an
//! open contour, so the stroker gives it a cap at each end. On a closed
//! contour, a dash that runs through the contour's start is one dash, which
//! turns there with a join, as SVG 2 §stroke-dashing joins the last dash of
//! a closed subpath to its first: the first dash is moved onto the end of
//! the last, and a dash that runs all the way round is closed.
//!
//! It appends to a builder that the caller keeps, as `std.ArrayList.print`
//! appends to its list, so that a builder kept between calls allocates
//! nothing once it is large enough.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const Point = geometry.Point;
const path = @import("../path.zig");

/// The most dashes one call cuts. A pattern finer than that draws solid
/// lines, which is what a finer one looks like at any size worth drawing.
pub const max_dashes = 1 << 16;

/// Appends the dashes of `drawn` to `out`, each an open contour, and
/// returns true. Each contour of `drawn` starts at `offset` into `pattern`,
/// which repeats, and a pattern of odd length repeats once more before it
/// starts over. Curves become lines that stray from them by at most
/// `tolerance`, in the units of `drawn`.
///
/// Returns false and appends nothing when the dashes draw solid lines: a
/// pattern that is empty, has a negative length, adds up to zero, or would
/// cut more than `max_dashes` dashes.
pub fn dash(
    gpa: Allocator,
    drawn: path.Path,
    pattern: []const f32,
    offset: f32,
    tolerance: f32,
    out: *path.Builder,
) Allocator.Error!bool {
    var total: f32 = 0;
    for (pattern) |length| {
        if (!(length >= 0)) return false;
        total += length;
    }
    if (!(total > 0)) return false;
    const repeats: usize = if (pattern.len % 2 == 1) 2 else 1;
    const period = total * @as(f32, @floatFromInt(repeats));

    var length: Length = .{};
    try walkLines(drawn, tolerance, &length);
    if (length.total / period * @as(f32, @floatFromInt(pattern.len * repeats)) > max_dashes) return false;

    var cutter: Cutter = .{
        .gpa = gpa,
        .out = out,
        .pattern = pattern,
        .count = pattern.len * repeats,
        .first = undefined,
        .first_left = undefined,
    };
    // Where `offset` falls in the pattern.
    var phase = @mod(offset, period);
    if (!(phase >= 0 and phase < period)) phase = 0;
    var index: usize = 0;
    while (index + 1 < cutter.count and phase >= pattern[index % pattern.len]) : (index += 1) {
        phase -= pattern[index % pattern.len];
    }
    cutter.first = index;
    cutter.first_left = pattern[index % pattern.len] - phase;
    try walkLines(drawn, tolerance, &cutter);
    try cutter.endDash();
    return true;
}

/// Adds up the length of the lines it is handed.
const Length = struct {
    total: f32 = 0,

    fn step(length: *Length, s: Step) Allocator.Error!void {
        switch (s) {
            .start, .close => {},
            .line => |line| length.total += distance(line.from, line.to),
        }
    }
};

fn distance(a: Point, b: Point) f32 {
    return std.math.hypot(b.x - a.x, b.y - a.y);
}

/// What `walkLines` hands its visitor: the start of each contour, each
/// line along it, and the end of a contour that closes, after its closing
/// line.
const Step = union(enum) {
    start: Point,
    line: struct { from: Point, to: Point },
    close,
};

/// Hands `visitor`, a pointer to a type that declares
/// `step(visitor, Step) !void`, the path as runs of lines that stray from its
/// curves by at most `tolerance`, as std/sort.zig hands its context each
/// comparison.
fn walkLines(drawn: path.Path, tolerance: f32, visitor: anytype) Allocator.Error!void {
    var start: Point = .{};
    var at: Point = .{};
    var it = drawn.iterator();
    while (it.next()) |segment| switch (segment) {
        .move => |to| {
            start = to;
            at = to;
            try visitor.step(.{ .start = to });
        },
        .line => |to| {
            try visitor.step(.{ .line = .{ .from = at, .to = to } });
            at = to;
        },
        .quad => |curve| {
            const count = pieces(secondDifference(at, curve.control, curve.to) / 4, tolerance);
            var from = at;
            for (1..count + 1) |i| {
                const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(count));
                const to = if (i == count) curve.to else quadAt(at, curve.control, curve.to, t);
                try visitor.step(.{ .line = .{ .from = from, .to = to } });
                from = to;
            }
            at = curve.to;
        },
        .cubic => |curve| {
            const bend = @max(secondDifference(at, curve.control_0, curve.control_1), secondDifference(curve.control_0, curve.control_1, curve.to));
            const count = pieces(bend * 3 / 4, tolerance);
            var from = at;
            for (1..count + 1) |i| {
                const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(count));
                const to = if (i == count) curve.to else cubicAt(at, curve.control_0, curve.control_1, curve.to, t);
                try visitor.step(.{ .line = .{ .from = from, .to = to } });
                from = to;
            }
            at = curve.to;
        },
        .close => {
            try visitor.step(.{ .line = .{ .from = at, .to = start } });
            try visitor.step(.close);
            at = start;
        },
    };
}

/// How far a curve bends: the length of the second difference of three
/// points along its control polygon.
fn secondDifference(a: Point, b: Point, c: Point) f32 {
    return std.math.hypot(a.x - 2 * b.x + c.x, a.y - 2 * b.y + c.y);
}

/// How many lines follow a curve within `tolerance`, when its chords stray
/// by at most `bend` divided by the square of their count.
fn pieces(bend: f32, tolerance: f32) usize {
    const count = @ceil(@sqrt(bend / @max(tolerance, 1e-6)));
    return @intFromFloat(std.math.clamp(count, 1, 1024));
}

fn quadAt(p0: Point, p1: Point, p2: Point, t: f32) Point {
    const u = 1 - t;
    return .{
        .x = u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x,
        .y = u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y,
    };
}

fn cubicAt(p0: Point, p1: Point, p2: Point, p3: Point, t: f32) Point {
    const u = 1 - t;
    const a = u * u * u;
    const b = 3 * u * u * t;
    const c = 3 * u * t * t;
    const d = t * t * t;
    return .{
        .x = a * p0.x + b * p1.x + c * p2.x + d * p3.x,
        .y = a * p0.y + b * p1.y + c * p2.y + d * p3.y,
    };
}

/// Cuts lines into dashes as they come.
const Cutter = struct {
    gpa: Allocator,
    out: *path.Builder,
    pattern: []const f32,
    /// How many lengths make the pattern once it has repeated.
    count: usize,
    /// Where each contour starts: the index of a length, and what is left
    /// of it.
    first: usize,
    first_left: f32,
    index: usize = 0,
    left: f32 = 0,
    /// Where the dash being drawn starts in `out`, or null between dashes.
    dash_verb: ?usize = null,
    dash_length: f32 = 0,
    /// Where the contour's first dash is in `out`, when it starts at the
    /// contour's start: its first verb and point, and, once it ends, one
    /// past its last.
    first_verb: ?usize = null,
    first_point: usize = 0,
    first_end: ?struct { verb: usize, point: usize } = null,

    fn isOn(cutter: *const Cutter) bool {
        return cutter.index % 2 == 0;
    }

    fn step(cutter: *Cutter, s: Step) Allocator.Error!void {
        switch (s) {
            .start => |at| {
                try cutter.endDash();
                cutter.index = cutter.first;
                cutter.left = cutter.first_left;
                cutter.first_verb = null;
                cutter.first_end = null;
                if (cutter.isOn()) {
                    cutter.first_verb = cutter.out.verbs.items.len;
                    cutter.first_point = cutter.out.points.items.len;
                    try cutter.startDash(at);
                }
            },
            .close => try cutter.join(),
            .line => |line| {
                const length = distance(line.from, line.to);
                var done: f32 = 0;
                while (length - done > cutter.left) {
                    done += cutter.left;
                    const at = lerp(line.from, line.to, done / length);
                    if (cutter.isOn()) {
                        try cutter.lineTo(at, cutter.left);
                        try cutter.endDash();
                    }
                    cutter.index = (cutter.index + 1) % cutter.count;
                    cutter.left = cutter.pattern[cutter.index % cutter.pattern.len];
                    if (cutter.isOn()) try cutter.startDash(at);
                }
                const rest = length - done;
                cutter.left -= rest;
                if (cutter.isOn()) try cutter.lineTo(line.to, rest);
            },
        }
    }

    fn startDash(cutter: *Cutter, at: Point) Allocator.Error!void {
        cutter.dash_verb = cutter.out.verbs.items.len;
        cutter.dash_length = 0;
        try cutter.out.moveTo(cutter.gpa, at);
    }

    fn lineTo(cutter: *Cutter, to: Point, length: f32) Allocator.Error!void {
        if (length == 0) return;
        cutter.dash_length += length;
        try cutter.out.lineTo(cutter.gpa, to);
    }

    /// Joins the dash being drawn, at the end of a closed contour, to the
    /// contour's first dash, when that one starts at the contour's start:
    /// the first dash's lines go onto the end of this one, and the first
    /// dash comes out. A dash that is the first one goes all the way round,
    /// and closes.
    fn join(cutter: *Cutter) Allocator.Error!void {
        const verb = cutter.dash_verb orelse return;
        const first = cutter.first_verb orelse return;
        const out = cutter.out;
        if (verb == first) {
            if (cutter.dash_length > 0) try out.close(cutter.gpa);
            cutter.dash_verb = null;
            return;
        }
        const end = cutter.first_end orelse return;
        // The first dash is a move and lines, so its points after the move
        // are the ends of its lines.
        const lines = end.point - cutter.first_point - 1;
        try out.points.ensureUnusedCapacity(cutter.gpa, lines);
        try out.verbs.ensureUnusedCapacity(cutter.gpa, lines);
        for (cutter.first_point + 1..end.point) |at| {
            out.points.appendAssumeCapacity(out.points.items[at]);
            out.verbs.appendAssumeCapacity(.line);
        }
        out.points.replaceRangeAssumeCapacity(cutter.first_point, end.point - cutter.first_point, &.{});
        out.verbs.replaceRangeAssumeCapacity(first, end.verb - first, &.{});
        cutter.dash_verb = verb - (end.verb - first);
        cutter.first_verb = null;
        cutter.first_end = null;
    }

    /// Ends the dash being drawn, and takes it back out when it has no
    /// length, which would draw nothing but a stroker's caps.
    fn endDash(cutter: *Cutter) Allocator.Error!void {
        const verb = cutter.dash_verb orelse return;
        cutter.dash_verb = null;
        const out = cutter.out;
        if (cutter.dash_length > 0) {
            out.is_open = false;
            if (cutter.first_verb == verb) cutter.first_end = .{ .verb = out.verbs.items.len, .point = out.points.items.len };
            return;
        }
        if (cutter.first_verb == verb) cutter.first_verb = null;
        var points: usize = 0;
        for (out.verbs.items[verb..]) |taken| points += taken.pointCount();
        out.verbs.shrinkRetainingCapacity(verb);
        out.points.shrinkRetainingCapacity(out.points.items.len - points);
        out.is_open = false;
    }
};

fn lerp(a: Point, b: Point, t: f32) Point {
    return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
}

const testing = std.testing;

fn addLine(gpa: Allocator, builder: *path.Builder, from: Point, to: Point) !void {
    try builder.moveTo(gpa, from);
    try builder.lineTo(gpa, to);
}

test "a line cuts into dashes that start at the offset into the pattern" {
    const gpa = testing.allocator;
    var source: path.Builder = .empty;
    defer source.deinit(gpa);
    var out: path.Builder = .empty;
    defer out.deinit(gpa);
    try addLine(gpa, &source, .{ .x = 0, .y = 0 }, .{ .x = 20, .y = 0 });

    try testing.expect(try dash(gpa, source.path(), &.{ 4, 2 }, 0, 0.1, &out));
    // Dashes at 0 to 4, 6 to 10, 12 to 16 and 18 to 20.
    const dashes = out.path();
    try testing.expectEqualSlices(path.Verb, &.{ .move, .line, .move, .line, .move, .line, .move, .line }, dashes.verbs);
    const xs = [_]f32{ 0, 4, 6, 10, 12, 16, 18, 20 };
    for (xs, dashes.points) |x, point| try testing.expectApproxEqAbs(x, point.x, 1e-4);

    // An offset of 5 starts a unit into the gap.
    out.clearRetainingCapacity();
    try testing.expect(try dash(gpa, source.path(), &.{ 4, 2 }, 5, 0.1, &out));
    const shifted = [_]f32{ 1, 5, 7, 11, 13, 17, 19, 20 };
    for (shifted, out.path().points) |x, point| try testing.expectApproxEqAbs(x, point.x, 1e-4);
}

test "a pattern of odd length repeats once more, and a dash goes round a corner" {
    const gpa = testing.allocator;
    var source: path.Builder = .empty;
    defer source.deinit(gpa);
    var out: path.Builder = .empty;
    defer out.deinit(gpa);
    try source.moveTo(gpa, .{ .x = 0, .y = 0 });
    try source.lineTo(gpa, .{ .x = 3, .y = 0 });
    try source.lineTo(gpa, .{ .x = 3, .y = 6 });

    // 5 on, 5 off, 5 on: the first dash turns the corner at 3,0.
    try testing.expect(try dash(gpa, source.path(), &.{5}, 0, 0.1, &out));
    const dashes = out.path();
    try testing.expectEqualSlices(path.Verb, &.{ .move, .line, .line }, dashes.verbs);
    try testing.expectEqual(Point{ .x = 3, .y = 0 }, dashes.points[1]);
    try testing.expectApproxEqAbs(2, dashes.points[2].y, 1e-4);
}

test "a closed contour dashes along its closing line, and a curve as lines" {
    const gpa = testing.allocator;
    var source: path.Builder = .empty;
    defer source.deinit(gpa);
    var out: path.Builder = .empty;
    defer out.deinit(gpa);
    try source.moveTo(gpa, .{ .x = 0, .y = 0 });
    try source.lineTo(gpa, .{ .x = 10, .y = 0 });
    try source.lineTo(gpa, .{ .x = 10, .y = 10 });
    try source.close(gpa);
    try testing.expect(try dash(gpa, source.path(), &.{ 1, 1 }, 0, 0.1, &out));
    // The perimeter is 34.1, so 18 dashes, the last along the closing line,
    // which runs on through the start into the first, as one dash that
    // ends where the first did.
    var dashes: usize = 0;
    for (out.path().verbs) |verb| dashes += @intFromBool(verb == .move);
    try testing.expectEqual(17, dashes);
    const last = out.path().points[out.path().points.len - 1];
    try testing.expectEqual(Point{ .x = 1, .y = 0 }, last);

    // A half circle of radius 10 is 31.4 long: 16 dashes of 1 and gaps of 1,
    // each on the circle.
    source.clearRetainingCapacity();
    out.clearRetainingCapacity();
    try source.arc(gpa, .{ .x = 0, .y = 0 }, 10, 0, std.math.pi, false);
    try testing.expect(try dash(gpa, source.path(), &.{ 1, 1 }, 0, 0.01, &out));
    dashes = 0;
    for (out.path().verbs) |verb| dashes += @intFromBool(verb == .move);
    try testing.expectEqual(16, dashes);
    for (out.path().points) |point| try testing.expectApproxEqAbs(10, std.math.hypot(point.x, point.y), 0.02);
}

test "the dashes of a closed contour meet at its start with a join, as one dash" {
    const gpa = testing.allocator;
    var source: path.Builder = .empty;
    defer source.deinit(gpa);
    var out: path.Builder = .empty;
    defer out.deinit(gpa);
    // A square of side 10 from its top-left corner, 40 long, in dashes of
    // 6 and gaps of 4 from 4 into the pattern: dashes from 36 through the
    // corner to 2, and at 6, 16 and 26.
    try source.moveTo(gpa, .{ .x = 0, .y = 0 });
    try source.lineTo(gpa, .{ .x = 10, .y = 0 });
    try source.lineTo(gpa, .{ .x = 10, .y = 10 });
    try source.lineTo(gpa, .{ .x = 0, .y = 10 });
    try source.close(gpa);
    try testing.expect(try dash(gpa, source.path(), &.{ 6, 4 }, 4, 0.1, &out));
    const dashes = out.path();
    var moves: usize = 0;
    for (dashes.verbs) |verb| moves += @intFromBool(verb == .move);
    try testing.expectEqual(4, moves);
    // The last dash starts on the left side and turns the corner at 0, 0,
    // which it holds as a point between its lines, onto the top.
    const last_move = std.mem.findScalarLast(path.Verb, dashes.verbs, .move).?;
    var point: usize = 0;
    for (dashes.verbs[0..last_move]) |verb| point += verb.pointCount();
    try testing.expectEqual(Point{ .x = 0, .y = 4 }, dashes.points[point]);
    try testing.expectEqual(Point{ .x = 0, .y = 0 }, dashes.points[point + 1]);
    try testing.expectEqual(Point{ .x = 2, .y = 0 }, dashes.points[point + 2]);
    try testing.expectEqual(point + 3, dashes.points.len);

    // A dash longer than the contour goes round and closes.
    out.clearRetainingCapacity();
    try testing.expect(try dash(gpa, source.path(), &.{ 50, 10 }, 0, 0.1, &out));
    try testing.expectEqual(path.Verb.close, out.path().verbs[out.path().verbs.len - 1]);
}

test "a pattern that draws solid lines cuts nothing" {
    const gpa = testing.allocator;
    var source: path.Builder = .empty;
    defer source.deinit(gpa);
    var out: path.Builder = .empty;
    defer out.deinit(gpa);
    try addLine(gpa, &source, .{ .x = 0, .y = 0 }, .{ .x = 1e6, .y = 0 });
    try testing.expect(!try dash(gpa, source.path(), &.{}, 0, 0.1, &out));
    try testing.expect(!try dash(gpa, source.path(), &.{ 0, 0 }, 0, 0.1, &out));
    try testing.expect(!try dash(gpa, source.path(), &.{ 4, -1 }, 0, 0.1, &out));
    try testing.expect(!try dash(gpa, source.path(), &.{ 1, 1 }, 0, 0.1, &out));
    try testing.expectEqual(0, out.path().verbs.len);
    // A dash of no length draws nothing, and its gap still counts.
    out.clearRetainingCapacity();
    source.clearRetainingCapacity();
    try addLine(gpa, &source, .{ .x = 0, .y = 0 }, .{ .x = 10, .y = 0 });
    try testing.expect(try dash(gpa, source.path(), &.{ 0, 4, 2, 4 }, 0, 0.1, &out));
    try testing.expectEqualSlices(path.Verb, &.{ .move, .line }, out.path().verbs);
    try testing.expectEqual(4, out.path().points[0].x);
}
