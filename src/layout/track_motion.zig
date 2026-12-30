//! Lists of tracks between two others: css-grid-2 §7.2 animates them track by
//! track where they have as many (§grid-template-columns, §repeat-interpolation).

const std = @import("std");
const Allocator = std.mem.Allocator;
const style = @import("../style.zig");
const grid = @import("grid.zig");
const Breadth = grid.Breadth;
const Length = grid.Length;
const TrackPart = grid.TrackPart;
const TrackSize = grid.TrackSize;

/// How often each of two lists counts in a sum of them, and which one gives what
/// does not add up: the names of lines, and a track of another kind.
pub const Weights = struct {
    a: f32,
    b: f32,
    takes_b: bool,

    /// Those of the list `t` of the way from one to the other.
    pub fn at(t: f32) Weights {
        return .{ .a = 1 - t, .b = t, .takes_b = t >= 0.5 };
    }

    /// Those of a list that an animation adds to the one under it.
    pub const added: Weights = .{ .a = 1, .b = 1, .takes_b = true };
};

/// Whether a motion between `a` and `b` goes from track to track, and not from
/// one list to the other half way. A list that repeats tracks as often as they
/// fit has no number of them.
pub fn isMovable(a: []const TrackPart, b: []const TrackPart) bool {
    var others: Iterator = .{ .parts = b };
    var each: Iterator = .{ .parts = a };
    while (each.next()) |part| {
        const other = others.next() orelse return false;
        if (std.meta.activeTag(part.*) != other.*) return false;
        if (part.* != .repeat) continue;
        const repeat = &part.repeat;
        if (repeat.count != .times or !std.meta.eql(repeat.count, other.repeat.count)) return false;
        if (!isMovable(repeat.parts, other.repeat.parts)) return false;
    }
    return others.next() == null;
}

/// Whether a motion between `a` and `b`, two values of `grid-auto-columns` or
/// `grid-auto-rows`, goes from size to size. Unlike a template it needs each
/// size to be of the kind of the other (web-animations-1 §animation-types).
pub fn isListMovable(a: []const TrackSize, b: []const TrackSize) bool {
    if (a.len != b.len) return false;
    return for (a, b) |x, y| {
        if (!areAlike(x, y)) break false;
    } else true;
}

fn areAlike(a: TrackSize, b: TrackSize) bool {
    return switch (a) {
        .breadth => |breadth| b == .breadth and areBreadthsAlike(breadth, b.breadth),
        .range => |range| b == .range and areBreadthsAlike(range.min, b.range.min) and areBreadthsAlike(range.max, b.range.max),
        .fit_content => b == .fit_content,
    };
}

fn areBreadthsAlike(a: Breadth, b: Breadth) bool {
    if (lengthOf(a) != null) return lengthOf(b) != null;
    return std.meta.activeTag(a) == b;
}

/// The sum of `a` and `b`, which `isMovable` says have as many tracks. What it
/// adds lies in `arena`, and the names of the lines where they are.
pub fn sum(arena: Allocator, a: []const TrackPart, b: []const TrackPart, weights: Weights) Allocator.Error![]const TrackPart {
    var others: Iterator = .{ .parts = if (weights.takes_b) a else b };
    const parts = try arena.dupe(TrackPart, if (weights.takes_b) b else a);
    for (parts) |*part| {
        if (part.* == .names) continue;
        const other = others.next().?;
        const x, const y = if (weights.takes_b) .{ other, part } else .{ part, other };
        part.* = switch (x.*) {
            .names => unreachable,
            .track => |size| .{ .track = try sumOfSizes(arena, size, y.track, weights) },
            .repeat => |repeat| .{ .repeat = .{ .count = repeat.count, .parts = try sum(arena, repeat.parts, y.repeat.parts, weights) } },
        };
    }
    return parts;
}

/// The sum of `a` and `b`, the sizes of as many tracks, in `arena`.
pub fn sumOfList(arena: Allocator, a: []const TrackSize, b: []const TrackSize, weights: Weights) Allocator.Error![]const TrackSize {
    const sizes = try arena.alloc(TrackSize, a.len);
    for (sizes, a, b) |*size, x, y| size.* = try sumOfSizes(arena, x, y, weights);
    return sizes;
}

/// The sum of the sizes of two tracks: that of each breadth where both have the
/// same form.
fn sumOfSizes(arena: Allocator, a: TrackSize, b: TrackSize, weights: Weights) Allocator.Error!TrackSize {
    switch (a) {
        .breadth => |breadth| if (b == .breadth) return .{ .breadth = try sumOfBreadths(arena, breadth, b.breadth, weights) },
        .range => |range| if (b == .range) return .minmax(try sumOfBreadths(arena, range.min, b.range.min, weights), try sumOfBreadths(arena, range.max, b.range.max, weights)),
        .fit_content => |limit| if (b == .fit_content) if (try sumOfLengths(arena, limit, b.fit_content, weights)) |length| return .{ .fit_content = length },
    }
    return if (weights.takes_b) b else a;
}

fn sumOfBreadths(arena: Allocator, a: Breadth, b: Breadth, weights: Weights) Allocator.Error!Breadth {
    if (a == .fr and b == .fr) return .{ .fr = @max(weights.a * a.fr + weights.b * b.fr, 0) };
    if (lengthOf(a)) |x| if (lengthOf(b)) |y| if (try sumOfLengths(arena, x, y, weights)) |length| return switch (length) {
        .fixed => |px| .{ .fixed = px },
        .percent => |share| .{ .percent = share },
        .mixed => |mixed| .{ .mixed = mixed },
        else => unreachable,
    };
    return if (weights.takes_b) b else a;
}

fn lengthOf(breadth: Breadth) ?Length {
    return switch (breadth) {
        .fixed => |px| .{ .fixed = px },
        .percent => |share| .{ .percent = share },
        .mixed => |mixed| .{ .mixed = mixed },
        .fr, .min_content, .max_content, .auto => null,
    };
}

/// The sum of two lengths, or null for one that adds to no other. One with a
/// percentage keeps it at 0, since it is `auto` in a container of no known size
/// (css-grid-2 §track-sizes). One without is not below zero
/// (css-values-4 §combining-range), nor is any other once it is laid out.
fn sumOfLengths(arena: Allocator, a: Length, b: Length, weights: Weights) Allocator.Error!?Length {
    const x = distanceOf(a);
    const y = distanceOf(b);
    for ([_]style.paint.AnyDistance{ x, y }) |any| if (any.calculation) |calculation| if (!calculation.isMovable()) return null;
    const mixed = try style.Calculation.sum(arena, &.{ .{ .of = x, .weight = weights.a }, .{ .of = y, .weight = weights.b } });
    if (mixed.calculation) |calculation| return .{ .mixed = .{ .percent = 0, .px = 0, .calculation = calculation } };
    const length = mixed.distance;
    if (a == .fixed and b == .fixed) return .{ .fixed = @max(length.px, 0) };
    if (length.px == 0) return .{ .percent = @max(length.percent, 0) };
    return .{ .mixed = .{ .percent = length.percent, .px = length.px } };
}

fn distanceOf(length: Length) style.paint.AnyDistance {
    return switch (length) {
        .fixed => |px| .pixels(px),
        .percent => |share| .share(share),
        .mixed => |mixed| .{ .distance = .{ .px = mixed.px, .percent = mixed.percent }, .calculation = mixed.calculation },
        else => unreachable,
    };
}

/// The tracks and the repeats of a list, past the names of its lines.
const Iterator = struct {
    parts: []const TrackPart,
    index: usize = 0,

    fn next(it: *Iterator) ?*const TrackPart {
        while (it.index < it.parts.len) {
            defer it.index += 1;
            if (it.parts[it.index] != .names) return &it.parts[it.index];
        }
        return null;
    }
};

test "tracks move one by one where both lists have as many, and half way where a track is of another kind" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = [_]TrackPart{ .{ .track = .fixed(10) }, .{ .names = &.{"middle"} }, .{ .track = .fr(1) }, .{ .track = .minmax(.{ .fixed = 5 }, .{ .fr = 2 }) }, .{ .repeat = .{ .count = .{ .times = 2 }, .parts = &.{.{ .track = .percent(0.1) }} } } };
    const b = [_]TrackPart{ .{ .track = .percent(0.5) }, .{ .track = .auto }, .{ .names = &.{"end"} }, .{ .track = .minmax(.{ .fixed = 15 }, .auto) }, .{ .repeat = .{ .count = .{ .times = 2 }, .parts = &.{.{ .track = .percent(0.3) }} } } };
    try std.testing.expect(isMovable(&a, &b));
    for ([_]struct { f32, []const TrackPart }{
        .{ 0.25, &.{ .{ .track = .{ .breadth = .{ .mixed = .{ .px = 7.5, .percent = 0.125 } } } }, a[1], a[2], .{ .track = .minmax(.{ .fixed = 7.5 }, .{ .fr = 2 }) }, .{ .repeat = .{ .count = .{ .times = 2 }, .parts = &.{.{ .track = .percent(0.15) }} } } } },
        .{ 0.75, &.{ .{ .track = .{ .breadth = .{ .mixed = .{ .px = 2.5, .percent = 0.375 } } } }, b[1], b[2], .{ .track = .minmax(.{ .fixed = 12.5 }, .auto) }, .{ .repeat = .{ .count = .{ .times = 2 }, .parts = &.{.{ .track = .percent(0.25) }} } } } },
        .{ 1, &b },
    }) |case| try expectNear(case[1], try sum(arena.allocator(), &a, &b, .at(case[0])));
    // No track is below nothing.
    try expectNear(&.{ .{ .track = .fixed(0) }, .{ .track = .fr(0) } }, try sum(arena.allocator(), &.{ .{ .track = .fixed(1) }, .{ .track = .fr(1) } }, &.{ .{ .track = .fixed(9) }, .{ .track = .fr(9) } }, .at(-1)));
    // An animation adds a track of a kind to one of it, and gives any other.
    try expectNear(&.{ .{ .track = .fixed(3) }, .{ .track = .fr(1) } }, try sum(arena.allocator(), &.{ .{ .track = .fixed(1) }, .{ .track = .auto } }, &.{ .{ .track = .fixed(2) }, .{ .track = .fr(1) } }, .added));
    const filled = [_]TrackPart{.{ .repeat = .{ .count = .auto_fill, .parts = &.{.{ .track = .fixed(10) }} } }};
    for ([_][2][]const TrackPart{ .{ &a, a[0..3] }, .{ a[4..], b[0..1] }, .{ &.{}, a[0..1] }, .{ &filled, &filled }, .{ a[4..], &.{.{ .repeat = .{ .count = .{ .times = 3 }, .parts = a[4].repeat.parts } }} } }) |pair| {
        try std.testing.expect(!isMovable(pair[0], pair[1]) and !isMovable(pair[1], pair[0]));
    }
}

test "the sizes of implicit tracks move where each is of the kind of the other" {
    for ([_]struct { []const TrackSize, []const TrackSize, bool }{
        .{ &.{ .fixed(1), .fr(1) }, &.{ .percent(1), .fr(2) }, true },
        .{ &.{.minmax(.{ .fixed = 1 }, .auto)}, &.{.minmax(.{ .percent = 1 }, .auto)}, true },
        .{ &.{.fitContent(.{ .fixed = 1 })}, &.{.fitContent(.{ .percent = 1 })}, true },
        .{ &.{ .fixed(1), .auto }, &.{ .fixed(1), .fixed(1) }, false },
        .{ &.{.minmax(.{ .fixed = 1 }, .auto)}, &.{.minmax(.{ .fixed = 1 }, .{ .fr = 1 })}, false },
        .{ &.{.auto}, &.{ .auto, .auto }, false },
        .{ &.{.fixed(1)}, &.{.fitContent(.{ .fixed = 1 })}, false },
    }) |case| try std.testing.expectEqual(case[2], isListMovable(case[0], case[1]));
}

fn expectNear(expected: []const TrackPart, parts: []const TrackPart) !void {
    try std.testing.expectEqual(expected.len, parts.len);
    for (expected, parts) |x, y| switch (x) {
        .names => try std.testing.expectEqualDeep(x, y),
        .repeat => |repeat| try expectNear(repeat.parts, y.repeat.parts),
        .track => |size| switch (size) {
            .breadth => |breadth| try expectNearBreadth(breadth, y.track.breadth),
            .range => |range| {
                try expectNearBreadth(range.min, y.track.range.min);
                try expectNearBreadth(range.max, y.track.range.max);
            },
            .fit_content => unreachable,
        },
    };
}

fn expectNearBreadth(expected: Breadth, breadth: Breadth) !void {
    try std.testing.expectEqual(std.meta.activeTag(expected), std.meta.activeTag(breadth));
    switch (expected) {
        .mixed => |mixed| {
            try std.testing.expectApproxEqAbs(mixed.px, breadth.mixed.px, 0.0001);
            try std.testing.expectApproxEqAbs(mixed.percent, breadth.mixed.percent, 0.0001);
        },
        inline .fixed, .percent, .fr => |value, tag| try std.testing.expectApproxEqAbs(value, @field(breadth, @tagName(tag)), 0.0001),
        else => {},
    }
}
