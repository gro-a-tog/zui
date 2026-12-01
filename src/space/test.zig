//! Tests of CSS's shared 3D space through the whole frame: elements that
//! declare planes in a body, paint, the sort, and the software renderer's
//! pictures, read pixel by pixel against the planes' depths.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const software = @import("../software/root.zig");
const space = @import("../space.zig");
const TestBackend = @import("../testing.zig").Backend;
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const WindowOf = @import("../Window.zig").Window;
const Color = geometry.Color;
const Mat4 = space.Mat4;

/// A window that the software renderer draws.
const DrawnWindow = WindowOf(struct {
    pub const Platform = TestBackend.Platform;
    pub const Renderer = software.Renderer;
    pub const Text = TestBackend.Text;
});

const paper: Color = .rgb(0xffffff);
const faces = [_]Color{ .rgb(0xd9534f), .rgb(0x5cb85c), .rgb(0x428bca), .rgb(0xf0ad4e), .rgb(0x9b59b6), .rgb(0x1abc9c) };

/// Two panels that pass through each other, each turned 43 degrees about
/// its vertical middle, inside a stage turned by `turn`, seen through a
/// perspective of 600 pixels.
const Crossing = struct {
    pub const Props = struct { turn: *const f32 };

    pub fn render(_: *Crossing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 600 });
        defer ui.close(page);
        const stage = ui.open(.{
            .width = .{ .fixed = 200 },
            .height = .{ .fixed = 140 },
            .transform_style = .preserve_3d,
            .transform = Mat4.rotationX(-0.3).times(.rotationY(props.turn.*)),
        });
        defer ui.close(stage);
        // The second panel is laid out under the first, and its transform
        // moves it up onto the first.
        ui.close(ui.open(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 140 }, .background = faces[0], .transform = .rotationY(0.75) }));
        ui.close(ui.open(.{
            .width = .{ .fixed = 200 },
            .height = .{ .fixed = 140 },
            .background = faces[2],
            .transform = Mat4.translation(.{ .x = 0, .y = -140, .z = 0 }).times(.rotationY(-0.75)),
        }));
    }
};

/// A cube of six panels 120 pixels wide, turned by `turn` about two axes,
/// seen through a perspective of 500 pixels.
const Cube = struct {
    pub const Props = struct { turn: *const f32 };

    pub fn render(_: *Cube, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 500 });
        defer ui.close(page);
        const turn = props.turn.*;
        const cube = ui.open(.{
            .width = .{ .fixed = 120 },
            .height = .{ .fixed = 120 },
            .transform_style = .preserve_3d,
            .transform = Mat4.rotationX(-0.45 + 0.5 * @sin(turn)).times(.rotationY(turn)),
        });
        defer ui.close(cube);
        const sides = [6]Mat4{
            .identity,
            .rotationY(std.math.pi),
            .rotationY(std.math.pi / 2.0),
            .rotationY(-std.math.pi / 2.0),
            .rotationX(std.math.pi / 2.0),
            .rotationX(-std.math.pi / 2.0),
        };
        // Each face is laid out under the one before, and its transform
        // brings it back to the cube's middle and out to its side.
        for (sides, faces, 0..) |side, face, i| {
            const up: f32 = @floatFromInt(i * 120);
            ui.close(ui.open(.{
                .width = .{ .fixed = 120 },
                .height = .{ .fixed = 120 },
                .background = face,
                .transform = Mat4.translation(.{ .x = 0, .y = -up, .z = 0 }).times(side).times(.translation(.{ .x = 0, .y = 0, .z = 60 })),
            }));
        }
    }
};

/// The color of the pixel at `x`, `y` of the renderer's image.
fn pixelAt(renderer: *const software.Renderer, x: usize, y: usize) Color {
    const bytes = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

/// What `expectNearestShows` found.
const Shown = struct {
    /// Pixels that one plane alone covers, or where the nearest plane is
    /// nearer than the next by more than a pixel of depth, by plane.
    nearest: [6]u32 = @splat(0),
    wrong: u32 = 0,
};

/// Reads every pixel whose center lies well inside one or more planes of
/// the root view's context, at least `margin` units from each one's edge,
/// and checks that it shows the nearest of them, in its plane's color.
/// Pixels where two planes lie within a pixel of depth of each other are
/// passed over, since either may show there.
fn expectNearestShows(window: *DrawnWindow, colors: []const Color, margin: f32) !Shown {
    const drawn = &window.core.scene;
    const index = window.core.views.items(.segment)[0];
    const spatial = &drawn.spatial.items[index];
    var shown: Shown = .{};
    const size = window.renderer.size;
    for (0..size[1]) |y| {
        for (0..size[0]) |x| {
            const center = [2]f32{ @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5 };
            var best: ?usize = null;
            var best_depth: f32 = -std.math.inf(f32);
            var second_depth: f32 = -std.math.inf(f32);
            var is_near_edge = false;
            var face: usize = 0;
            for (spatial.planes.items) |plane| {
                if (plane.role != .participant) continue;
                defer face += 1;
                const map: space.Homography = .of(plane.placed);
                const local = map.inverse().apply(center[0], center[1]);
                if (!(local[2] > 0)) continue;
                const p = [2]f32{ local[0] / local[2], local[1] / local[2] };
                const r = plane.outline;
                const inside = p[0] >= r.x and p[1] >= r.y and p[0] <= r.x + r.w and p[1] <= r.y + r.h;
                const well_inside = p[0] >= r.x + margin and p[1] >= r.y + margin and p[0] <= r.x + r.w - margin and p[1] <= r.y + r.h - margin;
                const well_outside = p[0] < r.x - margin or p[1] < r.y - margin or p[0] > r.x + r.w + margin or p[1] > r.y + r.h + margin;
                if (!well_inside and !well_outside) is_near_edge = true;
                if (!inside) continue;
                const at = plane.placed.timesVec4(.{ .x = p[0], .y = p[1], .z = 0, .w = 1 });
                const depth = at.z / at.w;
                if (depth > best_depth) {
                    second_depth = best_depth;
                    best_depth = depth;
                    best = face;
                } else if (depth > second_depth) second_depth = depth;
            }
            // Near an edge, a pixel is smoothed and shows some of what is
            // under it.
            if (is_near_edge) continue;
            const nearest = best orelse continue;
            if (best_depth - second_depth < 1) continue;
            shown.nearest[nearest] += 1;
            if (!std.meta.eql(pixelAt(&window.renderer, x, y), colors[nearest])) shown.wrong += 1;
        }
    }
    return shown;
}

test "two panels that cross are split, and each half of the split panel shows on its side of the other" {
    var turn: f32 = 0.25;
    var window: DrawnWindow = try .init(testing.allocator, testing.io, Crossing, .{ .turn = &turn }, .{ .size = .{ .w = 320, .h = 240 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    const spatial = &drawn.spatial.items[window.core.views.items(.segment)[0]];
    // The stage draws nothing of its own, and one panel is cut in two.
    try testing.expectEqual(1, spatial.contexts.items.len);
    try testing.expectEqual(3, spatial.pieces.items.len);
    const shown = try expectNearestShows(&window, &.{ faces[0], faces[2] }, 4);
    try testing.expectEqual(0, shown.wrong);
    // Each panel is nearest over a good part of where they overlap, so the
    // split panel shows on both sides of the other.
    try testing.expect(shown.nearest[0] > 2000);
    try testing.expect(shown.nearest[1] > 2000);
}

test "a cube's nearest faces hide the faces behind them" {
    var turn: f32 = 4;
    var window: DrawnWindow = try .init(testing.allocator, testing.io, Cube, .{ .turn = &turn }, .{ .size = .{ .w = 320, .h = 240 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const spatial = &window.core.scene.spatial.items[window.core.views.items(.segment)[0]];
    try testing.expectEqual(6, spatial.pieces.items.len);
    const shown = try expectNearestShows(&window, &faces, 3);
    try testing.expectEqual(0, shown.wrong);
    // Three faces turn toward the viewer, and each shows.
    var showing: u32 = 0;
    for (shown.nearest) |count| showing += @intFromBool(count > 500);
    try testing.expectEqual(3, showing);
}

test "a plane that moves runs no body, lays nothing out and paints nothing, and draws where it moved" {
    var turn: f32 = 0.6;
    var window: DrawnWindow = try .init(testing.allocator, testing.io, Cube, .{ .turn = &turn }, .{ .size = .{ .w = 320, .h = 240 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const index = core.views.items(.segment)[0];
    const tape = core.tapeOf(0);
    const root = for (tape.declaredTransforms()) |declared| {
        if (declared.role == .root) break declared.plane;
    } else unreachable;
    const before = try testing.allocator.dupe(u8, window.renderer.pixels());
    defer testing.allocator.free(before);
    const generation = core.scene.segments.items[index].generation;

    // What an animation of the cube's transform does each frame.
    try core.movePlane(0, root, Mat4.rotationX(0.2).times(.rotationY(1.4)));
    try window.frame();
    try testing.expectEqual(0, core.stats.views_rendered);
    try testing.expectEqual(0, core.stats.layouts);
    try testing.expectEqual(0, core.stats.segments_painted);
    // No record changed for a renderer to upload.
    try testing.expectEqual(generation, core.scene.segments.items[index].generation);
    try testing.expect(!std.mem.eql(u8, before, window.renderer.pixels()));
    const shown = try expectNearestShows(&window, &faces, 3);
    try testing.expectEqual(0, shown.wrong);
}

test "a warm frame with a turning cube allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var turn: f32 = 0;
    var window: DrawnWindow = try .init(failing.allocator(), testing.io, Cube, .{ .turn = &turn }, .{ .size = .{ .w = 200, .h = 160 }, .background = paper });
    defer window.deinit();
    const steps = 24;
    // A turn to warm up, which meets every shape the turn meets again.
    for (0..steps) |step| {
        turn = std.math.tau * @as(f32, @floatFromInt(step)) / steps;
        window.invalidate();
        try window.frame();
    }
    for (0..steps) |step| {
        const before = failing;
        turn = std.math.tau * @as(f32, @floatFromInt(step)) / steps;
        window.invalidate();
        try window.frame();
        // And a move of the cube with no body, as an animation makes.
        try window.core.movePlane(0, 0, Mat4.rotationX(turn).times(.rotationY(2 * turn)));
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}

/// A row of two cards in 3D, and after them a scroll container of rows.
const Gallery = struct {
    pub const Props = struct {};

    pub fn render(_: *Gallery, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .perspective = 400 });
        defer ui.close(page);
        {
            const stage = ui.open(.{ .direction = .row, .gap = 10, .transform_style = .preserve_3d, .transform = .rotationY(0.3) });
            defer ui.close(stage);
            for (0..2) |i| ui.close(ui.open(.{ .id = .index(i), .width = .{ .fixed = 40 }, .height = .{ .fixed = 30 }, .background = faces[i], .transform = .rotationX(0.4) }));
        }
        const list = ui.scroll(.{ .id = .named("list"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 } });
        defer ui.close(list);
        for (0..6) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 }, .background = faces[i] }));
    }
};

test "a scroll moves the clip it names in a view that draws a 3D context first" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Gallery, .{}, .{ .size = .{ .w = 200, .h = 120 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const index = core.views.items(.segment)[0];
    const tape = core.tapeOf(0);
    try testing.expectEqual(1, tape.clips.items.len);
    const first_row = core.scene.segments.items[index].clips.items[0].first;
    const records = try window.renderer.placed(testing.allocator);
    defer testing.allocator.free(records);

    try testing.expect(core.scrollTo(0, 0, .{ .y = 15 }));
    try window.frame();
    try testing.expectEqual(0, core.stats.views_rendered);
    const moved = try window.renderer.placed(testing.allocator);
    defer testing.allocator.free(moved);
    // The rows moved up by the scroll, and the cards stayed.
    var rows: u32 = 0;
    for (records, moved) |was, now| {
        if (now.record.contextIndex() != null) {
            try testing.expectEqual(was.record.rect, now.record.rect);
            continue;
        }
        if (now.record.rect.h == 20) {
            try testing.expectEqual(was.record.rect.y - 15, now.record.rect.y);
            rows += 1;
        }
    }
    try testing.expectEqual(6, rows);
    try testing.expect(first_row < core.scene.segments.items[index].records.items.len);
}

test "a frame with no 3D context keeps nothing for one" {
    const Flat = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = faces[0], .perspective = 300 }));
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Flat, .{}, .{ .size = .{ .w = 40, .h = 40 } });
    defer window.deinit();
    try window.frame();
    // An element that only sets a perspective has no plane, and the
    // segment holds no context record.
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(1, records.len);
    try testing.expectEqual(null, records[0].contextIndex());
    try testing.expectEqual(0, window.core.scene.spatial.items[window.core.views.items(.segment)[0]].contexts.items.len);
}

/// A card that faces the viewer or is turned over, with a face of its own
/// color on each side, each hiding its back. The back face is declared
/// before the front, so that paint order alone would draw the front over
/// it on either side.
const TwoFaced = struct {
    pub const Props = struct { flipped: *const bool };

    pub fn render(_: *TwoFaced, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 500 });
        defer ui.close(page);
        const card = ui.open(.{
            .width = .{ .fixed = 160 },
            .height = .{ .fixed = 100 },
            .transform_style = .preserve_3d,
            .transform = if (props.flipped.*) Mat4.rotationX(0.2).times(.rotationY(std.math.pi - 0.3)) else .rotationY(0.3),
        });
        defer ui.close(card);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 100 }, .background = faces[2], .backface_visibility = .hidden, .transform = .rotationY(std.math.pi) }));
        // Laid out under the back face, and moved up onto it, with no turn.
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 100 }, .background = faces[0], .backface_visibility = .hidden, .transform = .translation(.{ .x = 0, .y = -100, .z = 0 }) }));
    }
};

/// How many pixels of the renderer's image have each of `colors`.
fn countColors(renderer: *const software.Renderer, comptime n: usize, colors: [n]Color) [n]u32 {
    var counts: [n]u32 = @splat(0);
    for (0..renderer.size[1]) |y| {
        for (0..renderer.size[0]) |x| {
            const pixel = pixelAt(renderer, x, y);
            for (colors, &counts) |color, *count| {
                if (std.meta.eql(pixel, color)) count.* += 1;
            }
        }
    }
    return counts;
}

test "a card turned over shows its back face and no pixel of its front" {
    var flipped = true;
    var window: DrawnWindow = try .init(testing.allocator, testing.io, TwoFaced, .{ .flipped = &flipped }, .{ .size = .{ .w = 320, .h = 240 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const turned = countColors(&window.renderer, 2, .{ faces[0], faces[2] });
    try testing.expectEqual(0, turned[0]);
    try testing.expect(turned[1] > 8000);
    // Facing the viewer, the front shows and the back does not.
    flipped = false;
    window.invalidate();
    try window.frame();
    const facing = countColors(&window.renderer, 2, .{ faces[0], faces[2] });
    try testing.expect(facing[0] > 8000);
    try testing.expectEqual(0, facing[1]);
}
