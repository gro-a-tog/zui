//! The planes of one 3D rendering context, sorted back to front by a BSP
//! tree that is built again each frame, as css-transforms-2 asks: planes
//! that pass through each other are split where they meet, and coplanar
//! planes draw in paint order. `Order` takes it for a small context and for
//! each ring of overlaps that `Overlap` finds.
//!
//! Every plane is a rectangle in its own coordinates, carried to the screen
//! by a 4x4 matrix. The tree is built after the perspective divide, where a
//! viewer looks straight down the z axis from in front, so the walk asks
//! only which way each node's plane faces. Chromium does the same
//! (`components/viz/service/display/bsp_tree.cc`).
//!
//! Ported from the probe's `.audit/probes/css-3d/Bsp.zig`. Its split is the
//! owner's engine's: `sort` in `~/projects/gamedev/engine/src/csg.zig`, with
//! its `Side` mask and its stack of pending pieces in place of recursion,
//! which `treeOf` there uses. What differs from csg.zig, and why:
//!
//! - csg.zig keeps a plane per node and drops faces in it. This keeps every
//!   coplanar piece in its node's list in paint order, because the pieces are
//!   what gets drawn. Chromium keeps them the same way.
//! - csg.zig puts split vertices in an arena that a combine frees. A frame
//!   here keeps its lists, so `vertices` is a list whose capacity outlives
//!   the frame, and a steady frame allocates nothing.
//! - The cut point comes from the two distances already measured, as
//!   Chromium's `draw_polygon.cc` does, so its denominator is never zero.
//! - Each piece also keeps the half-planes that cut it from its plane, in
//!   the plane's own coordinates, so that a renderer can clip the plane's
//!   records to the piece.
//!
//! The container is unmanaged, as `std.ArrayList` is: `.empty`, and the
//! allocator on each call that may grow a list.

const Bsp = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Rect = @import("../geometry.zig").Rect;
const space = @import("../space.zig");
const HalfPlane = space.HalfPlane;
const Mat4 = space.Mat4;
const Vec3 = space.Vec3;
const Vec4 = space.Vec4;

/// Every vertex of every polygon, after the perspective divide: x and y in
/// device pixels, and z larger nearer the viewer.
vertices: std.ArrayList(Vec3) = .empty,
polygons: std.ArrayList(Polygon) = .empty,
/// Half-planes in the coordinates of a polygon's plane.
half_planes: std.ArrayList(HalfPlane) = .empty,
/// The matrix of each plane, by the index `addPlane` returned.
matrices: std.ArrayList(Mat4) = .empty,
nodes: std.ArrayList(Node) = .empty,
/// The node at the top of the tree, or `none` before `build`.
root: u32 = none,
pending: std.ArrayList(Pending) = .empty,
stack: std.ArrayList(Visit) = .empty,
scratch: std.ArrayList(u32) = .empty,
/// The polygons to draw, back to front, after `walk`.
order: std.ArrayList(u32) = .empty,
stats: Stats = .{},

pub const empty: Bsp = .{};

pub const none = std.math.maxInt(u32);

/// Points nearer a plane than this, in device pixels, are on it. Chromium
/// and WebKit both use this value.
pub const epsilon = 0.05;

/// Points nearer the viewer's plane than this `w` are cut away before the
/// divide, as Chromium's `MapClippedQuad3d` cuts a quad at w = 0.
pub const near_w = 1e-3;

/// A polygon with more corners than this is not split. Each split adds one
/// corner, and a plane starts with at most five.
pub const max_corners = 32;

/// A convex piece of one plane, its corners in order.
pub const Polygon = struct {
    first: u32,
    len: u32,
    /// The plane through it: `normal` dotted with a point on it is `w`.
    /// `normal` points the way the plane's front faces.
    normal: Vec3,
    w: f32,
    /// Which plane it is a piece of, as `addPlane` returned it.
    plane: u32,
    /// The plane's place in paint order. Coplanar pieces draw by it.
    paint: u32,
    /// The half-planes that cut this piece from its plane.
    first_half_plane: u32,
    half_plane_len: u32,
    /// The next piece in its node's list, or `none`.
    next: u32 = none,

    /// Whether the viewer sees the plane's back.
    pub fn isBackFacing(polygon: Polygon) bool {
        return polygon.normal.z < 0;
    }
};

const Node = struct {
    /// The polygon whose plane splits the space here.
    polygon: u32,
    /// The pieces in that plane, the splitter among them, in the order they
    /// arrived, which is paint order unless `is_sorted` is false.
    head: u32,
    tail: u32,
    is_sorted: bool = true,
    front: u32 = none,
    back: u32 = none,
};

/// A piece on its way down, and the link it arrives through.
const Pending = struct {
    polygon: u32,
    /// The node whose child link it follows, or `none` for the root.
    parent: u32,
    side: enum { front, back },
};

const Visit = struct { node: u32, step: enum { first, middle, last } };

pub const Stats = struct {
    /// Pieces cut in two.
    splits: u32 = 0,
    /// Pieces tested against a plane.
    tests: u32 = 0,
    nodes: u32 = 0,
    /// The most nodes from the root to a leaf.
    depth: u32 = 0,
};

pub fn deinit(bsp: *Bsp, gpa: Allocator) void {
    bsp.vertices.deinit(gpa);
    bsp.polygons.deinit(gpa);
    bsp.half_planes.deinit(gpa);
    bsp.matrices.deinit(gpa);
    bsp.nodes.deinit(gpa);
    bsp.pending.deinit(gpa);
    bsp.stack.deinit(gpa);
    bsp.scratch.deinit(gpa);
    bsp.order.deinit(gpa);
    bsp.* = undefined;
}

/// Empties every list and keeps its capacity, for the next frame.
pub fn clearRetainingCapacity(bsp: *Bsp) void {
    bsp.vertices.clearRetainingCapacity();
    bsp.polygons.clearRetainingCapacity();
    bsp.half_planes.clearRetainingCapacity();
    bsp.matrices.clearRetainingCapacity();
    bsp.clearTree();
    bsp.scratch.clearRetainingCapacity();
    bsp.stats = .{};
}

/// Empties the tree and keeps the polygons, so that another tree can be
/// built over some of them.
pub fn clearTree(bsp: *Bsp) void {
    bsp.nodes.clearRetainingCapacity();
    bsp.pending.clearRetainingCapacity();
    bsp.stack.clearRetainingCapacity();
    bsp.order.clearRetainingCapacity();
    bsp.root = none;
}

/// A rectangle as a plane of the context holds it. `matrix` takes a point
/// of the plane's own coordinates, with z = 0, to clip space, where
/// dividing by w gives device pixels. Returns the plane's index, which its
/// pieces keep. A plane wholly behind the viewer, or seen edge on, adds no
/// polygon and still gets its index.
pub fn addPlane(bsp: *Bsp, gpa: Allocator, matrix: Mat4, rect: Rect, paint: u32) Allocator.Error!u32 {
    const plane: u32 = @intCast(bsp.matrices.items.len);
    try bsp.matrices.append(gpa, matrix);
    const x0 = rect.x;
    const y0 = rect.y;
    const x1 = rect.x + rect.w;
    const y1 = rect.y + rect.h;
    const corners = [4]Vec4{
        matrix.timesVec4(.{ .x = x0, .y = y0, .z = 0, .w = 1 }),
        matrix.timesVec4(.{ .x = x1, .y = y0, .z = 0, .w = 1 }),
        matrix.timesVec4(.{ .x = x1, .y = y1, .z = 0, .w = 1 }),
        matrix.timesVec4(.{ .x = x0, .y = y1, .z = 0, .w = 1 }),
    };
    // A plane crossing w = 0 would wrap through infinity, so it is cut
    // there first. One cut adds at most one corner.
    try bsp.vertices.ensureUnusedCapacity(gpa, 5);
    const first: u32 = @intCast(bsp.vertices.items.len);
    for (corners, 0..) |a, i| {
        const b = corners[(i + 1) % corners.len];
        if (a.w > near_w) bsp.vertices.appendAssumeCapacity(a.toCartesian());
        if ((a.w > near_w) != (b.w > near_w)) {
            const t = (near_w - a.w) / (b.w - a.w);
            const crossing: Vec4 = .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t, .z = a.z + (b.z - a.z) * t, .w = near_w };
            bsp.vertices.appendAssumeCapacity(crossing.toCartesian());
        }
    }
    const len: u32 = @as(u32, @intCast(bsp.vertices.items.len)) - first;
    if (len < 3) {
        bsp.vertices.shrinkRetainingCapacity(first);
        return plane;
    }
    const normal = newellNormal(bsp.vertices.items[first..][0..len]);
    if (normal.mag() == 0) {
        bsp.vertices.shrinkRetainingCapacity(first);
        return plane;
    }
    const unit = normal.normalized();
    try bsp.polygons.append(gpa, .{
        .first = first,
        .len = len,
        .normal = unit,
        .w = unit.innerProd(bsp.vertices.items[first]),
        .plane = plane,
        .paint = paint,
        .first_half_plane = @intCast(bsp.half_planes.items.len),
        .half_plane_len = 0,
    });
    return plane;
}

/// The normal of a polygon by Newell's method, which a polygon that is not
/// quite flat does not upset. Its length is twice the area.
fn newellNormal(corners: []const Vec3) Vec3 {
    var n: Vec3 = .zero;
    for (corners, 0..) |a, i| {
        const b = corners[(i + 1) % corners.len];
        n.x += (a.y - b.y) * (a.z + b.z);
        n.y += (a.z - b.z) * (a.x + b.x);
        n.z += (a.x - b.x) * (a.y + b.y);
    }
    return n;
}

/// Builds the tree from the polygons that `insertion` names, in its order,
/// or from every polygon in paint order when it is null. The first piece to
/// reach an empty link splits the space there, as the first polygon of each
/// list does in Chromium's `BspTree::BuildTree`.
pub fn build(bsp: *Bsp, gpa: Allocator, insertion: ?[]const u32) Allocator.Error!void {
    const count: usize = if (insertion) |order| order.len else bsp.polygons.items.len;
    try bsp.nodes.ensureTotalCapacity(gpa, count);
    for (0..count) |i| {
        const polygon: u32 = if (insertion) |order| order[i] else @intCast(i);
        try bsp.pending.append(gpa, .{ .polygon = polygon, .parent = none, .side = .front });
        while (bsp.pending.pop()) |item| try bsp.place(gpa, item);
    }
    bsp.stats.nodes = @intCast(bsp.nodes.items.len);
}

fn place(bsp: *Bsp, gpa: Allocator, item: Pending) Allocator.Error!void {
    const link: *u32 = if (item.parent == none)
        &bsp.root
    else switch (item.side) {
        .front => &bsp.nodes.items[item.parent].front,
        .back => &bsp.nodes.items[item.parent].back,
    };
    if (link.* == none) {
        bsp.polygons.items[item.polygon].next = none;
        link.* = @intCast(bsp.nodes.items.len);
        try bsp.nodes.append(gpa, .{ .polygon = item.polygon, .head = item.polygon, .tail = item.polygon });
        return;
    }
    const at = link.*;
    const splitter = bsp.polygons.items[bsp.nodes.items[at].polygon];
    bsp.stats.tests += 1;
    switch (try bsp.split(gpa, splitter, item.polygon)) {
        .coplanar => bsp.insertCoplanar(at, item.polygon),
        .front => try bsp.pending.append(gpa, .{ .polygon = item.polygon, .parent = at, .side = .front }),
        .back => try bsp.pending.append(gpa, .{ .polygon = item.polygon, .parent = at, .side = .back }),
        .split => |halves| {
            bsp.stats.splits += 1;
            try bsp.pending.append(gpa, .{ .polygon = halves.front, .parent = at, .side = .front });
            try bsp.pending.append(gpa, .{ .polygon = halves.back, .parent = at, .side = .back });
        },
    }
}

/// Puts a piece at the end of its node's list. A piece that arrives out of
/// paint order marks the list for `walk` to sort, once.
fn insertCoplanar(bsp: *Bsp, at: u32, polygon: u32) void {
    const node = &bsp.nodes.items[at];
    const polygons = bsp.polygons.items;
    if (polygons[polygon].paint < polygons[node.tail].paint) node.is_sorted = false;
    polygons[polygon].next = none;
    polygons[node.tail].next = polygon;
    node.tail = polygon;
}

/// Sorts the list of a node by paint order. `std.mem.sort` sorts in place,
/// so this allocates only while `scratch` grows.
fn sortCoplanar(bsp: *Bsp, gpa: Allocator, at: u32) Allocator.Error!void {
    const node = &bsp.nodes.items[at];
    const polygons = bsp.polygons.items;
    bsp.scratch.clearRetainingCapacity();
    var polygon = node.head;
    while (polygon != none) : (polygon = polygons[polygon].next) try bsp.scratch.append(gpa, polygon);
    std.mem.sort(u32, bsp.scratch.items, polygons, isEarlier);
    const sorted = bsp.scratch.items;
    for (sorted[0 .. sorted.len - 1], sorted[1..]) |a, b| polygons[a].next = b;
    polygons[sorted[sorted.len - 1]].next = none;
    node.head = sorted[0];
    node.tail = sorted[sorted.len - 1];
    node.is_sorted = true;
}

fn isEarlier(all: []const Polygon, a: u32, b: u32) bool {
    return all[a].paint < all[b].paint;
}

/// Where a piece lies against a plane: on it, wholly in front of it, wholly
/// behind it, or across it.
pub const Side = enum(u2) { coplanar = 0, front = 1, back = 2, spanning = 3 };

/// Where `piece` lies against the plane of `splitter`, within `epsilon`.
pub fn sideOf(bsp: *const Bsp, splitter: Polygon, piece: Polygon) Side {
    var sides: u2 = 0;
    for (bsp.vertices.items[piece.first..][0..piece.len]) |v| {
        const t = splitter.normal.innerProd(v) - splitter.w;
        const side: Side = if (t < -epsilon) .back else if (t > epsilon) .front else .coplanar;
        sides |= @backingInt(side);
    }
    return @fromBackingInt(sides);
}

pub const Sorted = union(enum) {
    coplanar,
    front,
    back,
    split: struct { front: u32, back: u32 },
};

/// Where `polygon` lies against the plane of `splitter`, cutting it in two
/// across it. The halves go at the end of `polygons`, and `polygon` stays.
pub fn split(bsp: *Bsp, gpa: Allocator, splitter: Polygon, polygon: u32) Allocator.Error!Sorted {
    const piece = bsp.polygons.items[polygon];
    if (piece.len > max_corners) return .front;
    var distances: [max_corners]f32 = undefined;
    var sides: u2 = 0;
    for (bsp.vertices.items[piece.first..][0..piece.len], distances[0..piece.len]) |v, *d| {
        const t = splitter.normal.innerProd(v) - splitter.w;
        d.* = if (@abs(t) <= epsilon) 0 else t;
        const side: Side = if (t < -epsilon) .back else if (t > epsilon) .front else .coplanar;
        sides |= @backingInt(side);
    }
    switch (@as(Side, @fromBackingInt(sides))) {
        .coplanar => return .coplanar,
        .front => return .front,
        .back => return .back,
        .spanning => {},
    }

    // Both halves get the cut's two corners, so neither has more than one
    // corner over what the piece had.
    try bsp.vertices.ensureUnusedCapacity(gpa, 2 * (piece.len + 1));
    try bsp.half_planes.ensureUnusedCapacity(gpa, 2 * (piece.half_plane_len + 1));
    try bsp.polygons.ensureUnusedCapacity(gpa, 2);
    const vertices = bsp.vertices.items;
    const front_first: u32 = @intCast(bsp.vertices.items.len);
    for (0..piece.len) |i| {
        const j = (i + 1) % piece.len;
        const v = vertices[piece.first + i];
        if (distances[i] >= 0) bsp.vertices.appendAssumeCapacity(v);
        if ((distances[i] > 0 and distances[j] < 0) or (distances[i] < 0 and distances[j] > 0)) {
            bsp.vertices.appendAssumeCapacity(cut(v, vertices[piece.first + j], distances[i], distances[j]));
        }
    }
    const back_first: u32 = @intCast(bsp.vertices.items.len);
    for (0..piece.len) |i| {
        const j = (i + 1) % piece.len;
        const v = vertices[piece.first + i];
        if (distances[i] <= 0) bsp.vertices.appendAssumeCapacity(v);
        if ((distances[i] > 0 and distances[j] < 0) or (distances[i] < 0 and distances[j] > 0)) {
            bsp.vertices.appendAssumeCapacity(cut(v, vertices[piece.first + j], distances[i], distances[j]));
        }
    }
    const end: u32 = @intCast(bsp.vertices.items.len);

    // The splitter's plane in the coordinates of the piece's plane. For a
    // point there, the matrix gives clip coordinates whose w is positive, so
    // the sign of the plane's equation in clip space is its sign on screen.
    const m = bsp.matrices.items[piece.plane];
    const n = splitter.normal;
    const line: HalfPlane = .{
        .a = n.x * m.r0.x + n.y * m.r1.x + n.z * m.r2.x - splitter.w * m.r3.x,
        .b = n.x * m.r0.y + n.y * m.r1.y + n.z * m.r2.y - splitter.w * m.r3.y,
        .c = n.x * m.r0.w + n.y * m.r1.w + n.z * m.r2.w - splitter.w * m.r3.w,
    };
    const front_half: u32 = @intCast(bsp.half_planes.items.len);
    bsp.half_planes.appendSliceAssumeCapacity(bsp.half_planes.items[piece.first_half_plane..][0..piece.half_plane_len]);
    bsp.half_planes.appendAssumeCapacity(line);
    const back_half: u32 = @intCast(bsp.half_planes.items.len);
    bsp.half_planes.appendSliceAssumeCapacity(bsp.half_planes.items[piece.first_half_plane..][0..piece.half_plane_len]);
    bsp.half_planes.appendAssumeCapacity(.{ .a = -line.a, .b = -line.b, .c = -line.c });

    const front: u32 = @intCast(bsp.polygons.items.len);
    var half = piece;
    half.next = none;
    half.first = front_first;
    half.len = back_first - front_first;
    half.first_half_plane = front_half;
    half.half_plane_len = piece.half_plane_len + 1;
    bsp.polygons.appendAssumeCapacity(half);
    half.first = back_first;
    half.len = end - back_first;
    half.first_half_plane = back_half;
    bsp.polygons.appendAssumeCapacity(half);
    return .{ .split = .{ .front = front, .back = front + 1 } };
}

/// The point between `a` and `b` where the distance to the plane, `da` at
/// `a` and `db` at `b`, is zero.
fn cut(a: Vec3, b: Vec3, da: f32, db: f32) Vec3 {
    return a.plus(b.minus(a).scaled(da / (da - db)));
}

/// Fills `order` with the pieces back to front: at each node, the side the
/// viewer is not on, then the node's own pieces in paint order, then the
/// side the viewer is on.
pub fn walk(bsp: *Bsp, gpa: Allocator) Allocator.Error!void {
    bsp.order.clearRetainingCapacity();
    if (bsp.root == none) return;
    try bsp.order.ensureTotalCapacity(gpa, bsp.polygons.items.len);
    try bsp.stack.append(gpa, .{ .node = bsp.root, .step = .first });
    while (bsp.stack.items.len > 0) {
        bsp.stats.depth = @max(bsp.stats.depth, @as(u32, @intCast(bsp.stack.items.len)));
        const visit = &bsp.stack.items[bsp.stack.items.len - 1];
        const node = bsp.nodes.items[visit.node];
        const is_viewer_in_front = !bsp.polygons.items[node.polygon].isBackFacing();
        const nearer = if (is_viewer_in_front) node.front else node.back;
        const farther = if (is_viewer_in_front) node.back else node.front;
        switch (visit.step) {
            .first => {
                visit.step = .middle;
                if (farther != none) try bsp.stack.append(gpa, .{ .node = farther, .step = .first });
            },
            .middle => {
                visit.step = .last;
                if (!node.is_sorted) try bsp.sortCoplanar(gpa, visit.node);
                var polygon = bsp.nodes.items[visit.node].head;
                while (polygon != none) : (polygon = bsp.polygons.items[polygon].next) {
                    bsp.order.appendAssumeCapacity(polygon);
                }
                if (nearer != none) try bsp.stack.append(gpa, .{ .node = nearer, .step = .first });
            },
            .last => _ = bsp.stack.pop(),
        }
    }
}

/// The corners of a polygon, after the divide.
pub fn cornersOf(bsp: *const Bsp, polygon: Polygon) []const Vec3 {
    return bsp.vertices.items[polygon.first..][0..polygon.len];
}

/// The half-planes that cut a polygon from its plane.
pub fn halfPlanesOf(bsp: *const Bsp, polygon: Polygon) []const HalfPlane {
    return bsp.half_planes.items[polygon.first_half_plane..][0..polygon.half_plane_len];
}

const testing = std.testing;
const square: Rect = .{ .x = -100, .y = -100, .w = 200, .h = 200 };

test "two planes that cross are split once and drawn back to front" {
    const gpa = testing.allocator;
    var bsp: Bsp = .empty;
    defer bsp.deinit(gpa);
    const view = Mat4.translation(.{ .x = 400, .y = 300, .z = 0 }).times(Mat4.perspective(800));
    // Two squares through the origin, turned 40 degrees each way about y.
    _ = try bsp.addPlane(gpa, view.times(Mat4.rotationY(0.7)), square, 0);
    _ = try bsp.addPlane(gpa, view.times(Mat4.rotationY(-0.7)), square, 1);
    try bsp.build(gpa, null);
    try bsp.walk(gpa);
    try testing.expectEqual(1, bsp.stats.splits);
    try testing.expectEqual(3, bsp.order.items.len);
    // Each half of the split plane keeps one half-plane, and the two are
    // opposite.
    var halves: u32 = 0;
    for (bsp.order.items) |index| {
        if (bsp.polygons.items[index].half_plane_len == 1) halves += 1;
    }
    try testing.expectEqual(2, halves);
    // Back to front: here, the first piece drawn lies wholly behind the
    // last.
    const first = bsp.polygons.items[bsp.order.items[0]];
    const last = bsp.polygons.items[bsp.order.items[2]];
    var far: f32 = -std.math.inf(f32);
    for (bsp.cornersOf(first)) |v| far = @max(far, v.z);
    var near: f32 = std.math.inf(f32);
    for (bsp.cornersOf(last)) |v| near = @min(near, v.z);
    try testing.expect(far <= near + epsilon);
}

test "coplanar planes keep paint order whichever order they arrive in" {
    const gpa = testing.allocator;
    var bsp: Bsp = .empty;
    defer bsp.deinit(gpa);
    const view = Mat4.translation(.{ .x = 400, .y = 300, .z = 0 }).times(Mat4.perspective(800));
    _ = try bsp.addPlane(gpa, view, .{ .w = 50, .h = 50 }, 2);
    _ = try bsp.addPlane(gpa, view, .{ .x = 10, .y = 10, .w = 50, .h = 50 }, 0);
    _ = try bsp.addPlane(gpa, view, .{ .x = 20, .y = 20, .w = 50, .h = 50 }, 1);
    try bsp.build(gpa, null);
    try bsp.walk(gpa);
    try testing.expectEqual(0, bsp.stats.splits);
    var paints: [3]u32 = undefined;
    for (&paints, bsp.order.items) |*paint, index| paint.* = bsp.polygons.items[index].paint;
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, &paints);
}

test "a plane that reaches behind the viewer is cut where w is small" {
    const gpa = testing.allocator;
    var bsp: Bsp = .empty;
    defer bsp.deinit(gpa);
    const view = Mat4.perspective(500).times(Mat4.rotationX(1.4));
    _ = try bsp.addPlane(gpa, view, .{ .x = -100, .y = -1000, .w = 200, .h = 2000 }, 0);
    try testing.expectEqual(1, bsp.polygons.items.len);
    try testing.expectEqual(4, bsp.polygons.items[0].len);
    for (bsp.cornersOf(bsp.polygons.items[0])) |v| try testing.expect(std.math.isFinite(v.x));
}
