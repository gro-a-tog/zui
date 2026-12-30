//! Tests of pictures through the whole frame, read pixel by pixel from the
//! software renderer's image.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const image = @import("../image.zig");
const input = @import("../input.zig");
const scene = @import("../scene.zig");
const software = @import("../software/root.zig");
const style = @import("../style.zig");
const TestBackend = @import("../testing.zig").Backend;
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const WindowOf = @import("../Window.zig").Window;
const Atlas = @import("../text/Atlas.zig");
const expectSamePicture = @import("../css/cascade/motion_examples.zig").expectSamePicture;

/// A picture `width` by `height` texels whose texel at `x`, `y` is
/// `texel(x, y)`, with pixels from `gpa` for a window to take.
fn makePicture(gpa: Allocator, width: u32, height: u32, comptime texel: fn (u32, u32) [4]u8) Allocator.Error!image.Image {
    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    for (0..height) |y| for (0..width) |x| {
        pixels[(y * width + x) * 4 ..][0..4].* = texel(@intCast(x), @intCast(y));
    };
    return .{ .width = width, .height = height, .pixels = pixels };
}

fn gray(_: u32, _: u32) [4]u8 {
    return .{ 0x80, 0x80, 0x80, 0xff };
}

/// Red grows to the right and green grows down, one step in 255 across
/// 3,000 texels, so that a seam would show as a jump.
fn ramp(x: u32, y: u32) [4]u8 {
    return .{ @intCast(x * 255 / 2999), @intCast(y * 255 / 2999), 0x40, 0xff };
}

/// A body that shows each of `sources` in a column, as `boxes` and `looks`
/// say, writes "loading" or "failed" in the place of one it cannot show,
/// and counts its runs.
const Gallery = struct {
    pub const Props = struct {
        sources: *const []const image.Source,
        boxes: []const style.Box = &.{},
        looks: []const image.Look = &.{},
        runs: *u32,
        shown: ?*image.Shown = null,
    };

    pub fn render(_: *Gallery, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        for (props.sources.*, 0..) |source, i| {
            const box: style.Box = if (i < props.boxes.len) props.boxes[i] else .{};
            const look: image.Look = if (i < props.looks.len) props.looks[i] else .{};
            const shown = ui.image(source, box, look);
            if (props.shown) |out| out.* = shown;
            switch (shown) {
                .shown => {},
                .loading, .missing => ui.write("loading", .{}),
                .failed => ui.write("failed", .{}),
            }
        }
    }
};

/// The image records the window's scene draws, in window coordinates, in
/// the order a renderer draws them.
fn imageRecords(gpa: Allocator, window: anytype) ![]scene.Record {
    const drawn = &window.core.scene;
    var records: std.ArrayList(scene.Record) = .empty;
    errdefer records.deinit(gpa);
    for (drawn.items.items) |item| {
        const offset = drawn.placements.items[item.placement].offset;
        for (drawn.segments.items[item.segment].records.items[item.first..][0..item.len]) |record| {
            if (record.kind != .image) continue;
            var placed = record;
            placed.rect.x += offset.x;
            placed.rect.y += offset.y;
            try records.append(gpa, placed);
        }
    }
    return records.toOwnedSlice(gpa);
}

fn expectRecord(record: scene.Record, rect: Rect, source: [4]u16) !void {
    try testing.expectEqual(rect, record.rect);
    try testing.expectEqual(source, record.a);
}

test "a picture is a leaf of its own size, in its own proportions" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    const boxes = [_]style.Box{
        .{},
        .{ .width = .{ .fixed = 120 } },
        .{ .height = .{ .fixed = 30 } },
        .{ .width = .{ .fixed = 70 }, .padding = .all(5) },
        .{ .width = .fill },
    };
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .boxes = &boxes, .runs = &runs }, .{ .size = .{ .w = 300, .h = 600 } });
    defer window.deinit();
    const handle = try window.addImage(try makePicture(gpa, 60, 40, gray));
    const shown: [boxes.len]image.Source = @splat(.{ .handle = handle });
    sources = &shown;
    try window.frame();

    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    try testing.expectEqual(boxes.len, records.len);
    // Own size; width with height in proportion, and the reverse; content box
    // inside padding; height in proportion to the width the parent gives.
    try expectRecord(records[0], .{ .x = 0, .y = 0, .w = 60, .h = 40 }, .{ 1, 1, 60, 40 });
    try expectRecord(records[1], .{ .x = 0, .y = 40, .w = 120, .h = 80 }, .{ 1, 1, 60, 40 });
    try expectRecord(records[2], .{ .x = 0, .y = 120, .w = 45, .h = 30 }, .{ 1, 1, 60, 40 });
    try expectRecord(records[3], .{ .x = 5, .y = 155, .w = 60, .h = 40 }, .{ 1, 1, 60, 40 });
    try expectRecord(records[4], .{ .x = 0, .y = 200, .w = 300, .h = 200 }, .{ 1, 1, 60, 40 });
}

test "a picture fits its box as object-fit and object-position say, cut to the content box" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    const box: style.Box = .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .padding = .all(5) };
    const looks = [_]image.Look{
        .{ .fit = .fill },
        .{ .fit = .contain },
        .{ .fit = .cover },
        .{ .fit = .none },
        .{ .fit = .scale_down },
        .{ .fit = .cover, .position = .top_left },
        .{ .fit = .none, .position = .{ .x = .{ .fixed = -10 }, .y = .{ .percent = 1 } } },
    };
    const boxes: [looks.len]style.Box = @splat(box);
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .boxes = &boxes, .looks = &looks, .runs = &runs }, .{ .size = .{ .w = 300, .h = 400 } });
    defer window.deinit();
    const handle = try window.addImage(try makePicture(gpa, 60, 60, gray));
    const shown: [looks.len]image.Source = @splat(.{ .handle = handle });
    sources = &shown;
    try window.frame();

    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    try testing.expectEqual(looks.len, records.len);
    // fill: the content box, every texel.
    try expectRecord(records[0], .{ .x = 5, .y = 5, .w = 90, .h = 40 }, .{ 1, 1, 60, 60 });
    // contain: 40 by 40, centered across.
    try expectRecord(records[1], .{ .x = 30, .y = 55, .w = 40, .h = 40 }, .{ 1, 1, 60, 60 });
    // cover: 90 by 90 from 25 above the box to 25 below it, so the rows
    // from 16.7 to 43.3 show.
    try expectRecord(records[2], .{ .x = 5, .y = 105, .w = 90, .h = 40 }, .{ 1, 18, 60, 26 });
    // none: 60 by 60, centered, so the rows from 10 to 50 show.
    try expectRecord(records[3], .{ .x = 20, .y = 155, .w = 60, .h = 40 }, .{ 1, 11, 60, 40 });
    // scale-down: larger than the box, so as contain.
    try expectRecord(records[4], .{ .x = 30, .y = 205, .w = 40, .h = 40 }, .{ 1, 1, 60, 60 });
    // cover at the top left: the rows from 0 to 26.7 show.
    try expectRecord(records[5], .{ .x = 5, .y = 255, .w = 90, .h = 40 }, .{ 1, 1, 60, 27 });
    // none at `-10px 100%`: ten columns hang past the left, and the
    // picture's bottom is on the box's.
    try expectRecord(records[6], .{ .x = 5, .y = 305, .w = 50, .h = 40 }, .{ 11, 21, 50, 40 });
}

test "a picture's texels are uploaded once, however many frames draw it" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .runs = &runs }, .{});
    defer window.deinit();
    const handle = try window.addImage(try makePicture(gpa, 30, 20, gray));
    const twice = [_]image.Source{ .{ .handle = handle }, .{ .handle = handle } };
    sources = &twice;
    try window.frame();
    try testing.expectEqual(1, window.text.atlas.images_uploaded);

    for (0..5) |_| {
        window.invalidate();
        try testing.expect(try window.core.update(&window.text));
        try testing.expectEqual(0, window.core.scene.uploads.items.len);
        try window.renderer.draw(&window.core.scene);
    }
    try testing.expectEqual(6, runs);
    try testing.expectEqual(1, window.text.atlas.images_uploaded);
    try testing.expectEqual(1, window.core.scene.images.pictures.items.len);
}

test "a warm frame that draws pictures allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = failing.allocator();
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .runs = &runs }, .{});
    defer window.deinit();
    const small = try window.addImage(try makePicture(gpa, 30, 20, gray));
    const large = try window.addImage(try makePicture(gpa, 2100, 10, gray));
    const both = [_]image.Source{ .{ .handle = small }, .{ .handle = large } };
    sources = &both;
    const cold = failing;
    try window.frame();
    try testing.expect(failing.allocations > cold.allocations);

    for (0..3) |_| {
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
    try testing.expectEqual(3, window.text.atlas.images_uploaded);
}

test "the room of the pictures no view draws comes back, and the next picture takes it" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .runs = &runs }, .{ .size = .{ .w = 100, .h = 100 } });
    defer window.deinit();
    // Each takes a page of its own: two of its cells are wider than a page.
    var handles: [6]image.Handle = undefined;
    for (handles[0..5]) |*handle| handle.* = try window.addImage(try makePicture(gpa, 1100, 1100, gray));
    var shown: [5]image.Source = undefined;
    for (&shown, handles[0..5]) |*source, handle| source.* = .{ .handle = handle };
    sources = shown[0..4];
    try window.frame();
    try testing.expectEqual(4, window.text.atlas.images_uploaded);
    const first_page = window.core.scene.images.at(0).tiles[0];

    {
        testing.log_level = .err;
        defer testing.log_level = .warn;
        sources = shown[0..5];
        window.invalidate();
        try window.frame();
    }
    try testing.expectEqual(5, window.text.atlas.images_uploaded);
    {
        const records = try imageRecords(gpa, &window);
        defer gpa.free(records);
        try testing.expectEqual(5, records.len);
        try testing.expectEqual([2]u16{ 550, 550 }, records[4].a[2..4].*);
    }

    sources = shown[4..5];
    window.invalidate();
    try window.frame();
    try testing.expectEqual(6, window.text.atlas.images_uploaded);
    {
        const records = try imageRecords(gpa, &window);
        defer gpa.free(records);
        try testing.expectEqual(1, records.len);
        try testing.expectEqual(first_page.page, records[0].page);
        try testing.expectEqual([4]u16{ first_page.rect.x, first_page.rect.y, 1100, 1100 }, records[0].a);
    }
    for (0..4) |i| try testing.expect(!window.core.scene.images.at(@intCast(i)).is_resident);

    const three = [_]image.Source{ shown[4], shown[2], shown[3] };
    sources = &three;
    window.invalidate();
    try window.frame();
    sources = shown[4..5];
    window.invalidate();
    try window.frame();
    try testing.expectEqual(8, window.text.atlas.images_uploaded);
    const third_cell = window.core.scene.images.at(2).tiles[0];
    try testing.expect(window.core.scene.images.at(2).is_resident);
    try testing.expect(window.core.scene.images.at(3).is_resident);

    window.removeImage(handles[2]);
    handles[5] = try window.addImage(try makePicture(gpa, 1100, 1100, gray));
    const replaced = [_]image.Source{ shown[4], .{ .handle = handles[5] } };
    sources = &replaced;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(9, window.text.atlas.images_uploaded);
    try testing.expect(window.core.scene.images.at(3).is_resident);
    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    try testing.expectEqual(2, records.len);
    try testing.expectEqual(third_cell.page, records[1].page);
    try testing.expectEqual(third_cell.rect.x, records[1].a[0]);
}

fn brick(_: u32, _: u32) [4]u8 {
    return .{ 0xff, 0, 0, 0xff };
}

test "a picture that takes the room of the one before it in the atlas shows in a frame that draws its damage alone" {
    const gpa = testing.allocator;
    for ([_]style.Box{
        .{},
        .{ .opacity = 0.5 },
        .{ .transform = .rotationZ(0.1) },
        .{ .transform = .rotationZ(0.1), .opacity = 0.5 },
        .{ .position = .absolute },
        .{ .position = .absolute, .opacity = 0.5 },
    }, 0..) |box, case| {
        errdefer std.debug.print("case {d}\n", .{case});
        var runs: u32 = 0;
        var sources: []const image.Source = &.{};
        var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .runs = &runs, .boxes = &.{box} }, .{ .size = .{ .w = 100, .h = 100 }, .has_damage = true });
        defer window.deinit();
        // Each takes a page of its own, so the second four go where the first were.
        var shown: [8]image.Source = undefined;
        for (&shown, 0..) |*source, i| source.* = .{ .handle = try window.addImage(if (i < 4) try makePicture(gpa, 1100, 1100, gray) else try makePicture(gpa, 1100, 1100, brick)) };
        var partial: software.Renderer = try .init(gpa, testing.io, .headless, window.core.scene.pixelSize());
        defer partial.deinit();
        var whole: software.Renderer = try .init(gpa, testing.io, .headless, window.core.scene.pixelSize());
        defer whole.deinit();
        for ([_][]const image.Source{ shown[0..4], shown[4..8], shown[0..4] }) |next| {
            sources = next;
            window.invalidate();
            try expectSamePicture(&window, &partial, &whole);
        }
    }
}

/// A column of boxes with a picture for each one's background.
const Papered = struct {
    pub const Props = struct { papers: *const []const [1]style.Background, images: *const style.Images };

    pub fn render(_: *Papered, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(column);
        for (props.papers.*) |*paper| ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 20 }, .backgrounds = paper, .images = props.images }));
    }
};

test "a background's picture that takes the room of another in the atlas shows in a frame that draws its damage alone" {
    const gpa = testing.allocator;
    for ([_]style.paint.Rendering{ .auto, .pixelated }) |rendering| {
        errdefer std.debug.print("{t}\n", .{rendering});
        var papers: []const [1]style.Background = &.{};
        var window: TestWindow = try .init(gpa, testing.io, Papered, .{ .papers = &papers, .images = &.{ .rendering = rendering } }, .{ .size = .{ .w = 100, .h = 100 }, .has_damage = true });
        defer window.deinit();
        // Each takes a page of its own, so the second four go where the first were.
        var shown: [8][1]style.Background = undefined;
        for (&shown, 0..) |*paper, i| paper.* = .{.{ .image = .{ .picture = try window.addImage(if (i < 4) try makePicture(gpa, 1100, 1100, gray) else try makePicture(gpa, 1100, 1100, brick)) } }};
        var partial: software.Renderer = try .init(gpa, testing.io, .headless, window.core.scene.pixelSize());
        defer partial.deinit();
        var whole: software.Renderer = try .init(gpa, testing.io, .headless, window.core.scene.pixelSize());
        defer whole.deinit();
        for ([_][]const [1]style.Background{ shown[0..4], shown[4..8], shown[0..4] }) |next| {
            papers = next;
            window.invalidate();
            try expectSamePicture(&window, &partial, &whole);
        }
    }
}

/// A window that the software renderer draws.
const DrawnWindow = WindowOf(struct {
    pub const Platform = TestBackend.Platform;
    pub const Renderer = software.Renderer;
    pub const Text = TestBackend.Text;
});

fn pixelAt(renderer: *const software.Renderer, x: usize, y: usize) [4]u8 {
    return renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4].*;
}

test "a picture of 3000 by 3000 texels draws as tiles, with no seam" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    // The first shows the picture at one texel a pixel, with the corner where
    // four tiles meet at 100, 100. The second shrinks it to a tenth, which
    // draws its third level, 375 texels on a side, in one tile.
    const boxes = [_]style.Box{
        .{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 200 } },
        .{ .width = .{ .fixed = 300 }, .height = .{ .fixed = 300 } },
    };
    const offset: f32 = -@as(f32, Atlas.max_glyph_size - 100);
    const looks = [_]image.Look{
        .{ .fit = .none, .position = .{ .x = .{ .fixed = offset }, .y = .{ .fixed = offset } } },
        .{ .fit = .fill },
    };
    var window: DrawnWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .boxes = &boxes, .looks = &looks, .runs = &runs }, .{
        .size = .{ .w = 300, .h = 500 },
        .background = .rgb(0xffffff),
    });
    defer window.deinit();
    const handle = try window.addImage(try makePicture(gpa, 3000, 3000, ramp));
    const twice = [_]image.Source{ .{ .handle = handle }, .{ .handle = handle } };
    sources = &twice;
    try window.frame();
    try testing.expectEqual(4 + 1, window.text.atlas.images_uploaded);
    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    try testing.expectEqual(4 + 1, records.len);
    try testing.expectEqual([2]u16{ 375, 375 }, records[4].a[2..4].*);

    const renderer = &window.renderer;
    const shift: u32 = Atlas.max_glyph_size - 100;
    for (0..200) |y| for (0..200) |x| {
        try testing.expectEqual(ramp(@intCast(x + shift), @intCast(y + shift)), pixelAt(renderer, x, y));
    };

    for ([_]usize{ 50, 204, 205, 290 }) |line| {
        var last_red: u8 = 0;
        var last_green: u8 = 0;
        for (0..300) |i| {
            const red = pixelAt(renderer, i, 200 + line)[0];
            const green = pixelAt(renderer, line, 200 + i)[1];
            try testing.expect(red >= last_red and red - last_red <= 2);
            try testing.expect(green >= last_green and green - last_green <= 2);
            last_red = red;
            last_green = green;
        }
    }
}

test "a picture is cut by its box's rounded corners, less its padding, where its tiles reach them" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    // Corners 20 round; padding 6, leaving content corners 14 round; two round
    // corners of different radii; square corners.
    const boxes = [_]style.Box{
        .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 }, .radius = .all(20) },
        .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 }, .radius = .all(20), .padding = .all(6) },
        .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 }, .radius = .{ .top_left = 10, .bottom_right = 30 } },
        .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 60 } },
    };
    const looks = [_]image.Look{ .{ .fit = .cover }, .{ .fit = .fill }, .{ .fit = .fill }, .{ .fit = .fill } };
    var window: DrawnWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .boxes = &boxes, .looks = &looks, .runs = &runs }, .{
        .size = .{ .w = 100, .h = 240 },
        .background = .rgb(0xffffff),
    });
    defer window.deinit();
    const handle = try window.addImage(try makePicture(gpa, 40, 30, gray));
    const shown: [boxes.len]image.Source = @splat(.{ .handle = handle });
    sources = &shown;
    try window.frame();

    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    try testing.expectEqual(boxes.len, records.len);
    const fixed = scene.Record.fixed;
    try testing.expectEqual([4]u16{ fixed(20), fixed(20), fixed(20), fixed(20) }, records[0].b);
    try testing.expectEqual([4]u16{ fixed(14), fixed(14), fixed(14), fixed(14) }, records[1].b);
    try testing.expectEqual([4]u16{ fixed(10), 0, fixed(30), 0 }, records[2].b);
    try testing.expectEqual([4]u16{ 0, 0, 0, 0 }, records[3].b);

    const renderer = &window.renderer;
    const white: [4]u8 = .{ 0xff, 0xff, 0xff, 0xff };
    const picture = gray(0, 0);
    try testing.expectEqual(white, pixelAt(renderer, 0, 0));
    try testing.expectEqual(white, pixelAt(renderer, 99, 59));
    try testing.expectEqual(picture, pixelAt(renderer, 50, 0));
    try testing.expectEqual(picture, pixelAt(renderer, 50, 30));
    try testing.expectEqual(white, pixelAt(renderer, 7, 67));
    try testing.expectEqual(picture, pixelAt(renderer, 50, 66));
    try testing.expectEqual(picture, pixelAt(renderer, 99, 120));
    try testing.expectEqual(white, pixelAt(renderer, 99, 179));
    try testing.expectEqual(picture, pixelAt(renderer, 0, 180));
    try testing.expectEqual(picture, pixelAt(renderer, 99, 239));
}

test "a contained picture is cut by its box's rounded corners where a band beside it is thinner than they are" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    // The picture stands 80 by 60 in the middle of the first box, half a
    // pixel from each side, and 40 by 30 in the second, past every curve.
    const boxes = [_]style.Box{
        .{ .width = .{ .fixed = 81 }, .height = .{ .fixed = 60 }, .radius = .all(20) },
        .{ .width = .{ .fixed = 81 }, .height = .{ .fixed = 30 }, .radius = .all(15) },
    };
    const looks: [boxes.len]image.Look = @splat(.{ .fit = .contain });
    var window: DrawnWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .boxes = &boxes, .looks = &looks, .runs = &runs }, .{
        .size = .{ .w = 81, .h = 90 },
        .background = .rgb(0xffffff),
    });
    defer window.deinit();
    const handle = try window.addImage(try makePicture(gpa, 40, 30, gray));
    const shown: [boxes.len]image.Source = @splat(.{ .handle = handle });
    sources = &shown;
    try window.frame();

    const renderer = &window.renderer;
    const white: [4]u8 = .{ 0xff, 0xff, 0xff, 0xff };
    const picture = gray(0, 0);
    for ([_][2]usize{ .{ 2, 1 }, .{ 78, 1 }, .{ 2, 58 }, .{ 78, 58 } }) |corner| {
        try testing.expectEqual(white, pixelAt(renderer, corner[0], corner[1]));
    }
    try testing.expectEqual(picture, pixelAt(renderer, 40, 30));
    // The curve ends 15 from each side of the second box, and the picture
    // starts 20.5 from it, so its own corners are square.
    for ([_][2]usize{ .{ 21, 60 }, .{ 59, 60 }, .{ 21, 89 }, .{ 59, 89 } }) |corner| {
        try testing.expectEqual(picture, pixelAt(renderer, corner[0], corner[1]));
    }
}

/// A window's wake queue whose loop is an event that a test waits on.
const Inbox = struct {
    wake: input.Wake = .init(notify),
    woken: Io.Event = .unset,

    fn notify(wake: *input.Wake, io: Io) void {
        const inbox: *Inbox = @fieldParentPtr("wake", wake);
        inbox.woken.set(io);
    }

    /// Waits for a post, and hands what was posted to `window`.
    fn deliver(inbox: *Inbox, window: anytype) !void {
        try inbox.woken.wait(testing.io);
        inbox.woken.reset();
        var buffer: [input.Wake.capacity]input.Wake.Token = undefined;
        try window.wake(inbox.wake.drain(testing.io, &buffer));
    }
};

test "a body shows what it declares while its picture loads, then the picture, and then what it declares for a failure" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const pattern = [_]u8{ 0xff, 0, 0, 0xff, 0, 0xff, 0, 0xff, 0, 0, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff };
    const encoded = try image.encodePng(gpa, 2, 2, &pattern);
    defer gpa.free(encoded);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "photo.png", .data = encoded });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "broken.png", .data = encoded[0 .. encoded.len / 2] });

    var inbox: Inbox = .{};
    var runs: u32 = 0;
    var shown: image.Shown = .failed;
    var sources: []const image.Source = &.{};
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .runs = &runs, .shown = &shown }, .{ .wake = &inbox.wake });
    defer window.deinit();

    var photo = [_]image.Source{.{ .handle = try window.loadImage(tmp.dir, "photo.png") }};
    sources = &photo;
    try window.frame();
    try testing.expectEqual(image.Shown.loading, shown);
    try testing.expectEqual(1, runs);

    try inbox.deliver(&window);
    try testing.expect(window.needsFrame());
    try window.frame();
    try testing.expectEqual(image.Shown.shown, shown);
    try testing.expectEqual(2, runs);
    {
        const records = try imageRecords(gpa, &window);
        defer gpa.free(records);
        try testing.expectEqual(1, records.len);
        try expectRecord(records[0], .{ .x = 0, .y = 0, .w = 2, .h = 2 }, .{ 1, 1, 2, 2 });
    }
    try window.frame();
    try testing.expectEqual(2, runs);

    photo[0] = .{ .handle = try window.loadImage(tmp.dir, "broken.png") };
    window.invalidate();
    try window.frame();
    try testing.expectEqual(image.Shown.loading, shown);
    try inbox.deliver(&window);
    try window.frame();
    try testing.expectEqual(image.Shown.failed, shown);
    try testing.expectEqual(4, runs);

    const missing = try window.loadImage(tmp.dir, "missing.png");
    try inbox.deliver(&window);
    try testing.expectEqual(image.Store.State.failed, window.core.scene.images.state(missing).?);
    try testing.expectEqual(error.FileNotFound, window.core.scene.images.at(@truncate(@backingInt(missing))).err.?);
    photo[0] = .{ .handle = try window.addImage(try makePicture(gpa, 3, 3, gray)) };
    window.invalidate();
    try window.frame();
    try testing.expectEqual(image.Shown.shown, shown);
    window.removeImage(photo[0].handle);
    window.invalidate();
    try window.frame();
    try testing.expectEqual(image.Shown.failed, shown);
}

test "a body names a picture by its file's bytes, which a window with no wake queue decodes on the frame, once" {
    const gpa = testing.allocator;
    const pattern: [6][4]u8 = @splat(.{ 0x10, 0x20, 0x30, 0xff });
    const encoded = try image.encodePng(gpa, 3, 2, std.mem.sliceAsBytes(&pattern));
    defer gpa.free(encoded);
    var runs: u32 = 0;
    var shown: image.Shown = .failed;
    const twice = [_]image.Source{ .{ .bytes = encoded }, .{ .bytes = encoded } };
    var sources: []const image.Source = &twice;
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .runs = &runs, .shown = &shown }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(image.Shown.shown, shown);
    try testing.expectEqual(1, window.core.scene.images.pictures.items.len);
    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    try testing.expectEqual(2, records.len);
    try expectRecord(records[1], .{ .x = 0, .y = 2, .w = 3, .h = 2 }, .{ 1, 1, 3, 2 });

    const garbage = [_]image.Source{.{ .bytes = "not a picture\n" }};
    sources = &garbage;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(image.Shown.failed, shown);
}

test "with a wake queue, a picture named by its bytes decodes off the frame" {
    const gpa = testing.allocator;
    const pattern: [4][4]u8 = @splat(.{ 0x10, 0x20, 0x30, 0xff });
    const encoded = try image.encodePng(gpa, 2, 2, std.mem.sliceAsBytes(&pattern));
    defer gpa.free(encoded);
    var inbox: Inbox = .{};
    var runs: u32 = 0;
    var shown: image.Shown = .failed;
    const once = [_]image.Source{.{ .bytes = encoded }};
    var sources: []const image.Source = &once;
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .runs = &runs, .shown = &shown }, .{ .wake = &inbox.wake });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(image.Shown.loading, shown);
    try inbox.deliver(&window);
    try window.frame();
    try testing.expectEqual(image.Shown.shown, shown);
    try testing.expectEqual(2, runs);
}

/// A box of 8 by 8 that a sheet styles with the class `tile`, and counts
/// its body's runs.
const Tiled = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Tiled, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const root = ui.open(.{});
        defer ui.close(root);
        ui.close(ui.open(.{ .id = .named("tile"), .classes = &.{.named("tile")} }));
        ui.close(ui.open(.{ .classes = &.{.named("again")} }));
    }
};

/// A sheet whose two classes each draw a picture of 2 by 2 texels in
/// `color` as a background, named by `url()` as a `data:` URL in base64,
/// with the PNG made here.
fn dataSheet(gpa: Allocator, color: [4]u8) ![]u8 {
    const pattern: [4][4]u8 = @splat(color);
    const encoded = try image.encodePng(gpa, 2, 2, std.mem.sliceAsBytes(&pattern));
    defer gpa.free(encoded);
    const encoder = std.base64.standard.Encoder;
    const text = try gpa.alloc(u8, encoder.calcSize(encoded.len));
    defer gpa.free(text);
    _ = encoder.encode(text, encoded);
    return gpa.print(
        \\.tile {{ width: 8px; height: 8px; background: url("data:image/png;base64,{s}") 0 0 / 8px 8px no-repeat }}
        \\.again {{ width: 8px; height: 8px; background-image: url( "data:image/png;base64,{s}" ); background-size: 4px 4px }}
    , .{ text, text });
}

test "a sheet names a picture with url(), which loads once off the frame and draws when it arrives" {
    const gpa = testing.allocator;
    const sheet = try dataSheet(gpa, .{ 0xff, 0, 0, 0xff });
    defer gpa.free(sheet);
    var inbox: Inbox = .{};
    var runs: u32 = 0;
    var window: TestWindow = try .init(gpa, testing.io, Tiled, .{ .runs = &runs }, .{ .wake = &inbox.wake, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    const store = &window.core.scene.images;
    try testing.expectEqual(1, store.by_name.count());
    {
        const records = try imageRecords(gpa, &window);
        defer gpa.free(records);
        try testing.expectEqual(0, records.len);
    }
    try inbox.deliver(&window);
    try testing.expect(window.needsFrame());
    try window.frame();
    try testing.expectEqual(2, runs);
    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    // One tile of 8 by 8 for the first, four of 4 by 4 for the second.
    try testing.expectEqual(1 + 4, records.len);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 8, .h = 8 }, records[0].rect);
    try testing.expectEqual(Rect{ .x = 4, .y = 12, .w = 4, .h = 4 }, records[4].rect);
    try testing.expectEqual(1, store.by_name.count());
}

test "a url() of a file loads from the store's directory, and one the store cannot decode draws nothing" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const pattern: [4][4]u8 = @splat(.{ 0, 0, 0xff, 0xff });
    const encoded = try image.encodePng(gpa, 2, 2, std.mem.sliceAsBytes(&pattern));
    defer gpa.free(encoded);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "tile.png", .data = encoded });
    var runs: u32 = 0;
    var window: TestWindow = try .init(gpa, testing.io, Tiled, .{ .runs = &runs }, .{});
    defer window.deinit();
    window.core.scene.images.dir = tmp.dir;
    try window.setSheet(".tile { width: 8px; height: 8px; background-image: url(tile.png) } .again { width: 8px; height: 8px; background-image: url(data:image/png;base64,not-base64!) }", null);
    // With no wake queue the store reads the file on the frame.
    try window.frame();
    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    try testing.expectEqual(16, records.len);
    const store = &window.core.scene.images;
    try testing.expectEqual(image.Store.State.ready, store.at(store.findNamed("tile.png", .from_image).?).state);
    try testing.expectEqual(image.Store.State.failed, store.at(store.findNamed("data:image/png;base64,not-base64!", .from_image).?).state);
}

test "a class compiled from a sheet draws a picture its url() names" {
    const gpa = testing.allocator;
    const classes = comptime @import("../css/classes.zig").sheet(
        \\.tile { width: 6px; height: 6px; background: url(data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGMQaDD4D8IMMAYAOfQG/UzXkzcAAAAASUVORK5CYII=) no-repeat }
    );
    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            ui.close(ui.open((style.Box{}).with(comptime classes.class("tile").box)));
        }
    };
    var window: TestWindow = try .init(gpa, testing.io, Page, .{}, .{});
    defer window.deinit();
    try window.frame();
    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    try testing.expectEqual(1, records.len);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 2, .h = 2 }, records[0].rect);
}

/// Black lines one texel wide every fourth column, on white.
fn lines(x: u32, _: u32) [4]u8 {
    return if (x % 4 == 0) .{ 0, 0, 0, 0xff } else .{ 0xff, 0xff, 0xff, 0xff };
}

test "a picture drawn at a tenth of its size samples a mipmap, which keeps its thin lines as gray" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    const boxes = [_]style.Box{.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 } }};
    const looks = [_]image.Look{.{ .fit = .fill }};
    var window: DrawnWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .boxes = &boxes, .looks = &looks, .runs = &runs }, .{
        .size = .{ .w = 40, .h = 40 },
        .background = .rgb(0xffffff),
    });
    defer window.deinit();
    const handle = try window.addImage(try makePicture(gpa, 400, 400, lines));
    const one = [_]image.Source{.{ .handle = handle }};
    sources = &one;
    try window.frame();
    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    // The third level, 50 texels on a side, is the finest no smaller than
    // the box.
    try testing.expectEqual(1, records.len);
    try testing.expectEqual([2]u16{ 50, 50 }, records[0].a[2..4].*);
    // A quarter of every column is black, so every pixel is three quarters
    // white, where sampling the picture itself would hit a line or miss it.
    const renderer = &window.renderer;
    for (0..40) |x| {
        const pixel = pixelAt(renderer, x, 20);
        try testing.expect(pixel[0] >= 0xbf - 16 and pixel[0] <= 0xbf + 16);
    }
}

test "a picture whose own texels take more tiles than the atlas has pages draws the finest level that fits" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    // At one texel a pixel, the picture takes five tiles across.
    const boxes = [_]style.Box{.{ .width = .{ .fixed = 300 }, .height = .{ .fixed = 300 } }};
    const looks = [_]image.Look{.{ .fit = .none, .position = .{ .x = .{ .fixed = 0 }, .y = .{ .fixed = 0 } } }};
    var window: DrawnWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .boxes = &boxes, .looks = &looks, .runs = &runs }, .{
        .size = .{ .w = 300, .h = 300 },
        .background = .rgb(0xffffff),
    });
    defer window.deinit();
    const handle = try window.addImage(try makePicture(gpa, 5 * Atlas.max_glyph_size, 600, gray));
    const one = [_]image.Source{.{ .handle = handle }};
    sources = &one;
    try window.frame();
    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    // Its first level, half as large, takes three tiles, and the first of
    // them shows in the box, 150 of its texels across 300 pixels.
    try testing.expectEqual(1, records.len);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 300, .h = 300 }, records[0].rect);
    try testing.expectEqual([2]u16{ 150, 150 }, records[0].a[2..4].*);
    try testing.expectEqual([4]u8{ 0x80, 0x80, 0x80, 0xff }, pixelAt(&window.renderer, 150, 150));
}

test "each level halves the one before, rounded up, and a draw takes the finest no smaller than itself" {
    const Store = @import("Store.zig");
    try testing.expectEqual([2]u32{ 50, 50 }, Store.levelSize(400, 400, 3));
    try testing.expectEqual([2]u32{ 2, 1 }, Store.levelSize(3, 1, 1));
    try testing.expectEqual(0, Store.levelFor(400, 400, 201, 400));
    try testing.expectEqual(1, Store.levelFor(400, 400, 200, 200));
    try testing.expectEqual(3, Store.levelFor(400, 400, 40, 40));
    // The axis shrunk least decides.
    try testing.expectEqual(1, Store.levelFor(400, 400, 40, 199));
}

test "a picture by nearest texels keeps its own at every size, and one that the atlas has no room for takes the level its size samples" {
    const gpa = testing.allocator;
    var store: image.Store = .empty;
    defer store.deinit(gpa, testing.io);
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    const records: std.ArrayList(scene.Record) = .empty;

    const small = store.find(try store.add(gpa, try makePicture(gpa, 64, 64, gray))).?;
    try testing.expectEqual(0, (try store.uploadNearest(gpa, &atlas, small, 16, 16, &target, &records)).?.index);
    try testing.expectEqual(2, (try store.uploadFor(gpa, &atlas, small, 16, 16, &target, &records)).?.index);

    // Five tiles, which no atlas has the pages for.
    const long = store.find(try store.add(gpa, try makePicture(gpa, 5 * Atlas.max_glyph_size, 16, gray))).?;
    try testing.expectEqual(3, (try store.uploadNearest(gpa, &atlas, long, 5 * Atlas.max_glyph_size / 8, 2, &target, &records)).?.index);
    try testing.expect(!store.wants.is_starved);

    // Other pictures leave 40 rows of the last page, too few for the picture
    // itself. Each repeats one row of texels.
    atlas.clear();
    const row: [4 * Atlas.max_glyph_size]u8 = @splat(0xff);
    for ([_]u16{ 0, 0, 0, 40 }) |free| {
        try testing.expect(try atlas.addImage(gpa, .{ .width = Atlas.max_glyph_size, .height = Atlas.max_glyph_size - free, .stride = 0, .bytes = &row }, &target) != null);
        target.upload_bytes.clearRetainingCapacity();
        target.uploads.clearRetainingCapacity();
    }
    try testing.expectEqual(2, (try store.uploadNearest(gpa, &atlas, small, 16, 16, &target, &records)).?.index);
    try testing.expect(store.wants.is_starved);
}

test "a mipmap's texel is the mean of the four under it, and a clear texel lends it no color" {
    const gpa = testing.allocator;
    var store: image.Store = .empty;
    defer store.deinit(gpa, testing.io);
    const pixels = try gpa.alloc(u8, 2 * 2 * 4);
    @memcpy(pixels, &[_]u8{ 0xff, 0, 0, 0xff, 0, 0, 0xff, 0xff, 0, 0xff, 0, 0, 0, 0xff, 0, 0 });
    const handle = try store.add(gpa, .{ .width = 2, .height = 2, .pixels = pixels });
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var records: std.ArrayList(scene.Record) = .empty;
    const level = (try store.uploadFor(gpa, &atlas, store.find(handle).?, 1, 1, &target, &records)).?;
    try testing.expectEqual(1, level.index);
    const mip = store.at(store.find(handle).?).mips.items[0];
    // Red and blue, each opaque, and two clear texels: half as opaque, half red
    // and half blue, with that alpha multiplied in.
    try testing.expectEqualSlices(u8, &.{ 0x40, 0, 0x40, 0x80 }, mip.pixels);
}

/// What a store asks of the window when a picture arrives, for a store that
/// no window has.
const Nobody = struct {
    pub fn arrived(_: Nobody, _: @import("../Tape.zig").Key) void {}
};

test "a picture's alpha is multiplied into its colors once, however the picture came" {
    const gpa = testing.allocator;
    const io = testing.io;
    const given = [_][4]u8{ .{ 200, 100, 50, 128 }, .{ 255, 255, 255, 0 }, .{ 10, 20, 30, 255 }, .{ 255, 0, 0, 1 } };
    const held = [_][4]u8{ .{ 100, 50, 25, 128 }, .{ 0, 0, 0, 0 }, .{ 10, 20, 30, 255 }, .{ 1, 0, 0, 1 } };
    const texels = std.mem.sliceAsBytes(&given);
    const expected = std.mem.sliceAsBytes(&held);
    const encoded = try image.encodePng(gpa, 4, 1, texels);
    defer gpa.free(encoded);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "mist.png", .data = encoded });
    var inbox: Inbox = .{};
    for ([_]?*input.Wake{ null, &inbox.wake }) |wake| {
        var store: image.Store = .empty;
        defer store.deinit(gpa, io);
        store.dir = tmp.dir;
        const added = try store.add(gpa, .{ .width = 4, .height = 1, .pixels = try gpa.dupe(u8, texels) });
        const slots = [_]u32{
            store.find(added).?,
            try store.decodeBytes(gpa, io, wake, encoded),
            (try store.decodeKeyed(gpa, io, wake, .fromName("mist"), encoded)).?,
            try store.named(gpa, io, wake, "mist.png", .from_image),
            try store.named(gpa, io, wake, "mist.png", .none),
        };
        try store.group.await(io);
        store.receive(gpa, io, Nobody{});
        for (slots) |slot| try testing.expectEqualSlices(u8, expected, store.at(slot).pixels);
    }
}

test "every frame of an animated picture and every level of each holds its alpha in its colors" {
    const gpa = testing.allocator;
    var store: image.Store = .empty;
    defer store.deinit(gpa, testing.io);
    const frames = try gpa.alloc(image.Frame, 2);
    for (frames, [_][2][4]u8{ .{ .{ 200, 100, 50, 128 }, .{ 255, 255, 255, 0 } }, .{ .{ 255, 255, 255, 0 }, .{ 100, 200, 0, 128 } } }) |*frame, row| {
        frame.* = .{ .pixels = try gpa.dupe(u8, std.mem.asBytes(&[2][2][4]u8{ row, row })), .duration = .fromMilliseconds(100) };
    }
    const handle = try store.add(gpa, .{ .width = 2, .height = 2, .pixels = frames[0].pixels, .animation = .{ .frames = frames, .plays = null } });
    const picture = store.at(store.find(handle).?);
    try testing.expectEqualSlices(u8, &.{ 100, 50, 25, 128, 0, 0, 0, 0 }, picture.playback.?.frames[0].pixels[0..8]);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 50, 100, 0, 128 }, picture.playback.?.frames[1].pixels[0..8]);

    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    const records: std.ArrayList(scene.Record) = .empty;
    const level = (try store.uploadFor(gpa, &atlas, store.find(handle).?, 1, 1, &target, &records)).?;
    try testing.expectEqual(1, level.index);
    try testing.expectEqualSlices(u8, &.{ 50, 25, 13, 64 }, picture.mips.items[0].pixels);
}

/// What a 120 by 60 picture is held to, and the size CSS gives it.
const Bounds = struct {
    min_w: f32 = 0,
    max_w: f32 = std.math.inf(f32),
    min_h: f32 = 0,
    max_h: f32 = std.math.inf(f32),
    size: [2]f32,

    /// The rows of the table in CSS 2.2 §10.4, in its order.
    const table = [_]Bounds{
        .{ .size = .{ 120, 60 } },
        .{ .max_w = 80, .size = .{ 80, 40 } },
        .{ .max_w = 80, .min_h = 50, .size = .{ 80, 50 } },
        .{ .min_w = 200, .size = .{ 200, 100 } },
        .{ .min_w = 200, .max_h = 90, .size = .{ 200, 90 } },
        .{ .max_h = 30, .size = .{ 60, 30 } },
        .{ .max_h = 30, .min_w = 70, .size = .{ 70, 30 } },
        .{ .min_h = 90, .size = .{ 180, 90 } },
        .{ .min_h = 90, .max_w = 150, .size = .{ 150, 90 } },
        .{ .max_w = 80, .max_h = 55, .size = .{ 80, 40 } },
        .{ .max_w = 80, .max_h = 20, .size = .{ 40, 20 } },
        .{ .min_w = 150, .min_h = 100, .size = .{ 200, 100 } },
        .{ .min_w = 240, .min_h = 70, .size = .{ 240, 120 } },
        .{ .min_w = 150, .max_h = 40, .size = .{ 150, 40 } },
        .{ .max_w = 80, .min_h = 70, .size = .{ 80, 70 } },
    };

    fn low(length: f32) style.Length {
        return if (length == 0) .auto else .{ .fixed = length };
    }

    fn high(length: f32) style.Length {
        return if (length == std.math.inf(f32)) .auto else .{ .fixed = length };
    }
};

test "a picture held to a minimum or a maximum keeps its proportions (CSS 2.2 §10.4)" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    var sheet: std.Io.Writer.Allocating = .init(gpa);
    defer sheet.deinit();
    var boxes: [3 * Bounds.table.len]style.Box = undefined;
    inline for (Bounds.table, 0..) |bounds, i| {
        boxes[3 * i] = .{
            .width = .{ .fit = .{ .min = bounds.min_w, .max = bounds.max_w } },
            .height = .{ .fit = .{ .min = bounds.min_h, .max = bounds.max_h } },
        };
        boxes[(3 * i) + 1] = .{
            .min_width = Bounds.low(bounds.min_w),
            .max_width = Bounds.high(bounds.max_w),
            .min_height = Bounds.low(bounds.min_h),
            .max_height = Bounds.high(bounds.max_h),
        };
        const name = comptime std.fmt.comptimePrint("row{d}", .{i});
        boxes[(3 * i) + 2] = .{ .classes = &.{.named(name)} };
        try sheet.writer.print(".{s} {{ min-width: {d}px; min-height: {d}px;", .{ name, bounds.min_w, bounds.min_h });
        if (bounds.max_w != std.math.inf(f32)) try sheet.writer.print(" max-width: {d}px;", .{bounds.max_w});
        if (bounds.max_h != std.math.inf(f32)) try sheet.writer.print(" max-height: {d}px;", .{bounds.max_h});
        try sheet.writer.writeAll(" }\n");
    }
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .boxes = &boxes, .runs = &runs }, .{ .size = .{ .w = 300, .h = 6000 } });
    defer window.deinit();
    try window.setSheet(sheet.written(), null);
    const handle = try window.addImage(try makePicture(gpa, 120, 60, gray));
    const shown: [boxes.len]image.Source = @splat(.{ .handle = handle });
    sources = &shown;
    try window.frame();

    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    try testing.expectEqual(boxes.len, records.len);
    var sizes: [boxes.len][2]f32 = undefined;
    var expected: [boxes.len][2]f32 = undefined;
    for (records, &sizes, &expected, 0..) |record, *size, *wanted, i| {
        size.* = .{ record.rect.w, record.rect.h };
        wanted.* = Bounds.table[i / 3].size;
    }
    try testing.expectEqualSlices([2]f32, &expected, &sizes);
}

test "a picture held to a share of its parent, or by a side it is given, keeps its proportions" {
    const gpa = testing.allocator;
    var runs: u32 = 0;
    var sources: []const image.Source = &.{};
    const boxes = [_]style.Box{
        .{ .max_width = .{ .percent = 0.25 } },
        .{ .max_width = .{ .percent = 0.25 }, .padding = .all(10) },
        .{ .max_width = .{ .percent = 0.25 }, .padding = .all(10), .box_sizing = .content_box },
        .{ .max_width = .{ .percent = 0.25 }, .max_height = .{ .fixed = 20 } },
        .{ .max_width = .{ .percent = 0.25 }, .height = .{ .fit = .{ .max = 20 } } },
        .{ .max_width = .{ .percent = 0.25 }, .min_height = .{ .fixed = 50 } },
        .{ .min_width = .{ .percent = 0.5 } },
        .{ .width = .{ .fixed = 200 }, .max_width = .{ .percent = 0.25 } },
        .{ .width = .{ .fixed = 200 }, .max_width = .{ .fixed = 100 } },
        .{ .height = .{ .fixed = 200 }, .max_height = .{ .fixed = 50 } },
        .{ .width = .fill, .max_width = .{ .fixed = 100 }, .padding = .all(10) },
        .{ .width = .{ .percent = 1 }, .max_width = .{ .fixed = 100 }, .padding = .all(10) },
        .{ .max_width = .{ .fixed = 100 }, .padding = .all(10) },
        .{ .max_width = .{ .fixed = 100 }, .padding = .all(10), .box_sizing = .content_box },
        .{ .classes = &.{.named("quarter")} },
        .{ .classes = &.{.named("padded")} },
        .{ .classes = &.{.named("wide")} },
        .{ .classes = &.{.named("full")} },
    };
    const sizes = [boxes.len][2]f32{
        .{ 100, 50 },  .{ 80, 40 },  .{ 100, 50 }, .{ 40, 20 },  .{ 40, 20 },  .{ 100, 50 },
        .{ 200, 100 }, .{ 100, 50 }, .{ 100, 50 }, .{ 100, 50 }, .{ 80, 40 },  .{ 80, 40 },
        .{ 80, 40 },   .{ 100, 50 }, .{ 100, 50 }, .{ 80, 40 },  .{ 100, 50 }, .{ 80, 40 },
    };
    var window: TestWindow = try .init(gpa, testing.io, Gallery, .{ .sources = &sources, .boxes = &boxes, .runs = &runs }, .{ .size = .{ .w = 400, .h = 3000 } });
    defer window.deinit();
    try window.setSheet(
        \\.quarter { max-width: 25% }
        \\.padded { max-width: 25%; padding: 10px; box-sizing: border-box }
        \\.wide { width: 200px; max-width: 100px }
        \\.full { width: 100%; max-width: 100px; padding: 10px; box-sizing: border-box }
    , null);
    const handle = try window.addImage(try makePicture(gpa, 120, 60, gray));
    const shown: [boxes.len]image.Source = @splat(.{ .handle = handle });
    sources = &shown;
    try window.frame();

    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    try testing.expectEqual(boxes.len, records.len);
    var drawn: [boxes.len][2]f32 = undefined;
    for (records, &drawn) |record, *size| size.* = .{ record.rect.w, record.rect.h };
    try testing.expectEqualSlices([2]f32, &sizes, &drawn);
}

/// A parent of 400 by 60 that lays out along `direction` and stretches its
/// children, with one picture held to shares of it.
const Holder = struct {
    pub const Props = struct { source: *const ?image.Source, direction: style.Direction };

    pub fn render(_: *Holder, ui: *Ui, props: Props) !void {
        const parent = ui.open(.{ .direction = props.direction, .align_cross = .stretch, .width = .{ .fixed = 400 }, .height = .{ .fixed = 60 } });
        defer ui.close(parent);
        if (props.source.*) |source| _ = ui.image(source, .{ .max_width = .{ .percent = 0.25 }, .max_height = .{ .percent = 1 } }, .{});
    }
};

test "a parent that stretches its children leaves a picture held to a share of it in proportion" {
    const gpa = testing.allocator;
    for ([_]style.Direction{ .row, .column }) |direction| {
        var source: ?image.Source = null;
        var window: TestWindow = try .init(gpa, testing.io, Holder, .{ .source = &source, .direction = direction }, .{ .size = .{ .w = 400, .h = 60 } });
        defer window.deinit();
        source = .{ .handle = try window.addImage(try makePicture(gpa, 120, 60, gray)) };
        try window.frame();

        const records = try imageRecords(gpa, &window);
        defer gpa.free(records);
        try testing.expectEqual(1, records.len);
        try testing.expectEqual([2]f32{ 100, 50 }, .{ records[0].rect.w, records[0].rect.h });
    }
}

/// A root around a parent with one picture in it, which the parent stacks,
/// or puts in a line where it is a paragraph.
const Frame = struct {
    pub const Props = struct { source: *const ?image.Source, parent: *const style.Box, picture: *const style.Box, is_in_line: bool = false };

    pub fn render(_: *Frame, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .align_cross = .start, .classes = &.{.named("r")} });
        defer ui.close(root);
        const parent = if (props.is_in_line) ui.openParagraph(props.parent.*, .{}) else ui.open(props.parent.*);
        defer if (props.is_in_line) ui.closeParagraph(parent) else ui.close(parent);
        var picture = props.picture.*;
        if (props.is_in_line) picture.display = .inline_block;
        if (props.source.*) |source| _ = ui.image(source, picture, .{});
    }
};

/// The size at which a picture of 120 by 60 in a box of `picture` is drawn
/// inside a box of `parent`, under `sheet`, in a window of 300 by 200.
fn drawnSize(parent: style.Box, picture: style.Box, sheet: ?[:0]const u8) ![2]f32 {
    return drawnSizeIn(.{ .source = undefined, .parent = &parent, .picture = &picture }, sheet);
}

/// `drawnSize` in the frame that `props` declares, whose source this gives.
fn drawnSizeIn(props: Frame.Props, sheet: ?[:0]const u8) ![2]f32 {
    const gpa = testing.allocator;
    var source: ?image.Source = null;
    var frame = props;
    frame.source = &source;
    var window: TestWindow = try .init(gpa, testing.io, Frame, frame, .{ .size = .{ .w = 300, .h = 200 } });
    defer window.deinit();
    if (sheet) |text| try window.setSheet(text, null);
    source = .{ .handle = try window.addImage(try makePicture(gpa, 120, 60, gray)) };
    try window.frame();
    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    try testing.expectEqual(1, records.len);
    return .{ records[0].rect.w, records[0].rect.h };
}

test "a picture held to a share of its parent's height keeps its proportions (CSS 2.2 §10.4, §10.7)" {
    const full: style.Length = .{ .percent = 1 };
    const width: style.Sizing = .{ .fixed = 100 };
    const height: style.Sizing = .{ .fixed = 40 };
    const parents = [_]style.Box{
        .{ .width = width, .height = height },
        .{ .width = width, .height = height, .direction = .row },
        .{ .width = width, .height = height, .direction = .row, .align_cross = .stretch },
        .{ .width = width, .height = height, .display = .block },
        .{ .width = width, .height = height, .display = .flow_root },
        // Heights that only the parent of the box gives it.
        .{ .width = width, .height = .{ .percent = 0.2 } },
        .{ .width = width, .height = .{ .percent = 0.2 }, .display = .block },
        .{ .width = width, .height = .{ .grow = 1 }, .max_height = .{ .fixed = 40 } },
        .{ .width = width, .height = .{ .grow = 1 }, .max_height = .{ .fixed = 40 }, .display = .block },
    };
    const pictures = [_]struct { box: style.Box, size: [2]f32 }{
        .{ .box = .{ .max_height = full }, .size = .{ 80, 40 } },
        .{ .box = .{ .max_width = full, .max_height = full }, .size = .{ 80, 40 } },
        .{ .box = .{ .max_width = full, .max_height = .{ .percent = 0.5 } }, .size = .{ 40, 20 } },
        .{ .box = .{ .max_width = .{ .percent = 0.5 }, .max_height = full }, .size = .{ 50, 25 } },
        .{ .box = .{ .max_width = .{ .fixed = 60 }, .max_height = full }, .size = .{ 60, 30 } },
        .{ .box = .{ .max_height = full, .padding = .all(5) }, .size = .{ 60, 30 } },
        .{ .box = .{ .max_height = .{ .percent = 0.75 }, .padding = .all(5), .box_sizing = .content_box }, .size = .{ 60, 30 } },
        // A minimum wins over the proportions where the two limits conflict.
        .{ .box = .{ .max_width = .{ .percent = 0.5 }, .min_height = full }, .size = .{ 50, 40 } },
        .{ .box = .{ .min_width = full, .max_height = full }, .size = .{ 100, 40 } },
        .{ .box = .{ .width = .fill, .max_height = full }, .size = .{ 100, 40 } },
        .{ .box = .{ .height = height, .max_height = .{ .percent = 0.5 } }, .size = .{ 40, 20 } },
        .{ .box = .{ .height = .{ .percent = 1 } }, .size = .{ 80, 40 } },
        .{ .box = .{ .height = .{ .percent = 0.5 }, .padding = .all(5) }, .size = .{ 20, 10 } },
        .{ .box = .{ .height = .{ .percent = 2 }, .max_height = full, .max_width = full }, .size = .{ 80, 40 } },
    };
    for (parents, 0..) |parent, i| for (pictures, 0..) |picture, j| {
        errdefer std.debug.print("parent {d}, picture {d}\n", .{ i, j });
        try testing.expectEqual(picture.size, try drawnSize(parent, picture.box, null));
    };
}

test "a picture in a line takes the width that its share of the height gives it (CSS 2.2 §10.3.2, §10.4)" {
    const full: style.Length = .{ .percent = 1 };
    const definite: style.Box = .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 } };
    const pictures = [_]struct { box: style.Box, size: [2]f32 }{
        .{ .box = .{ .height = .{ .percent = 1 } }, .size = .{ 80, 40 } },
        .{ .box = .{ .height = .{ .percent = 0.5 } }, .size = .{ 40, 20 } },
        .{ .box = .{ .max_height = full }, .size = .{ 80, 40 } },
        .{ .box = .{ .height = .{ .percent = 0.5 }, .min_height = full }, .size = .{ 80, 40 } },
        .{ .box = .{ .max_width = .{ .percent = 0.5 }, .max_height = full }, .size = .{ 50, 25 } },
        .{ .box = .{ .height = .{ .percent = 1 }, .padding = .all(5) }, .size = .{ 60, 30 } },
        .{ .box = .{ .height = .{ .percent = 0.5 }, .padding = .all(5), .box_sizing = .content_box }, .size = .{ 40, 20 } },
        .{ .box = .{ .width = .{ .fixed = 30 }, .height = .{ .percent = 1 } }, .size = .{ 30, 40 } },
        // The line has room for less, and a picture does not shrink to it.
        .{ .box = .{}, .size = .{ 120, 60 } },
        .{ .box = .{ .height = .{ .percent = 2 } }, .size = .{ 160, 80 } },
        .{ .box = .{ .height = .{ .fixed = 80 }, .aspect_ratio = 2 }, .size = .{ 160, 80 } },
    };
    for (pictures, 0..) |picture, i| {
        errdefer std.debug.print("picture {d}\n", .{i});
        try testing.expectEqual(picture.size, try drawnSizeIn(.{ .source = undefined, .parent = &definite, .picture = &picture.box, .is_in_line = true }, null));
    }
    // The content gives this height, so a share of it is no height.
    const share: style.Box = .{ .height = .{ .percent = 0.5 } };
    try testing.expectEqual([2]f32{ 120, 60 }, try drawnSizeIn(.{ .source = undefined, .parent = &.{ .width = .{ .fixed = 200 } }, .picture = &share, .is_in_line = true }, null));
}

test "a share of a height that the content gives does not hold a picture (CSS 2.2 §10.7)" {
    const width: style.Sizing = .{ .fixed = 200 };
    const parents = [_]style.Box{
        .{ .width = width, .height = .max_content },
        .{ .width = width, .height = .max_content, .direction = .row },
        .{ .width = width, .height = .max_content, .display = .block },
    };
    const half: style.Length = .{ .percent = 0.5 };
    for (parents, 0..) |parent, i| for ([_]style.Box{ .{ .max_height = half }, .{ .min_height = .{ .percent = 4 } }, .{ .height = .{ .percent = 0.5 } } }, 0..) |picture, j| {
        errdefer std.debug.print("parent {d}, picture {d}\n", .{ i, j });
        try testing.expectEqual([2]f32{ 120, 60 }, try drawnSize(parent, picture, null));
    };
}

test "an aspect ratio declared without auto takes the place of a picture's (css-sizing-4 §5.1)" {
    const cases = [_]struct { text: [:0]const u8, size: [2]f32 }{
        .{ .text = ".c { width: 100px; aspect-ratio: 1 }", .size = .{ 100, 100 } },
        .{ .text = ".c { height: 50px; aspect-ratio: 1 }", .size = .{ 50, 50 } },
        .{ .text = ".c { width: 100px; aspect-ratio: auto 1 }", .size = .{ 100, 50 } },
        .{ .text = ".c { aspect-ratio: 1 }", .size = .{ 120, 120 } },
        .{ .text = ".c { aspect-ratio: 1; max-height: 40px }", .size = .{ 40, 40 } },
        .{ .text = ".o { display: block; width: 100px } .c { aspect-ratio: 1; max-width: 50% }", .size = .{ 50, 50 } },
        .{ .text = ".o { display: block; width: 100px; height: 40px } .c { height: 100%; aspect-ratio: 1 }", .size = .{ 40, 40 } },
        // The ratio is of the border box where that is what the size is of, and
        // `auto` keeps it of the content box.
        .{ .text = ".c { width: 100px; padding: 10px; box-sizing: border-box; aspect-ratio: 2 }", .size = .{ 80, 30 } },
        .{ .text = ".c { height: 50px; padding: 10px; box-sizing: border-box; aspect-ratio: 2 }", .size = .{ 80, 30 } },
        .{ .text = ".c { width: 100px; padding: 10px; box-sizing: border-box; aspect-ratio: auto 1 }", .size = .{ 80, 40 } },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.text});
        try testing.expectEqual(case.size, try drawnSize(.{ .classes = &.{.named("o")} }, .{ .classes = &.{.named("c")} }, case.text));
    }
    try testing.expectEqual([2]f32{ 100, 100 }, try drawnSize(.{}, .{ .width = .{ .fixed = 100 }, .aspect_ratio = 1 }, ""));
}

test "a size of a picture's content is what its other side gives, as a size and as a limit (css-sizing-3 §5.1)" {
    const cases = [_]struct { text: [:0]const u8, size: [2]f32 }{
        .{ .text = ".c { width: min-content; height: 30px }", .size = .{ 60, 30 } },
        .{ .text = ".c { width: max-content; height: 30px }", .size = .{ 60, 30 } },
        .{ .text = ".c { width: fit-content; height: 50px; max-height: 30px }", .size = .{ 60, 30 } },
        .{ .text = ".c { width: 500px; height: 30px; max-width: min-content }", .size = .{ 60, 30 } },
        .{ .text = ".c { width: 10px; height: 30px; min-width: min-content }", .size = .{ 60, 30 } },
        .{ .text = ".c { width: 500px; max-width: max-content }", .size = .{ 120, 60 } },
        .{ .text = ".c { width: 60px; height: 500px; max-height: min-content }", .size = .{ 60, 30 } },
        .{ .text = ".c { width: 60px; height: 10px; min-height: fit-content }", .size = .{ 60, 30 } },
        .{ .text = ".c { width: 500px; height: 50px; padding: 10px; box-sizing: border-box; max-width: min-content }", .size = .{ 60, 30 } },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.text});
        try testing.expectEqual(case.size, try drawnSize(.{}, .{ .classes = &.{.named("c")} }, case.text));
    }
}

test "a picture whose size is contained has no size and no ratio of its own (css-contain-2 §3.1)" {
    const cases = [_]struct { text: [:0]const u8, size: [2]f32 }{
        .{ .text = ".c { contain: size; contain-intrinsic-size: 30px 50px }", .size = .{ 30, 50 } },
        .{ .text = ".o { display: block; width: 200px } .c { display: block; contain: size; contain-intrinsic-size: 30px 50px }", .size = .{ 30, 50 } },
        .{ .text = ".c { contain: size; contain-intrinsic-size: 30px 50px; width: 80px }", .size = .{ 80, 50 } },
        .{ .text = ".c { contain: size; contain-intrinsic-size: 30px 50px; max-height: 20px }", .size = .{ 30, 20 } },
        .{ .text = ".c { contain: size; contain-intrinsic-size: 30px 50px; padding: 5px; box-sizing: border-box; width: min-content }", .size = .{ 30, 50 } },
        .{ .text = ".c { contain: size; width: 80px; aspect-ratio: 4 }", .size = .{ 80, 20 } },
        .{ .text = ".c { contain: size; width: 80px; height: 10px }", .size = .{ 80, 10 } },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.text});
        try testing.expectEqual(case.size, try drawnSize(.{ .classes = &.{.named("o")} }, .{ .classes = &.{.named("c")} }, case.text));
    }
}

test "a picture whose sides a state changes stays in proportion (CSS 2.2 §10.3.2)" {
    const gpa = testing.allocator;
    const cases = [_]struct { text: [:0]const u8, size: [2]f32 }{
        .{ .text = ".c:hover { width: 60px }", .size = .{ 60, 30 } },
        .{ .text = ".c { width: 80px } .c:hover { width: 60px }", .size = .{ 60, 30 } },
        .{ .text = ".c:hover { max-height: 20px }", .size = .{ 40, 20 } },
        .{ .text = ".c:hover { opacity: 0.5 }", .size = .{ 120, 60 } },
        .{ .text = ".c { contain: size; contain-intrinsic-size: 60px } .c:hover { contain-intrinsic-size: 30px 50px }", .size = .{ 30, 50 } },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.text});
        var source: ?image.Source = null;
        var window: TestWindow = try .init(gpa, testing.io, Frame, .{ .source = &source, .parent = &.{}, .picture = &.{ .classes = &.{.named("c")} } }, .{ .size = .{ .w = 300, .h = 200 } });
        defer window.deinit();
        try window.setSheet(case.text, null);
        source = .{ .handle = try window.addImage(try makePicture(gpa, 120, 60, gray)) };
        try window.frame();
        try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
        try window.frame();
        const records = try imageRecords(gpa, &window);
        defer gpa.free(records);
        try testing.expectEqual(1, records.len);
        try testing.expectEqual(case.size, [2]f32{ records[0].rect.w, records[0].rect.h });
    }
}

test "a picture that a sheet sizes keeps its natural size while what is around it comes and goes (css-sizing-3 §5.1)" {
    const Listed = struct {
        const Self = @This();
        /// What the view declares: a picture for `p` and `q`, which are the
        /// classes too, and a box for `b`.
        pub const Props = struct { source: *const ?image.Source, kinds: *const []const u8 };

        pub fn render(_: *Self, ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .width = .fill, .height = .fill, .align_cross = .start, .classes = &.{.named("r")} });
            defer ui.close(root);
            const source = props.source.* orelse return;
            for (props.kinds.*) |kind| switch (kind) {
                'p' => _ = ui.image(source, .{ .classes = &.{.named("p")} }, .{}),
                'q' => _ = ui.image(source, .{ .classes = &.{.named("q")} }, .{}),
                else => {
                    const box = ui.open(.{ .classes = &.{.named("b")} });
                    defer ui.close(box);
                    ui.close(ui.open(.{ .classes = &.{.named("i")} }));
                },
            };
        }
    };
    const gpa = testing.allocator;
    const natural: [2]f32 = .{ 120, 60 };
    const half: [2]f32 = .{ 60, 30 };
    const steps = [_]struct { kinds: []const u8, sizes: []const [2]f32 }{
        .{ .kinds = "p", .sizes = &.{natural} },
        .{ .kinds = "bbpbqb", .sizes = &.{ natural, half } },
        .{ .kinds = "bbpbqb", .sizes = &.{ natural, half } },
        .{ .kinds = "qbbbbp", .sizes = &.{ half, natural } },
        .{ .kinds = "bbb", .sizes = &.{} },
        .{ .kinds = "ppp", .sizes = &.{ natural, natural, natural } },
        .{ .kinds = "pbq", .sizes = &.{ natural, half } },
    };
    // Each lays the pictures out by other passes: as a view's own tape, and
    // as a copy of it for what is positioned, stands in a line or has no box.
    const sheets = [_][:0]const u8{
        ".r { display: flex; flex-direction: column } .b { margin: 1px } .i { margin: 1px } .p { margin: 1px } .q { max-width: 60px }",
        ".r { display: block } .b { margin: 1px } .i { margin: 1px } .p { display: block } .q { display: block; max-width: 60px }",
        ".r { display: grid; justify-items: start } .b { margin: 1px } .i { margin: 1px } .p { margin: 1px } .q { max-width: 60px }",
        ".r { position: relative } .b { position: relative } .i { margin: 1px } .p { position: relative; left: 1px } .q { position: relative; max-width: 60px }",
        ".r { position: relative } .b { margin: 1px } .i { position: absolute } .p { position: absolute } .q { position: absolute; max-width: 60px }",
        ".r { display: block } .b { display: none } .i { margin: 1px } .p { margin: 1px } .q { max-width: 60px }",
        ".r { display: block } .b { margin: 1px } .p { margin: 1px } .q { max-height: 5% }",
        ".r { display: flex; flex-direction: column } .b { display: contents } .i { margin: 1px } .p { display: grid } .q { display: table; max-width: 60px }",
    };
    for (sheets) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var source: ?image.Source = null;
        var kinds: []const u8 = "";
        var window: TestWindow = try .init(gpa, testing.io, Listed, .{ .source = &source, .kinds = &kinds }, .{ .size = .{ .w = 300, .h = 600 } });
        defer window.deinit();
        try window.setSheet(sheet, null);
        source = .{ .handle = try window.addImage(try makePicture(gpa, 120, 60, gray)) };
        for (steps) |step| {
            errdefer std.debug.print("{s}\n", .{step.kinds});
            kinds = step.kinds;
            window.invalidate();
            try window.frame();
            // The second is of a layout alone, which runs no body.
            for ([_]f32{ 310, 300 }) |width| {
                const records = try imageRecords(gpa, &window);
                defer gpa.free(records);
                try testing.expectEqual(step.sizes.len, records.len);
                for (records, step.sizes) |record, size| try testing.expectEqual(size, [2]f32{ record.rect.w, record.rect.h });
                try window.dispatch(.{ .resize = .{ .size = .{ .w = width, .h = 600 }, .scale = 1 } });
                try window.frame();
            }
        }
    }
}

test "a slot whose box is its view's is as large as a picture that is the view's first element (css-display-3 §2.5)" {
    const Alone = struct {
        const Self = @This();
        pub const Props = struct { source: *const ?image.Source };

        pub fn render(_: *Self, ui: *Ui, props: Props) !void {
            if (props.source.*) |source| _ = ui.image(source, .{ .classes = &.{.named("c")} }, .{});
        }
    };
    const Around = struct {
        const Self = @This();
        pub const Props = Alone.Props;

        pub fn render(_: *Self, ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .direction = .row, .width = .fill });
            defer ui.close(root);
            _ = ui.mount(Alone, .{ .source = props.source }, .{ .display = .contents });
        }
    };
    const gpa = testing.allocator;
    var source: ?image.Source = null;
    var window: TestWindow = try .init(gpa, testing.io, Around, .{ .source = &source }, .{ .size = .{ .w = 300, .h = 200 } });
    defer window.deinit();
    try window.setSheet(".c { opacity: 0.5 }", null);
    source = .{ .handle = try window.addImage(try makePicture(gpa, 120, 60, gray)) };
    try window.frame();
    const records = try imageRecords(gpa, &window);
    defer gpa.free(records);
    try testing.expectEqual(1, records.len);
    try testing.expectEqual([2]f32{ 120, 60 }, [2]f32{ records[0].rect.w, records[0].rect.h });
}

test "a sheet holds a picture to a share of its containing block's height in proportion" {
    const sheets = [_]struct { text: [:0]const u8, size: [2]f32 }{
        .{ .text = ".o { width: 100px; height: 40px } .c { max-width: 100%; max-height: 100% }", .size = .{ 80, 40 } },
        .{ .text = ".o { display: flex; width: 100px; height: 40px } .c { max-height: 100% }", .size = .{ 80, 40 } },
        .{ .text = ".o { display: block; width: 100px; height: 40px } .c { max-width: 100%; max-height: 100% }", .size = .{ 80, 40 } },
        .{ .text = ".o { display: block; width: 100px; height: 40px } .c { max-height: calc(100% - 10px) }", .size = .{ 60, 30 } },
        .{ .text = ".o { display: grid; grid-template-rows: 40px; width: 100px } .c { max-width: 100%; max-height: 100% }", .size = .{ 80, 40 } },
        .{ .text = ".o { display: grid; width: 200px } .c { max-height: 50% }", .size = .{ 60, 30 } },
        .{ .text = ".r { display: grid; grid-template-rows: 40px } .o { width: 100px } .c { max-height: 100% }", .size = .{ 80, 40 } },
        .{ .text = ".r { display: grid; grid-template-rows: 40px } .o { display: block; width: 100px } .c { max-height: 100% }", .size = .{ 80, 40 } },
        .{ .text = ".r { display: grid; grid-template-rows: 40px; align-items: start } .o { width: 100px } .c { max-height: 100% }", .size = .{ 120, 60 } },
        .{ .text = ".o { position: relative; width: 100px; height: 40px } .c { position: absolute; max-width: 100%; max-height: 100% }", .size = .{ 80, 40 } },
        .{ .text = ".o { position: relative; width: 100px; height: 40px } .c { position: absolute; inset: 0; max-height: 50% }", .size = .{ 40, 20 } },
        .{ .text = ".o { display: block; width: 100px; height: 40px } .c { float: left; max-height: 100% }", .size = .{ 80, 40 } },
        // A side that the sheet gives is no natural one.
        .{ .text = ".o { width: 100px; height: 40px } .c { width: 100px; max-height: 100% }", .size = .{ 100, 40 } },
        .{ .text = ".o { width: 100px; height: 40px } .c { height: 60px; max-height: 100% }", .size = .{ 80, 40 } },
        .{ .text = ".o { display: block; width: 100px; height: 40px } .c { height: 50% }", .size = .{ 40, 20 } },
        .{ .text = ".o { display: block; width: 100px; height: 40px } .c { width: 100px; height: 50% }", .size = .{ 100, 20 } },
    };
    for (sheets) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet.text});
        try testing.expectEqual(sheet.size, try drawnSize(.{ .classes = &.{.named("o")} }, .{ .classes = &.{.named("c")} }, sheet.text));
    }
    // The sheet gives a side of a picture that the body holds to a share.
    try testing.expectEqual([2]f32{ 100, 40 }, try drawnSize(
        .{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 40 } },
        .{ .max_height = .{ .percent = 1 }, .max_width = .{ .percent = 1 }, .classes = &.{.named("c")} },
        ".c { width: 100px }",
    ));
}

test "zoom multiplies the size of a picture, its own, its body's and its sheet's (css-viewport-1 §zoom-property)" {
    const picture: style.Box = .{ .classes = &.{.named("c")} };
    const cases = [_]struct { [:0]const u8, style.Box, [2]f32 }{
        .{ ".c { zoom: 0.5 }", picture, .{ 60, 30 } },
        .{ ".o { zoom: 2 } .c { zoom: 0.25 }", picture, .{ 60, 30 } },
        .{ ".o { zoom: 0.5 } .c { opacity: 0.5 }", picture, .{ 60, 30 } },
        .{ ".c { zoom: 2; width: 20px }", picture, .{ 40, 20 } },
        .{ ".c { zoom: 2; max-width: 25px }", picture, .{ 50, 25 } },
        .{ ".c { zoom: 2 }", .{ .classes = picture.classes, .height = .{ .fixed = 10 } }, .{ 40, 20 } },
    };
    for (cases) |case| {
        const text, const box, const size = case;
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expectEqual(size, try drawnSize(.{ .classes = &.{.named("o")} }, box, text));
    }
}

test "a sheet's percent width or maximum lets a picture be as narrow as what holds it (css-sizing-3 §5.2.2)" {
    const containers = [_][]const u8{
        ".r { display: flex; flex-direction: row; width: 50px !important } .o { display: block; flex: 0 1 auto }",
        ".r { display: grid; width: 50px !important } .o { display: block }",
        ".r { display: table; width: 50px !important } .o { display: table-cell }",
        ".r { display: block; width: 50px !important } .o { display: grid }",
        ".r { display: block; width: 50px !important } .o { display: block; float: left }",
    };
    for (containers) |container| for ([_][]const u8{ "width: 200px; max-width: 100%", "max-width: 100%", "width: 100%" }) |sizes| for ([_][]const u8{ "block", "inline-block" }) |display| {
        const text = try testing.allocator.printSentinel("{s} .c {{ display: {s}; {s} }}", .{ container, display, sizes }, 0);
        defer testing.allocator.free(text);
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expectEqual([2]f32{ 50, 25 }, try drawnSize(.{ .classes = &.{.named("o")} }, .{ .classes = &.{.named("c")} }, text));
    };
}

test "a picture in a full flex container shrinks no further than the smaller of its sizes (css-flexbox-1 §4.5)" {
    const sheets = [_]struct { text: [:0]const u8, size: [2]f32 }{
        .{ .text = ".o { display: flex; flex-direction: row; width: 10px } .c { flex: 0 1 auto; width: 40px; height: 40px }", .size = .{ 40, 40 } },
        .{ .text = ".o { display: flex; flex-direction: row; width: 10px } .c { flex: 0 1 auto; width: 200px; height: 30px }", .size = .{ 60, 30 } },
        .{ .text = ".o { display: flex; flex-direction: row; width: 10px } .c { flex: 0 1 auto; width: 40px; height: 40px; min-width: 0 }", .size = .{ 10, 40 } },
        .{ .text = ".o { display: flex; flex-direction: column; align-items: start; height: 10px } .c { flex: 0 1 auto; width: 40px; height: 40px }", .size = .{ 40, 20 } },
        .{ .text = ".o { display: flex; flex-direction: row; align-items: start; width: 10px } .c { flex: 0 1 auto; width: 40px }", .size = .{ 40, 20 } },
        // Its width is the column's, which its content's height goes with.
        .{ .text = ".o { display: flex; flex-direction: column; align-items: stretch; width: 60px; height: 0 } .c { flex: 0 1 auto; height: 100px; min-height: min-content }", .size = .{ 60, 30 } },
        // The base is 60 whatever the minimum, and takes half of the 80 left.
        .{ .text = ".o { display: flex; flex-direction: column; align-items: start; height: 140px } .c { flex: 0.5 0 auto; min-height: 100px }", .size = .{ 200, 100 } },
    };
    for (sheets) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet.text});
        try testing.expectEqual(sheet.size, try drawnSize(.{ .classes = &.{.named("o")} }, .{ .classes = &.{.named("c")} }, sheet.text));
    }
}

test "a box that shrinks to its content fits a picture as wide as a share of its height makes it (CSS 2.2 §10.3.2)" {
    const Shrunk = struct {
        const Self = @This();
        pub const Props = struct { source: *const ?image.Source, is_anonymous: bool };

        pub fn render(_: *Self, ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("r")} });
            defer ui.close(root);
            const box = ui.open(.{ .classes = &.{.named("o")} });
            defer ui.close(box);
            const line = ui.openParagraph(.{ .display = .block }, .{ .is_anonymous = props.is_anonymous });
            defer ui.closeParagraph(line);
            if (props.source.*) |source| _ = ui.image(source, .{ .display = .inline_block, .classes = &.{.named("c")} }, .{});
        }
    };
    const gpa = testing.allocator;
    const displays = [_][:0]const u8{
        ".r { display: block } .o { display: block; float: left; height: 30px } .c { height: 100% }",
        ".r { display: block } .o { display: block; width: max-content; height: 30px } .c { height: 100% }",
        ".r { display: flex; flex-direction: row; height: 30px !important } .o { display: block; align-self: stretch } .c { height: 100% }",
        // A maximum that is a share of the box is none while the box shrinks.
        ".r { display: block } .o { display: block; float: left; height: 30px } .c { height: 100%; max-width: 100% }",
        // The padding is a share of the 300 that the root is wide.
        ".r { display: block } .o { display: block; width: max-content; box-sizing: border-box; height: 60px; padding-top: 10% } .c { height: 100% }",
        ".r { display: block } .o { display: block; float: left; box-sizing: border-box; height: 60px; padding-top: 10% } .c { height: 100% }",
        ".r { display: block } .o { display: table-cell; height: 30px } .c { height: 100% }",
    };
    for (displays) |text| for ([_]bool{ true, false }) |is_anonymous| {
        errdefer std.debug.print("{s}\nanonymous: {}\n", .{ text, is_anonymous });
        var source: ?image.Source = null;
        var window: TestWindow = try .init(gpa, testing.io, Shrunk, .{ .source = &source, .is_anonymous = is_anonymous }, .{ .size = .{ .w = 300, .h = 200 } });
        defer window.deinit();
        try window.setSheet(text, null);
        source = .{ .handle = try window.addImage(try makePicture(gpa, 120, 60, gray)) };
        try window.frame();
        const records = try imageRecords(gpa, &window);
        defer gpa.free(records);
        // The box around the line has a height, and the line itself has none.
        const height: f32 = if (is_anonymous) 30 else 60;
        try testing.expectEqual([2]f32{ 2 * height, height }, [2]f32{ records[0].rect.w, records[0].rect.h });
        try testing.expectEqual(2 * height, window.core.views.items(.tape)[0].nodes.items(.rect)[1].w);
    };
}

test "a picture in a line follows the height of its grid area, and never makes the rows higher (css-grid-2 §12.1)" {
    const Rows = struct {
        const Self = @This();
        pub const Props = struct { source: *const ?image.Source, beside: *const f32 };

        pub fn render(_: *Self, ui: *Ui, props: Props) !void {
            const grid = ui.open(.{ .classes = &.{.named("g")} });
            defer ui.close(grid);
            {
                const line = ui.openParagraph(.{ .display = .block }, .{});
                defer ui.closeParagraph(line);
                if (props.source.*) |source| _ = ui.image(source, .{ .display = .inline_block, .height = .{ .percent = 1 } }, .{});
            }
            ui.close(ui.open(.{ .height = .{ .fixed = props.beside.* } }));
        }
    };
    const gpa = testing.allocator;
    var source: ?image.Source = null;
    var beside: f32 = 100;
    var window: TestWindow = try .init(gpa, testing.io, Rows, .{ .source = &source, .beside = &beside }, .{ .size = .{ .w = 600, .h = 400 } });
    defer window.deinit();
    try window.setSheet(".g { display: grid; grid-template-columns: auto auto; justify-content: start }", null);
    source = .{ .handle = try window.addImage(try makePicture(gpa, 20, 10, gray)) };
    for ([_]f32{ 100, 100, 160, 80, 80 }) |height| {
        beside = height;
        window.invalidate();
        try window.frame();
        const records = try imageRecords(gpa, &window);
        defer gpa.free(records);
        try testing.expectEqual([2]f32{ 2 * height, height }, [2]f32{ records[0].rect.w, records[0].rect.h });
        // The other column stands beside the picture, and the row is as
        // high as what is in it, though the line has room below the picture.
        const rects = window.core.views.items(.tape)[0].nodes.items(.rect);
        try testing.expectEqual([2]f32{ 2 * height, height }, [2]f32{ rects[1].w, rects[1].h });
    }
}

test "a share of the height of a table cell is of what the cell declares, and not of its row" {
    const sheets = [_]struct { text: [:0]const u8, size: [2]f32 }{
        .{ .text = ".o { display: table-cell; height: 50px } .c { display: block; height: 200% }", .size = .{ 200, 100 } },
        .{ .text = ".o { display: table-cell; height: 50px } .c { display: block; max-height: 100% }", .size = .{ 100, 50 } },
        .{ .text = ".o { display: table-cell; height: 50px; padding: 10px; box-sizing: content-box } .c { display: block; height: 100% }", .size = .{ 100, 50 } },
        .{ .text = ".o { display: table-cell; height: 50px; padding: 10px; box-sizing: border-box } .c { display: block; height: 100% }", .size = .{ 60, 30 } },
    };
    for (sheets) |sheet| {
        for ([_][]const u8{ "", ".r { display: table-row; height: 120px }" }) |row| for ([_]bool{ false, true }) |is_in_line| {
            const text = try testing.allocator.printSentinel("{s} {s}", .{ sheet.text, row }, 0);
            defer testing.allocator.free(text);
            errdefer std.debug.print("{s}\nin a line: {}\n", .{ text, is_in_line });
            const cell: style.Box = .{ .classes = &.{.named("o")} };
            const picture: style.Box = .{ .classes = &.{.named("c")} };
            try testing.expectEqual(sheet.size, try drawnSizeIn(.{ .source = undefined, .parent = &cell, .picture = &picture, .is_in_line = is_in_line }, text));
        };
    }
}

test "a picture whose height is a share of one that only layout gives keeps to its share of the width too (css-flexbox-1 §9.8)" {
    const row = ".r { display: flex; flex-direction: row; height: 30px !important } .o { display: block; align-self: stretch }";
    const grid = ".r { display: grid; grid-template-rows: 30px; height: auto !important } .o { display: block; align-self: stretch }";
    for ([_][]const u8{ row, grid }) |container| for ([_]struct { []const u8, [2]f32 }{
        .{ ".o { width: 40px } .c { height: 100%; max-width: 100% }", .{ 40, 30 } },
        .{ ".o { width: 40px } .c { height: 100%; max-width: 50% }", .{ 20, 30 } },
        .{ ".o { width: 40px } .c { height: 100%; width: 50% }", .{ 20, 30 } },
        .{ ".o { width: 100px } .c { height: 100%; max-width: 100% }", .{ 60, 30 } },
        // A box that shrinks to a picture grows with it.
        .{ ".r { height: 100px !important; grid-template: 100px / auto; justify-content: start } .c { height: 100%; max-width: 100% }", .{ 200, 100 } },
    }) |case| {
        const text = try testing.allocator.printSentinel("{s} {s}", .{ container, case[0] }, 0);
        defer testing.allocator.free(text);
        errdefer std.debug.print("{s}\n", .{text});
        const box: style.Box = .{ .classes = &.{.named("o")} };
        const picture: style.Box = .{ .classes = &.{.named("c")} };
        try testing.expectEqual(case[1], try drawnSizeIn(.{ .source = undefined, .parent = &box, .picture = &picture, .is_in_line = true }, text));
    };
}

test "a share of a height that is not definite leaves a picture's height to its ratio (CSS 2.2 §10.5)" {
    const containers = [_][]const u8{
        ".r { display: block } .o { display: block; width: 60px }",
        ".r { display: block } .o { display: flex; flex-direction: row; width: 60px }",
        ".r { display: block } .o { display: flex; flex-direction: column; width: 60px }",
    };
    for (containers) |container| for ([_][]const u8{ "width: 100%; height: 100%", "width: 60px; height: 50%", "width: 60px; min-height: 100%", "width: 60px; max-height: 10%" }) |sizes| for ([_][]const u8{ "block", "inline-block" }) |display| {
        const text = try testing.allocator.printSentinel("{s} .c {{ display: {s}; flex: 0 1 auto; {s} }}", .{ container, display, sizes }, 0);
        defer testing.allocator.free(text);
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expectEqual([2]f32{ 60, 30 }, try drawnSize(.{ .classes = &.{.named("o")} }, .{ .classes = &.{.named("c")} }, text));
    };
}

test "a picture that is a block stands beside a float, and below one it does not fit beside (CSS 2.2 §9.5)" {
    const Floated = struct {
        const Self = @This();
        pub const Props = struct { source: *const ?image.Source };

        pub fn render(_: *Self, ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .display = .block, .width = .{ .fixed = 200 } });
            defer ui.close(root);
            ui.close(ui.open(.{ .classes = &.{.named("f")} }));
            if (props.source.*) |source| _ = ui.image(source, .{ .classes = &.{.named("c")} }, .{});
        }
    };
    const gpa = testing.allocator;
    const sheets = [_]struct { text: [:0]const u8, at: [2]f32 }{
        .{ .text = ".f { float: left; width: 50px; height: 30px } .c { display: block; width: 100px }", .at = .{ 50, 0 } },
        .{ .text = ".f { float: left; width: 50px; height: 30px } .c { display: block; width: 180px }", .at = .{ 0, 30 } },
        .{ .text = ".f { float: left; width: 50px; height: 30px } .c { display: block }", .at = .{ 50, 0 } },
        .{ .text = ".f { float: left; width: 100px; height: 30px } .c { display: block }", .at = .{ 0, 30 } },
    };
    for (sheets) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet.text});
        var source: ?image.Source = null;
        var window: TestWindow = try .init(gpa, testing.io, Floated, .{ .source = &source }, .{ .size = .{ .w = 300, .h = 300 } });
        defer window.deinit();
        try window.setSheet(sheet.text, null);
        source = .{ .handle = try window.addImage(try makePicture(gpa, 120, 60, gray)) };
        try window.frame();
        const records = try imageRecords(gpa, &window);
        defer gpa.free(records);
        try testing.expectEqual(sheet.at, [2]f32{ records[0].rect.x, records[0].rect.y });
    }
}
