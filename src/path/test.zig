//! Tests of paths through the whole frame on the testing backend: a body
//! that declares paths, layout, paint, the cache of rasters, and the atlas.
//! The testing stack covers every raster in full, so these read where the
//! records go and how often a path is rasterized. What a raster covers is
//! FreeType's, and `src/backend/freetype/Paths.zig` reads it pixel by
//! pixel.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const path = @import("../path.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const Core = @import("../Window.zig");

/// One path a body declares, in a box, with a look.
const Shape = struct {
    path: path.Path,
    box: style.Box = .{},
    look: path.Look,
};

/// A body that declares each of `shapes` in a column, and counts its runs.
const Shapes = struct {
    pub const Props = struct {
        shapes: *const []const Shape,
        runs: ?*u32 = null,
    };

    pub fn render(_: *Shapes, ui: *Ui, props: Props) !void {
        if (props.runs) |runs| runs.* += 1;
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        for (props.shapes.*) |shape| ui.path(shape.path, shape.box, shape.look);
    }
};

/// A square of `side` units from the origin.
fn square(gpa: Allocator, builder: *path.Builder, side: f32) !path.Path {
    builder.clearRetainingCapacity();
    try builder.moveTo(gpa, .{});
    try builder.lineTo(gpa, .{ .x = side });
    try builder.lineTo(gpa, .{ .x = side, .y = side });
    try builder.lineTo(gpa, .{ .y = side });
    try builder.close(gpa);
    return builder.path();
}

fn fixed(w: f32, h: f32) style.Box {
    return .{ .width = .{ .fixed = w }, .height = .{ .fixed = h } };
}

const red: geometry.Color = .rgb(0xff0000);
const blue: geometry.Color = .rgb(0x0000ff);

test "a path draws a glyph record for its fill and one for its stroke, the stroke last" {
    const gpa = testing.allocator;
    var builder: path.Builder = .empty;
    defer builder.deinit(gpa);
    const shapes: []const Shape = &.{.{
        .path = try square(gpa, &builder, 20),
        .box = .{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .padding = .all(4) },
        .look = .{ .fill = red, .stroke = .{ .color = blue, .width = 2, .join = .round } },
    }};
    var window: TestWindow = try .init(gpa, testing.io, Shapes, .{ .shapes = &shapes }, .{});
    defer window.deinit();
    try window.frame();

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(2, records.len);
    // The fill covers the square, from the content box's corner.
    try testing.expectEqual(scene.Record.Kind.glyph, records[0].kind);
    try testing.expectEqual(red, records[0].color);
    try testing.expectEqual(Rect{ .x = 4, .y = 4, .w = 20, .h = 20 }, records[0].rect);
    try testing.expectEqual([2]u16{ 20, 20 }, records[0].a[2..4].*);
    // The stroke reaches a unit past the square, and the content box cuts
    // what reaches past its corner.
    try testing.expectEqual(blue, records[1].color);
    try testing.expectEqual(Rect{ .x = 4, .y = 4, .w = 21, .h = 21 }, records[1].rect);
    try testing.expectEqual(2, window.text.stack.rasterize_path_calls);
}

test "a path drawn at two sizes is rasterized at each, in device pixels" {
    const gpa = testing.allocator;
    var builder: path.Builder = .empty;
    defer builder.deinit(gpa);
    const drawn = try square(gpa, &builder, 24);
    const look: path.Look = .{ .fill = red, .view_box = .{ .w = 24, .h = 24 } };
    const shapes: []const Shape = &.{
        .{ .path = drawn, .box = fixed(24, 24), .look = look },
        .{ .path = drawn, .box = fixed(48, 48), .look = look },
        // Wider than it is tall: the view box fits the height, centered.
        .{ .path = drawn, .box = fixed(48, 24), .look = look },
    };
    for ([_]f32{ 1, 2 }) |scale| {
        var window: TestWindow = try .init(gpa, testing.io, Shapes, .{ .shapes = &shapes }, .{ .scale = scale });
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expectEqual(3, records.len);
        try testing.expectEqual(Rect{ .w = 24, .h = 24 }, records[0].rect);
        try testing.expectEqual(Rect{ .y = 24, .w = 48, .h = 48 }, records[1].rect);
        try testing.expectEqual(Rect{ .x = 12, .y = 72, .w = 24, .h = 24 }, records[2].rect);
        for (records, [_]f32{ 24, 48, 24 }) |record, side| {
            try testing.expectEqual(side * scale, @as(f32, @floatFromInt(record.a[2])));
            try testing.expectEqual(side * scale, @as(f32, @floatFromInt(record.a[3])));
        }
        try testing.expectEqual(3, window.text.stack.rasterize_path_calls);
    }
}

test "a path drawn the same in every frame rasterizes once, and the fill rule and stroke make rasters of their own" {
    const gpa = testing.allocator;
    var builder: path.Builder = .empty;
    defer builder.deinit(gpa);
    const drawn = try square(gpa, &builder, 10);
    const shapes: []const Shape = &.{
        .{ .path = drawn, .look = .{ .fill = red } },
        .{ .path = drawn, .look = .{ .fill = blue, .fill_rule = .even_odd } },
        .{ .path = drawn, .look = .{ .stroke = .{ .color = red } } },
        .{ .path = drawn, .look = .{ .stroke = .{ .color = red, .join = .bevel } } },
        .{ .path = drawn, .look = .{ .stroke = .{ .color = red, .dashes = &.{ 2, 1 } } } },
        // The same as the first, in another color.
        .{ .path = drawn, .look = .{ .fill = blue } },
    };
    var runs: u32 = 0;
    var window: TestWindow = try .init(gpa, testing.io, Shapes, .{ .shapes = &shapes, .runs = &runs }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(5, window.text.stack.rasterize_path_calls);
    const placed = window.core.scene.paths.rasterized;

    for (0..16) |_| {
        window.invalidate();
        try window.frame();
    }
    try testing.expectEqual(17, runs);
    try testing.expectEqual(5, window.text.stack.rasterize_path_calls);
    try testing.expectEqual(placed, window.core.scene.paths.rasterized);
    try testing.expectEqual(0, window.core.scene.paths.given_back);
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(records[0].a, records[5].a);
    try testing.expectEqual(blue, records[5].color);
}

test "a path that changes rasterizes again, gives back the room of the last, and the next takes it" {
    const gpa = testing.allocator;
    var builders: [3]path.Builder = @splat(.empty);
    defer for (&builders) |*builder| builder.deinit(gpa);
    // Three paths of one size: a square, and two triangles in it.
    _ = try square(gpa, &builders[0], 30);
    for (builders[1..], [_]f32{ 30, 0 }) |*builder, x| {
        try builder.moveTo(gpa, .{ .x = x });
        try builder.lineTo(gpa, .{ .x = 30, .y = 30 });
        try builder.lineTo(gpa, .{ .y = 30 });
        try builder.close(gpa);
    }
    var shapes: []const Shape = &.{.{ .path = builders[0].path(), .look = .{ .fill = red } }};
    var window: TestWindow = try .init(gpa, testing.io, Shapes, .{ .shapes = &shapes }, .{});
    defer window.deinit();
    try window.frame();
    var records = try window.renderer.records(gpa);
    const first = records[0].a;
    gpa.free(records);

    // The next path goes beside the first, whose room comes back once the
    // segment that drew it painted without it.
    shapes = &.{.{ .path = builders[1].path(), .look = .{ .fill = red } }};
    window.invalidate();
    try window.frame();
    records = try window.renderer.records(gpa);
    const second = records[0].a;
    gpa.free(records);
    try testing.expect(second[0] != first[0]);
    try testing.expectEqual(2, window.text.stack.rasterize_path_calls);
    try testing.expectEqual(1, window.core.scene.paths.given_back);
    try testing.expectEqual(1, window.core.scene.paths.rasters.count());

    shapes = &.{.{ .path = builders[2].path(), .look = .{ .fill = red } }};
    window.invalidate();
    try window.frame();
    records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(first, records[0].a);
    try testing.expectEqual(2, window.core.scene.paths.given_back);
}

/// Two views of shapes side by side, which run again when `version` moves.
const Pair = struct {
    pub const Props = struct {
        first: *const []const Shape,
        second: *const []const Shape,
        version: *const u32,
    };

    const Child = struct {
        pub const Props = struct { shapes: []const Shape, version: u32 };

        pub fn render(_: *Child, ui: *Ui, props: Child.Props) !void {
            const column = ui.open(.{});
            defer ui.close(column);
            for (props.shapes) |shape| ui.path(shape.path, shape.box, shape.look);
        }
    };

    pub fn render(_: *Pair, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row });
        defer ui.close(row);
        _ = ui.mount(Child, .{ .shapes = props.first.*, .version = props.version.* }, .{ .id = .named("first") });
        _ = ui.mount(Child, .{ .shapes = props.second.*, .version = props.version.* }, .{ .id = .named("second") });
    }
};

test "a view that stops drawing paths gives their room back at its next paint" {
    const gpa = testing.allocator;
    // Rasters so large that each takes an atlas page of its own.
    const side = 1500;
    var builders: [5]path.Builder = @splat(.empty);
    defer for (&builders) |*builder| builder.deinit(gpa);
    var big: [5]Shape = undefined;
    for (&builders, &big, 0..) |*builder, *shape, i| {
        try builder.moveTo(gpa, .{ .x = @floatFromInt(i) });
        try builder.lineTo(gpa, .{ .x = side, .y = side });
        try builder.lineTo(gpa, .{ .y = side });
        try builder.close(gpa);
        shape.* = .{ .path = builder.path(), .box = fixed(side, side), .look = .{ .fill = red } };
    }
    var first: []const Shape = big[0..4];
    var second: []const Shape = &.{};
    var version: u32 = 0;
    var window: TestWindow = try .init(gpa, testing.io, Pair, .{ .first = &first, .second = &second, .version = &version }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(4, window.core.scene.paths.rasters.count());

    // The first view draws no path now, and gives back its four rasters.
    first = &.{};
    version += 1;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(0, window.core.scene.paths.rasters.count());
    try testing.expectEqual(4, window.core.scene.paths.given_back);

    // A fifth takes the room they gave back, and the atlas does not start
    // over.
    second = big[4..5];
    version += 1;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(4, window.core.scene.paths.given_back);
    try testing.expectEqual(1, window.core.scene.paths.rasters.count());
    try testing.expectEqual(0, window.text.atlas.generation);
    try testing.expectEqual(5, window.text.stack.rasterize_path_calls);
}

test "a path larger than an atlas page draws from a coarser raster stretched over its box" {
    const gpa = testing.allocator;
    var builder: path.Builder = .empty;
    defer builder.deinit(gpa);
    try builder.moveTo(gpa, .{});
    try builder.lineTo(gpa, .{ .x = 3000 });
    try builder.lineTo(gpa, .{ .x = 3000, .y = 300 });
    try builder.close(gpa);
    var shapes: []const Shape = &.{};
    var window: TestWindow = try .init(gpa, testing.io, Shapes, .{ .shapes = &shapes }, .{ .size = .{ .w = 3000, .h = 300 } });
    defer window.deinit();
    const one = [_]Shape{.{ .path = builder.path(), .box = fixed(3000, 300), .look = .{ .fill = red } }};
    shapes = &one;
    try window.frame();
    var glyphs: usize = 0;
    for (window.core.scene.segments.items[0].records.items) |record| {
        if (record.kind != .glyph) continue;
        glyphs += 1;
        // Half as many texels as pixels on each side, over the whole box.
        try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 3000, .h = 300 }, record.rect);
        try testing.expectEqual([2]u16{ 1500, 150 }, record.a[2..4].*);
    }
    try testing.expectEqual(1, glyphs);
}

test "a warm frame with paths allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = failing.allocator();
    var builder: path.Builder = .empty;
    defer builder.deinit(testing.allocator);
    const drawn = try square(testing.allocator, &builder, 16);
    const shapes: []const Shape = &.{
        .{ .path = drawn, .look = .{ .fill = red, .stroke = .{ .color = blue, .width = 3, .dashes = &.{ 4, 2 } } } },
        .{ .path = drawn, .box = fixed(32, 32), .look = .{ .fill = red, .view_box = .{ .w = 16, .h = 16 } } },
    };
    var window: TestWindow = try .init(gpa, testing.io, Shapes, .{ .shapes = &shapes }, .{});
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();

    const before = failing;
    for (0..16) |_| {
        window.invalidate();
        try window.frame();
        try testing.expectEqual(1, window.core.stats.views_rendered);
    }
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.deallocations, failing.deallocations);
    try testing.expectEqual(3, window.text.stack.rasterize_path_calls);
}

test "a path's box sizes itself from its view box, or from how far the path reaches" {
    const gpa = testing.allocator;
    var builder: path.Builder = .empty;
    defer builder.deinit(gpa);
    const drawn = try square(gpa, &builder, 10);
    const shapes: []const Shape = &.{
        .{ .path = drawn, .look = .{ .fill = red } },
        .{ .path = drawn, .look = .{ .stroke = .{ .color = red, .width = 4 } } },
        .{ .path = drawn, .box = .{ .width = .{ .fixed = 60 } }, .look = .{ .fill = red, .view_box = .{ .w = 30, .h = 10 } } },
        .{ .path = .empty, .look = .{ .fill = red } },
    };
    var window: TestWindow = try .init(gpa, testing.io, Shapes, .{ .shapes = &shapes }, .{});
    defer window.deinit();
    try window.frame();
    const rects = window.core.tapeOf(Core.root).nodes.items(.rect)[1..];
    try testing.expectEqualSlices(Rect, &.{
        .{ .w = 10, .h = 10 },
        .{ .y = 10, .w = 12, .h = 12 },
        .{ .y = 22, .w = 60, .h = 20 },
        .{ .y = 42 },
    }, rects);
    // An empty path draws nothing.
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(3, records.len);
}
