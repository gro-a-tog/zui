//! The planes of one 3D rendering context in the order to draw them, back
//! to front, split where they cross. Section 4 of `docs/research/css-3d.md`
//! measured three sorts, and this takes the one it found fastest for each
//! kind of context:
//!
//! - planes that all lie in one plane need no sort, since paint order is
//!   their order, and one pass over them finds it;
//! - up to `tree_limit` planes, a BSP tree, whose tests are few;
//! - past that, the pairwise sort of `Overlap`, with a tree for each ring.
//!
//! Every list keeps its capacity from one context to the next, as
//! `std.ArrayList` does when it is cleared, so a context that meets no shape
//! it has not met allocates nothing.

const Order = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Rect = @import("../geometry.zig").Rect;
const Bsp = @import("Bsp.zig");
const Overlap = @import("Overlap.zig");
const space = @import("../space.zig");
const HalfPlane = space.HalfPlane;
const Mat4 = space.Mat4;

bsp: Bsp = .empty,
overlap: Overlap = .empty,
/// After `sort`, the pieces to draw, back to front, as indices into
/// `bsp.polygons`.
pieces: []const u32 = &.{},
/// The sort that the last `sort` took.
method: Method = .paint,

pub const empty: Order = .{};

pub const Method = enum {
    /// Every plane lies in one plane, so paint order is the order.
    paint,
    /// A BSP tree of every plane, inserted in paint order.
    tree,
    /// The planes that overlap on screen, compared pair by pair, with a
    /// tree for each ring.
    pairwise,
};

/// The most planes that `sort` orders with a tree. The study's cube of 6
/// took 0.3 µs with the tree and 1.4 µs pairwise, and its carousel of 50
/// took 17.3 µs with the tree and 5.0 µs pairwise.
pub const tree_limit = 16;

pub fn deinit(order: *Order, gpa: Allocator) void {
    order.bsp.deinit(gpa);
    order.overlap.deinit(gpa);
    order.* = undefined;
}

/// Empties the order for the planes of another context, and keeps every
/// list's capacity.
pub fn clearRetainingCapacity(order: *Order) void {
    order.bsp.clearRetainingCapacity();
    order.pieces = &.{};
}

/// Adds a plane: `rect` in its own coordinates, carried by `matrix` to clip
/// space, where dividing by w gives device pixels. Planes go in paint order,
/// and `paint` is the plane's place in it. Returns the plane's index, which
/// its pieces keep. A plane wholly behind the viewer, or seen edge on, has
/// no piece.
pub fn addPlane(order: *Order, gpa: Allocator, matrix: Mat4, rect: Rect, paint: u32) Allocator.Error!u32 {
    return order.bsp.addPlane(gpa, matrix, rect, paint);
}

/// Puts the planes added since `clearRetainingCapacity` in order, by the
/// sort that `choose` picks.
pub fn sort(order: *Order, gpa: Allocator) Allocator.Error!void {
    return order.sortBy(gpa, order.choose());
}

/// The sort that suits the planes added.
pub fn choose(order: *const Order) Method {
    const polygons = order.bsp.polygons.items;
    if (polygons.len < 2) return .paint;
    const first = polygons[0];
    const is_flat = for (polygons[1..]) |polygon| {
        if (order.bsp.sideOf(first, polygon) != .coplanar) break false;
    } else true;
    if (is_flat) return .paint;
    return if (polygons.len <= tree_limit) .tree else .pairwise;
}

/// Puts the planes in order by `method`, whatever their number.
pub fn sortBy(order: *Order, gpa: Allocator, method: Method) Allocator.Error!void {
    order.method = method;
    const bsp = &order.bsp;
    switch (method) {
        .paint => {
            const count = bsp.polygons.items.len;
            bsp.order.clearRetainingCapacity();
            try bsp.order.ensureTotalCapacity(gpa, count);
            for (0..count) |i| bsp.order.appendAssumeCapacity(@intCast(i));
            order.pieces = bsp.order.items;
        },
        .tree => {
            bsp.clearTree();
            try bsp.build(gpa, null);
            try bsp.walk(gpa);
            order.pieces = bsp.order.items;
        },
        .pairwise => {
            try order.overlap.sort(gpa, bsp);
            order.pieces = order.overlap.order.items;
        },
    }
}

/// The polygon of a piece that `pieces` names.
pub fn polygonOf(order: *const Order, piece: u32) Bsp.Polygon {
    return order.bsp.polygons.items[piece];
}

/// The half-planes that cut a piece that `pieces` names from its plane, in
/// the plane's own coordinates.
pub fn halfPlanesOf(order: *const Order, piece: u32) []const HalfPlane {
    return order.bsp.halfPlanesOf(order.bsp.polygons.items[piece]);
}

/// How many pieces the sort split off: one for each split.
pub fn splits(order: *const Order) u32 {
    return switch (order.method) {
        .paint => 0,
        .tree => order.bsp.stats.splits,
        .pairwise => order.overlap.stats.splits + order.bsp.stats.splits,
    };
}

const testing = std.testing;

test "a context in one plane keeps paint order and splits nothing" {
    const gpa = testing.allocator;
    var order: Order = .empty;
    defer order.deinit(gpa);
    const view = Mat4.translation(.{ .x = 300, .y = 200, .z = 0 }).times(Mat4.perspective(800)).times(Mat4.rotationY(0.4));
    for (0..20) |i| {
        const x: f32 = @floatFromInt(i);
        _ = try order.addPlane(gpa, view, .{ .x = x * 7, .y = 0, .w = 30, .h = 30 }, @intCast(i));
    }
    try order.sort(gpa);
    try testing.expectEqual(.paint, order.method);
    try testing.expectEqual(20, order.pieces.len);
    for (order.pieces, 0..) |piece, i| try testing.expectEqual(i, order.polygonOf(piece).paint);
}

test "a small context takes the tree and a large one the pairwise sort" {
    const gpa = testing.allocator;
    var order: Order = .empty;
    defer order.deinit(gpa);
    const view = Mat4.translation(.{ .x = 300, .y = 200, .z = 0 }).times(Mat4.perspective(800));
    for (0..tree_limit + 1) |i| {
        const x: f32 = @floatFromInt(i);
        _ = try order.addPlane(gpa, view.times(Mat4.rotationY(0.1 * x)), .{ .x = x * 40, .y = 0, .w = 30, .h = 30 }, @intCast(i));
        if (i + 1 == tree_limit) {
            try testing.expectEqual(.tree, order.choose());
        }
    }
    try testing.expectEqual(.pairwise, order.choose());
    order.clearRetainingCapacity();
    try testing.expectEqual(0, order.bsp.polygons.items.len);
}
