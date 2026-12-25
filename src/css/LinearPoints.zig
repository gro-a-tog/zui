//! The points of the `linear()` easings that the sheets of a window declare,
//! each list once. A transition under way borrows them from here, since it may
//! outlive the sheet that timed it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Point = @import("../motion.zig").Easing.Points.Point;
const LinearPoints = @This();

lists: std.hash_map.Custom([]const Point, void, Context, std.hash_map.default_max_load_percentage) = .empty,
arena: std.heap.ArenaAllocator.State = .init,

const Context = struct {
    pub fn hash(_: Context, points: []const Point) u64 {
        return std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(points));
    }

    pub fn eql(_: Context, a: []const Point, b: []const Point) bool {
        return std.mem.eql(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b));
    }
};

pub fn deinit(kept: *LinearPoints, gpa: Allocator) void {
    kept.lists.deinit(gpa);
    kept.arena.promote(gpa).deinit();
    kept.* = undefined;
}

/// The list equal to `points` that lives until `deinit`.
pub fn keep(kept: *LinearPoints, gpa: Allocator, points: []const Point) Allocator.Error![]const Point {
    const found = try kept.lists.getOrPut(gpa, points);
    if (found.found_existing) return found.key_ptr.*;
    errdefer kept.lists.removeByPtr(found.key_ptr);
    var arena = kept.arena.promote(gpa);
    defer kept.arena = arena.state;
    found.key_ptr.* = try arena.allocator().dupe(Point, points);
    return found.key_ptr.*;
}

test "equal lists of points are kept once" {
    const gpa = std.testing.allocator;
    var kept: LinearPoints = .{};
    defer kept.deinit(gpa);
    const from: Point = .{ .input = 0, .output = 0 };
    var points = [_]Point{ from, .{ .input = 1, .output = 1 } };
    const first = try kept.keep(gpa, &points);
    points[1].output = 2;
    const second = try kept.keep(gpa, &points);
    points[1].output = 1;
    try std.testing.expectEqual(first.ptr, (try kept.keep(gpa, &points)).ptr);
    try std.testing.expectEqual(1, first[1].output);
    try std.testing.expectEqual(2, second[1].output);
}
