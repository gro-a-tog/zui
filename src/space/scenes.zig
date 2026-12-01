//! The five 3D rendering contexts of the probe in `.audit/probes/css-3d/`,
//! and its check of a sort against a depth buffer, run over each of them as
//! a test: a cube of six panels, a carousel of 50 cards, a wall of 1,000
//! tiles that each turn on their own, the same wall with tiles wide enough
//! to pass through their neighbors, and the wall turning flat as one.
//!
//! The scenes are `scenes.zig` of the probe, and `expectNoWrongPixel` is its
//! `check.zig`: at sixteen times of a scene's turn, it finds for every pixel
//! the nearest plane under its center and the plane that the sort's order
//! draws there last, and a pixel where the last drawn lies behind the
//! nearest by more than half a pixel of depth is wrong.
//!
//! Each is laid out as CSS would lay it out, in CSS pixels, with
//! `perspective: 1000px` on the element around the context and the
//! perspective's origin at the middle of a 1280 by 800 viewport. A plane is
//! a rectangle centered on its element's transform origin, so its matrix is
//! the accumulated 3D transformation matrix of css-transforms-2 with the
//! origin already folded in.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Rect = @import("../geometry.zig").Rect;
const space = @import("../space.zig");
const Bsp = space.Bsp;
const Mat4 = space.Mat4;
const Order = space.Order;
const Overlap = space.Overlap;

pub const viewport = [2]f32{ 1280, 800 };

pub const Scene = enum {
    cube,
    carousel,
    wall,
    crossing_wall,
    flat_wall,

    pub const all = [_]Scene{ .cube, .carousel, .wall, .crossing_wall, .flat_wall };

    /// The number of planes.
    pub fn count(scene: Scene) u32 {
        return switch (scene) {
            .cube => 6,
            .carousel => carousel_cards,
            .wall, .crossing_wall, .flat_wall => wall_columns * wall_rows,
        };
    }

    /// The rectangle of every plane in its own coordinates.
    pub fn rect(scene: Scene) Rect {
        return switch (scene) {
            .cube => .{ .x = -cube_half, .y = -cube_half, .w = 2 * cube_half, .h = 2 * cube_half },
            .carousel => .{ .x = -card_size[0] / 2, .y = -card_size[1] / 2, .w = card_size[0], .h = card_size[1] },
            .wall, .flat_wall => .{ .x = -tile_half, .y = -tile_half, .w = 2 * tile_half, .h = 2 * tile_half },
            .crossing_wall => .{ .x = -wide_half, .y = -tile_half, .w = 2 * wide_half, .h = 2 * tile_half },
        };
    }

    /// Writes the matrix of each plane at time `t` into `matrices`, which
    /// holds `count()` of them. A matrix takes a point of the plane, with
    /// z = 0, to clip space, where dividing by w gives device pixels.
    pub fn fill(scene: Scene, t: f32, matrices: []Mat4) void {
        std.debug.assert(matrices.len == scene.count());
        const screen = Mat4.translation(.{ .x = viewport[0] / 2, .y = viewport[1] / 2, .z = 0 }).times(Mat4.perspective(1000));
        const turn = std.math.tau * t;
        switch (scene) {
            .cube => {
                const context = screen.times(Mat4.rotationX(turn)).times(Mat4.rotationY(2 * turn));
                const out = Mat4.translation(.{ .x = 0, .y = 0, .z = cube_half });
                const faces = [6]Mat4{
                    out,
                    Mat4.rotationY(std.math.pi).times(out),
                    Mat4.rotationY(std.math.pi / 2.0).times(out),
                    Mat4.rotationY(-std.math.pi / 2.0).times(out),
                    Mat4.rotationX(std.math.pi / 2.0).times(out),
                    Mat4.rotationX(-std.math.pi / 2.0).times(out),
                };
                for (matrices, faces) |*m, face| m.* = context.times(face);
            },
            .carousel => {
                const radius = carousel_cards * (card_size[0] + card_gap) / std.math.tau;
                const context = screen.times(Mat4.translation(.{ .x = 0, .y = 0, .z = -radius }))
                    .times(Mat4.rotationX(-0.2)).times(Mat4.rotationY(turn));
                const out = Mat4.translation(.{ .x = 0, .y = 0, .z = radius });
                for (matrices, 0..) |*m, i| {
                    const angle = std.math.tau * @as(f32, @floatFromInt(i)) / carousel_cards;
                    m.* = context.times(Mat4.rotationY(angle)).times(out);
                }
            },
            .wall, .crossing_wall, .flat_wall => {
                const sway: f32 = if (scene == .flat_wall) 0.6 * @sin(turn) else 0;
                const context = screen.times(Mat4.translation(.{ .x = 0, .y = 0, .z = -500 }))
                    .times(Mat4.rotationY(sway)).times(Mat4.rotationX(0.35));
                for (matrices, 0..) |*m, i| {
                    const column: f32 = @floatFromInt(i % wall_columns);
                    const row: f32 = @floatFromInt(i / wall_columns);
                    const middle = Mat4.translation(.{
                        .x = (column - @as(f32, wall_columns - 1) / 2) * 2 * tile_half,
                        .y = (row - @as(f32, wall_rows - 1) / 2) * 2 * tile_half,
                        .z = 0,
                    });
                    const swing: f32 = if (scene == .flat_wall) 0 else 0.9 * @sin(turn + 0.35 * column + 0.25 * row);
                    m.* = context.times(middle).times(Mat4.rotationY(swing));
                }
            },
        }
    }
};

const cube_half = 150;
const carousel_cards = 50;
const card_size = [2]f32{ 120, 180 };
const card_gap = 10;
/// Tiles touch at rest. A tile that turns grows narrower on screen, so
/// neighbors that turn by different angles part and never meet.
const tile_half = 20;
/// Tiles of the crossing wall reach 8 pixels past each neighbor's edge,
/// so two neighbors that turn by different angles pass through each other.
const wide_half = 28;
const wall_columns = 40;
const wall_rows = 25;

/// How much nearer the nearest plane may be than the one drawn, in depth
/// after the divide, before a pixel counts as wrong. Where two planes meet
/// or share an edge their depths agree, and either may show.
const tolerance = 0.5;

const width: usize = @trunc(viewport[0]);
const height: usize = @trunc(viewport[1]);

/// What `expectNoWrongPixel` found over the times it checked.
const Tally = struct {
    covered: u64 = 0,
    wrong: u64 = 0,
};

/// Sorts `scene` at `times` times of its turn with `method`, or with the
/// sort `Order` chooses when it is null, and counts the pixels the order
/// draws wrong against a depth buffer.
fn check(gpa: Allocator, scene: Scene, method: ?Order.Method, times: u32) !Tally {
    const drawn = try gpa.alloc(u32, width * height);
    defer gpa.free(drawn);
    const nearest = try gpa.alloc(f32, width * height);
    defer gpa.free(nearest);
    const matrices = try gpa.alloc(Mat4, scene.count());
    defer gpa.free(matrices);
    var order: Order = .empty;
    defer order.deinit(gpa);

    var tally: Tally = .{};
    for (0..times) |step| {
        scene.fill(@as(f32, @floatFromInt(step)) / @as(f32, @floatFromInt(times)), matrices);
        order.clearRetainingCapacity();
        for (matrices, 0..) |m, i| _ = try order.addPlane(gpa, m, scene.rect(), @intCast(i));
        try order.sortBy(gpa, method orelse order.choose());
        @memset(drawn, Bsp.none);
        @memset(nearest, -std.math.inf(f32));
        for (order.pieces) |index| paint(&order.bsp, index, drawn, nearest);
        for (drawn, nearest, 0..) |piece, depth, pixel| {
            if (piece == Bsp.none) continue;
            tally.covered += 1;
            if (depth - Overlap.depthAt(order.bsp.polygons.items[piece], centerOf(pixel)) > tolerance) tally.wrong += 1;
        }
    }
    return tally;
}

fn centerOf(pixel: usize) [2]f32 {
    return .{ @as(f32, @floatFromInt(pixel % width)) + 0.5, @as(f32, @floatFromInt(pixel / width)) + 0.5 };
}

/// Marks the piece as drawn over every pixel whose center it covers, and
/// keeps the nearest depth seen at each.
fn paint(bsp: *const Bsp, index: u32, drawn: []u32, nearest: []f32) void {
    const polygon = bsp.polygons.items[index];
    if (@abs(polygon.normal.z) < 1e-6) return;
    const corners = bsp.cornersOf(polygon);
    var left: f32 = std.math.inf(f32);
    var top: f32 = std.math.inf(f32);
    var right: f32 = -std.math.inf(f32);
    var bottom: f32 = -std.math.inf(f32);
    for (corners) |v| {
        left = @min(left, v.x);
        top = @min(top, v.y);
        right = @max(right, v.x);
        bottom = @max(bottom, v.y);
    }
    const turn: f32 = if (polygon.normal.z > 0) 1 else -1;
    const x0: usize = @trunc(std.math.clamp(@floor(left), 0, viewport[0]));
    const x1: usize = @trunc(std.math.clamp(@ceil(right), 0, viewport[0]));
    const y0: usize = @trunc(std.math.clamp(@floor(top), 0, viewport[1]));
    const y1: usize = @trunc(std.math.clamp(@ceil(bottom), 0, viewport[1]));
    for (y0..y1) |y| {
        for (x0..x1) |x| {
            const pixel = y * width + x;
            const center = centerOf(pixel);
            const is_inside = for (corners, 0..) |p, i| {
                const q = corners[(i + 1) % corners.len];
                const side = (q.x - p.x) * (center[1] - p.y) - (q.y - p.y) * (center[0] - p.x);
                if (turn * side < 0) break false;
            } else true;
            if (!is_inside) continue;
            drawn[pixel] = index;
            nearest[pixel] = @max(nearest[pixel], Overlap.depthAt(polygon, center));
        }
    }
}

test "every plane of every scene stays in front of the viewer" {
    var matrices: [wall_columns * wall_rows]Mat4 = undefined;
    for (Scene.all) |scene| {
        const n = scene.count();
        const r = scene.rect();
        for (0..8) |step| {
            scene.fill(@as(f32, @floatFromInt(step)) / 8, matrices[0..n]);
            for (matrices[0..n]) |m| {
                const corner = m.timesVec4(.{ .x = r.x, .y = r.y, .z = 0, .w = 1 });
                try std.testing.expect(corner.w > 0.2);
            }
        }
    }
}

test "the order the scene's sort chooses draws no pixel of the five scenes wrong" {
    for (Scene.all) |scene| {
        const tally = try check(std.testing.allocator, scene, null, 16);
        try std.testing.expect(tally.covered > 0);
        try std.testing.expectEqual(0, tally.wrong);
    }
}

test "the tree and the pairwise sort each draw no pixel of the five scenes wrong" {
    for (Scene.all) |scene| {
        for ([_]Order.Method{ .tree, .pairwise }) |method| {
            const tally = try check(std.testing.allocator, scene, method, 4);
            try std.testing.expect(tally.covered > 0);
            try std.testing.expectEqual(0, tally.wrong);
        }
    }
}

test "the sorts split the crossing wall where the wall that does not cross is left whole" {
    const gpa = std.testing.allocator;
    var order: Order = .empty;
    defer order.deinit(gpa);
    const matrices = try gpa.alloc(Mat4, Scene.wall.count());
    defer gpa.free(matrices);
    for ([_]Scene{ .wall, .crossing_wall }) |scene| {
        scene.fill(0.3, matrices);
        order.clearRetainingCapacity();
        for (matrices, 0..) |m, i| _ = try order.addPlane(gpa, m, scene.rect(), @intCast(i));
        try order.sort(gpa);
        try std.testing.expectEqual(.pairwise, order.method);
        switch (scene) {
            .wall => try std.testing.expect(order.splits() <= 4),
            else => try std.testing.expect(order.splits() > 0),
        }
        try std.testing.expectEqual(scene.count() + order.splits(), order.pieces.len);
    }
}
