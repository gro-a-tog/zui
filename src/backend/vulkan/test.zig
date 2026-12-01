//! Tests of the renderer through what a user of it sees: a scene goes in,
//! and pixels come back. They need a GPU, so `zig build test-vulkan` runs
//! them and `zig build test` does not.
//!
//! A debug build loads the validation layer and logs what it reports as
//! errors, and the test runner fails a test that logged one. So every test
//! here also checks that the renderer used Vulkan as the layer demands.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Color = zui.geometry.Color;
const Rect = zui.geometry.Rect;
const scene = zui.scene;
const Renderer = @import("Renderer.zig");

/// A headless renderer and a scene to fill by hand.
const Stage = struct {
    renderer: Renderer,
    drawn: scene.Scene = .empty,

    /// The target is `size` device pixels large, and so is the scene's
    /// viewport in logical pixels, until a test sets a scale.
    fn init(size: [2]u32) !Stage {
        var stage: Stage = .{ .renderer = try .init(gpa, testing.io, .headless, size) };
        stage.drawn.viewport = .{ .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) };
        return stage;
    }

    fn deinit(stage: *Stage) void {
        stage.drawn.deinit(gpa);
        stage.renderer.deinit();
    }

    /// Adds a segment that holds `records` and an item that draws all of it
    /// with `placement`.
    fn add(stage: *Stage, placement: scene.Placement, records: []const scene.Record) !void {
        var segment: scene.Segment = .{};
        errdefer segment.records.deinit(gpa);
        try segment.records.appendSlice(gpa, records);
        try stage.drawn.segments.append(gpa, segment);
        errdefer _ = stage.drawn.segments.pop();
        try stage.drawn.placements.append(gpa, placement);
        errdefer _ = stage.drawn.placements.pop();
        try stage.drawn.items.append(gpa, .{
            .segment = @intCast(stage.drawn.segments.items.len - 1),
            .first = 0,
            .len = @intCast(records.len),
            .placement = @intCast(stage.drawn.placements.items.len - 1),
        });
    }

    /// Adds texels for the next draw to copy into an atlas.
    fn upload(stage: *Stage, format: scene.AtlasFormat, page: u16, rect: scene.AtlasRect, texels: []const u8) !void {
        try stage.drawn.uploads.append(gpa, .{
            .format = format,
            .page = page,
            .rect = rect,
            .start = @intCast(stage.drawn.upload_bytes.items.len),
        });
        errdefer _ = stage.drawn.uploads.pop();
        try stage.drawn.upload_bytes.appendSlice(gpa, texels);
    }

    /// Draws the scene and reads the picture back. Empties the uploads
    /// afterwards, as the core does.
    fn draw(stage: *Stage) !Picture {
        try stage.renderer.draw(&stage.drawn);
        stage.drawn.uploads.clearRetainingCapacity();
        stage.drawn.upload_bytes.clearRetainingCapacity();
        const pixels = try stage.renderer.readPixels(gpa);
        return .{ .pixels = pixels, .width = stage.renderer.target.headless.size[0] };
    }
};

/// What a draw left in the headless image.
const Picture = struct {
    pixels: []u8,
    width: u32,

    fn deinit(picture: *Picture) void {
        gpa.free(picture.pixels);
        picture.* = undefined;
    }

    fn at(picture: Picture, x: u32, y: u32) Color {
        const pixel = picture.pixels[(@as(usize, y) * picture.width + x) * 4 ..][0..4];
        return .{ .r = pixel[0], .g = pixel[1], .b = pixel[2], .a = pixel[3] };
    }

    /// Fails unless the pixel is `expected`, which is premultiplied as the
    /// picture is.
    fn expect(picture: Picture, x: u32, y: u32, expected: Color) !void {
        return picture.expectNear(x, y, expected, 0);
    }

    /// Fails unless every channel of the pixel is within `tolerance` of
    /// `expected`.
    fn expectNear(picture: Picture, x: u32, y: u32, expected: Color, tolerance: u8) !void {
        const actual = picture.at(x, y);
        const fields = [_][2]u8{ .{ expected.r, actual.r }, .{ expected.g, actual.g }, .{ expected.b, actual.b }, .{ expected.a, actual.a } };
        for (fields) |field| {
            if (@max(field[0], field[1]) - @min(field[0], field[1]) > tolerance) {
                std.debug.print("pixel ({d}, {d}): expected {any}, found {any}\n", .{ x, y, expected, actual });
                return error.TestExpectedEqual;
            }
        }
    }
};

const everything: Rect = .{ .w = 4096, .h = 4096 };
const navy: Color = .rgb(0x102030);
const orange: Color = .rgb(0xff8000);
const black: Color = .rgb(0x000000);
const white: Color = .rgb(0xffffff);
const red: Color = .rgb(0xff0000);
const green: Color = .rgb(0x00ff00);
const blue: Color = .rgb(0x0000ff);

test "a scene with no items is its background" {
    var stage: Stage = try .init(.{ 8, 4 });
    defer stage.deinit();
    stage.drawn.background = navy;
    var picture = try stage.draw();
    defer picture.deinit();
    try testing.expectEqual(8 * 4 * 4, picture.pixels.len);
    try picture.expect(0, 0, navy);
    try picture.expect(7, 3, navy);
}

test "the picture is transparent before the first draw" {
    var renderer: Renderer = try .init(gpa, testing.io, .headless, .{ 4, 4 });
    defer renderer.deinit();
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);
    try testing.expectEqualSlices(u8, &@as([4 * 4 * 4]u8, @splat(0)), pixels);
}

test "a rectangle's inside has its color and its outside the background" {
    var stage: Stage = try .init(.{ 64, 64 });
    defer stage.deinit();
    stage.drawn.background = navy;
    try stage.add(.{ .clip = everything }, &.{.quad(.{ .rect = .{ .x = 16, .y = 16, .w = 32, .h = 32 }, .background = orange })});
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(32, 32, orange);
    try picture.expect(8, 8, navy);
    // The rectangle covers the pixels 16 to 47 and no others.
    try picture.expect(16, 16, orange);
    try picture.expect(47, 47, orange);
    try picture.expect(15, 32, navy);
    try picture.expect(48, 32, navy);
    try picture.expect(32, 15, navy);
    try picture.expect(32, 48, navy);
}

test "a later record covers an earlier one" {
    var stage: Stage = try .init(.{ 64, 64 });
    defer stage.deinit();
    stage.drawn.background = black;
    try stage.add(.{ .clip = everything }, &.{
        .quad(.{ .rect = .{ .x = 8, .y = 8, .w = 32, .h = 32 }, .background = red }),
        .quad(.{ .rect = .{ .x = 24, .y = 24, .w = 32, .h = 32 }, .background = blue }),
    });
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(12, 12, red);
    try picture.expect(30, 30, blue);
    try picture.expect(50, 50, blue);
}

test "a later item covers an earlier one" {
    var stage: Stage = try .init(.{ 64, 64 });
    defer stage.deinit();
    stage.drawn.background = black;
    try stage.add(.{ .clip = everything }, &.{.quad(.{ .rect = .{ .x = 24, .y = 24, .w = 32, .h = 32 }, .background = blue })});
    try stage.add(.{ .clip = everything }, &.{.quad(.{ .rect = .{ .x = 8, .y = 8, .w = 32, .h = 32 }, .background = red })});
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(30, 30, red);
    try picture.expect(50, 50, blue);
}

test "an item draws the run of records it names" {
    var stage: Stage = try .init(.{ 64, 64 });
    defer stage.deinit();
    stage.drawn.background = black;
    try stage.add(.{ .clip = everything }, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 8, .h = 8 }, .background = red }),
        .quad(.{ .rect = .{ .x = 8, .y = 0, .w = 8, .h = 8 }, .background = green }),
        .quad(.{ .rect = .{ .x = 16, .y = 0, .w = 8, .h = 8 }, .background = blue }),
        .quad(.{ .rect = .{ .x = 24, .y = 0, .w = 8, .h = 8 }, .background = white }),
    });
    // Only the two in the middle.
    stage.drawn.items.items[0].first = 1;
    stage.drawn.items.items[0].len = 2;
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(4, 4, black);
    try picture.expect(12, 4, green);
    try picture.expect(20, 4, blue);
    try picture.expect(28, 4, black);
}

test "a placement's offset moves its records" {
    var stage: Stage = try .init(.{ 64, 64 });
    defer stage.deinit();
    stage.drawn.background = navy;
    try stage.add(.{ .offset = .{ .x = 10, .y = 5 }, .clip = everything }, &.{.quad(.{ .rect = .{ .w = 8, .h = 8 }, .background = orange })});
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(0, 0, navy);
    try picture.expect(10, 5, orange);
    try picture.expect(17, 12, orange);
    try picture.expect(9, 5, navy);
    try picture.expect(10, 4, navy);
    try picture.expect(18, 12, navy);
    try picture.expect(17, 13, navy);
}

test "a placement's clip cuts its records" {
    var stage: Stage = try .init(.{ 64, 64 });
    defer stage.deinit();
    stage.drawn.background = navy;
    // The clip is in window coordinates, so the offset does not move it.
    try stage.add(
        .{ .offset = .{ .x = 3, .y = 3 }, .clip = .{ .x = 20, .y = 24, .w = 10, .h = 6 } },
        &.{.quad(.{ .rect = .{ .w = 60, .h = 60 }, .background = orange })},
    );
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(20, 24, orange);
    try picture.expect(29, 29, orange);
    try picture.expect(19, 24, navy);
    try picture.expect(20, 23, navy);
    try picture.expect(30, 29, navy);
    try picture.expect(29, 30, navy);
    try picture.expect(5, 5, navy);
}

test "a clip that lets nothing through draws nothing, and the next item still draws" {
    var stage: Stage = try .init(.{ 64, 64 });
    defer stage.deinit();
    stage.drawn.background = navy;
    const all: scene.Record = .quad(.{ .rect = .{ .w = 64, .h = 64 }, .background = red });
    try stage.add(.{ .clip = .{ .x = 10, .y = 10, .w = 0, .h = 20 } }, &.{all});
    try stage.add(.{ .clip = .{ .x = 100, .y = 100, .w = 20, .h = 20 } }, &.{all});
    try stage.add(.{ .clip = .{ .x = -50, .y = -50, .w = 20, .h = 20 } }, &.{all});
    try stage.add(.{ .clip = everything }, &.{.quad(.{ .rect = .{ .x = 40, .y = 40, .w = 8, .h = 8 }, .background = orange })});
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(10, 10, navy);
    try picture.expect(63, 63, navy);
    try picture.expect(0, 0, navy);
    try picture.expect(44, 44, orange);
}

test "the scale turns logical pixels into device pixels" {
    var stage: Stage = try .init(.{ 64, 64 });
    defer stage.deinit();
    stage.drawn.viewport = .{ .w = 32, .h = 32 };
    stage.drawn.scale = 2;
    stage.drawn.background = navy;
    try stage.add(.{ .clip = everything }, &.{.quad(.{ .rect = .{ .x = 8, .y = 8, .w = 16, .h = 16 }, .background = orange })});
    try stage.add(.{ .clip = .{ .x = 26, .y = 26, .w = 2, .h = 2 } }, &.{.quad(.{ .rect = .{ .w = 32, .h = 32 }, .background = red })});
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(16, 16, orange);
    try picture.expect(47, 47, orange);
    try picture.expect(15, 16, navy);
    try picture.expect(48, 47, navy);
    try picture.expect(52, 52, red);
    try picture.expect(55, 55, red);
    try picture.expect(51, 52, navy);
    try picture.expect(56, 55, navy);
}

test "a color's alpha blends it over what is below" {
    var stage: Stage = try .init(.{ 16, 16 });
    defer stage.deinit();
    stage.drawn.background = black;
    try stage.add(.{ .clip = everything }, &.{
        .quad(.{ .rect = .{ .w = 8, .h = 16 }, .background = blue }),
        // Half red over blue on the left, and over black on the right.
        .quad(.{ .rect = .{ .w = 16, .h = 16 }, .background = .rgba(0xff000080) }),
    });
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expectNear(4, 8, .{ .r = 128, .g = 0, .b = 127, .a = 255 }, 1);
    try picture.expectNear(12, 8, .{ .r = 128, .g = 0, .b = 0, .a = 255 }, 1);
}

test "the picture is premultiplied over a transparent background" {
    var stage: Stage = try .init(.{ 16, 16 });
    defer stage.deinit();
    try stage.add(.{ .clip = everything }, &.{.quad(.{ .rect = .{ .w = 8, .h = 16 }, .background = .rgba(0xffffff80) })});
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expectNear(4, 8, .{ .r = 128, .g = 128, .b = 128, .a = 128 }, 1);
    try picture.expect(12, 8, .transparent);
}

test "a placement's opacity scales alpha" {
    var stage: Stage = try .init(.{ 32, 16 });
    defer stage.deinit();
    const full: scene.Record = .quad(.{ .rect = .{ .w = 8, .h = 16 }, .background = white });
    try stage.add(.{ .clip = everything, .opacity = 1 }, &.{full});
    try stage.add(.{ .offset = .{ .x = 8 }, .clip = everything, .opacity = 0.5 }, &.{full});
    try stage.add(.{ .offset = .{ .x = 16 }, .clip = everything, .opacity = 0.25 }, &.{full});
    try stage.add(.{ .offset = .{ .x = 24 }, .clip = everything, .opacity = 0 }, &.{full});
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(4, 8, white);
    try picture.expectNear(12, 8, .{ .r = 128, .g = 128, .b = 128, .a = 128 }, 1);
    try picture.expectNear(20, 8, .{ .r = 64, .g = 64, .b = 64, .a = 64 }, 1);
    try picture.expect(28, 8, .transparent);
}

test "a glyph record shows the coverage that was uploaded" {
    var stage: Stage = try .init(.{ 32, 32 });
    defer stage.deinit();
    stage.drawn.background = black;
    // Sixteen coverages no two of which are equal, on the third page.
    var coverage: [16]u8 = undefined;
    for (&coverage, 0..) |*texel, index| texel.* = @intCast(index * 17);
    const source: scene.AtlasRect = .{ .x = 100, .y = 200, .w = 4, .h = 4 };
    try stage.upload(.a8, 2, source, &coverage);
    try stage.add(.{ .clip = everything }, &.{
        .glyph(.{ .x = 10, .y = 10, .w = 4, .h = 4 }, source, 2, white),
        .glyph(.{ .x = 20, .y = 10, .w = 4, .h = 4 }, source, 2, orange),
        // The same texels of another page, which nothing was uploaded to.
        .glyph(.{ .x = 10, .y = 20, .w = 4, .h = 4 }, source, 1, white),
    });
    var picture = try stage.draw();
    defer picture.deinit();

    for (coverage, 0..) |texel, index| {
        const x: u32 = @intCast(index % 4);
        const y: u32 = @intCast(index / 4);
        try picture.expect(10 + x, 10 + y, .{ .r = texel, .g = texel, .b = texel, .a = 255 });
        try picture.expectNear(20 + x, 10 + y, .{ .r = texel, .g = @intCast(@as(u32, texel) * 128 / 255), .b = 0, .a = 255 }, 1);
        try picture.expect(10 + x, 20 + y, black);
    }
    try picture.expect(9, 10, black);
    try picture.expect(14, 13, black);
}

test "an image record shows the texels that were uploaded, tinted" {
    var stage: Stage = try .init(.{ 32, 32 });
    defer stage.deinit();
    stage.drawn.background = black;
    // Nine bytes of coverage first, so the color texels that follow start
    // at an odd place among the upload bytes.
    try stage.upload(.a8, 0, .{ .x = 0, .y = 0, .w = 3, .h = 3 }, &@as([9]u8, @splat(255)));
    const source: scene.AtlasRect = .{ .x = 3, .y = 5, .w = 2, .h = 2 };
    try stage.upload(.rgba8, 3, source, &.{
        255, 0, 0,   255, 0,   255, 0,   255,
        0,   0, 255, 255, 255, 255, 255, 128,
    });
    try stage.add(.{ .clip = everything }, &.{
        .image(.{ .x = 4, .y = 4, .w = 2, .h = 2 }, source, 3, white),
        .image(.{ .x = 12, .y = 4, .w = 2, .h = 2 }, source, 3, .rgb(0x80ff00)),
        .glyph(.{ .x = 20, .y = 4, .w = 3, .h = 3 }, .{ .x = 0, .y = 0, .w = 3, .h = 3 }, 0, green),
    });
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(4, 4, red);
    try picture.expect(5, 4, green);
    try picture.expect(4, 5, blue);
    // The texel's alpha is straight, so half-covered white over black is gray.
    try picture.expectNear(5, 5, .{ .r = 128, .g = 128, .b = 128, .a = 255 }, 1);
    try picture.expectNear(12, 4, .{ .r = 128, .g = 0, .b = 0, .a = 255 }, 1);
    try picture.expect(13, 4, green);
    try picture.expect(12, 5, black);
    try picture.expect(21, 5, green);
}

test "an atlas keeps its texels from one draw to the next" {
    var stage: Stage = try .init(.{ 16, 16 });
    defer stage.deinit();
    stage.drawn.background = black;
    const source: scene.AtlasRect = .{ .x = 2040, .y = 2040, .w = 8, .h = 8 };
    try stage.upload(.a8, 3, source, &@as([64]u8, @splat(255)));
    try stage.add(.{ .clip = everything }, &.{.glyph(.{ .x = 4, .y = 4, .w = 8, .h = 8 }, source, 3, orange)});
    // More draws than there are frames in flight, and only the first one
    // carries the upload.
    for (0..4) |_| {
        var picture = try stage.draw();
        defer picture.deinit();
        try picture.expect(4, 4, orange);
        try picture.expect(11, 11, orange);
        try picture.expect(3, 4, black);
    }

    // A later upload changes part of what an earlier one wrote.
    try stage.upload(.a8, 3, .{ .x = 2040, .y = 2040, .w = 4, .h = 8 }, &@as([32]u8, @splat(0)));
    var picture = try stage.draw();
    defer picture.deinit();
    try picture.expect(4, 4, black);
    try picture.expect(8, 4, orange);
}

test "more records than the instance buffer starts with" {
    var stage: Stage = try .init(.{ 64, 64 });
    defer stage.deinit();
    stage.drawn.background = black;
    // One record for each pixel, in two items, each pixel a color of its own.
    var records: [64 * 64]scene.Record = undefined;
    for (&records, 0..) |*record, index| {
        const x: u8 = @intCast(index % 64);
        const y: u8 = @intCast(index / 64);
        record.* = .quad(.{
            .rect = .{ .x = @floatFromInt(x), .y = @floatFromInt(y), .w = 1, .h = 1 },
            .background = .{ .r = x * 4, .g = y * 4, .b = 255, .a = 255 },
        });
    }
    try stage.add(.{ .clip = everything }, records[0..1000]);
    try stage.add(.{ .clip = everything }, records[1000..]);
    for (0..3) |_| {
        var picture = try stage.draw();
        defer picture.deinit();
        for ([_][2]u8{ .{ 0, 0 }, .{ 63, 0 }, .{ 39, 15 }, .{ 40, 15 }, .{ 17, 42 }, .{ 0, 63 }, .{ 63, 63 } }) |point| {
            try picture.expect(point[0], point[1], .{ .r = point[0] * 4, .g = point[1] * 4, .b = 255, .a = 255 });
        }
    }
}

test "a headless renderer never asks its allocator for memory" {
    var renderer: Renderer = try .init(testing.failing_allocator, testing.io, .headless, .{ 16, 16 });
    defer renderer.deinit();
    var drawn: scene.Scene = .empty;
    defer drawn.deinit(gpa);
    drawn.viewport = .{ .w = 16, .h = 16 };
    try drawn.segments.append(gpa, .{});
    try drawn.segments.items[0].records.append(gpa, .quad(.{ .rect = .{ .w = 8, .h = 8 }, .background = orange }));
    try drawn.placements.append(gpa, .{ .clip = everything });
    try drawn.items.append(gpa, .{ .segment = 0, .first = 0, .len = 1, .placement = 0 });
    for (0..4) |_| try renderer.draw(&drawn);
    try renderer.resize(.{ 8, 8 });
    try renderer.draw(&drawn);
}

test "resize changes the size of the picture" {
    var stage: Stage = try .init(.{ 16, 16 });
    defer stage.deinit();
    stage.drawn.background = navy;
    try stage.add(.{ .clip = everything }, &.{.quad(.{ .rect = .{ .x = 30, .y = 4, .w = 10, .h = 4 }, .background = orange })});
    {
        var picture = try stage.draw();
        defer picture.deinit();
        try picture.expect(15, 5, navy);
    }

    try stage.renderer.resize(.{ 48, 12 });
    stage.drawn.viewport = .{ .w = 48, .h = 12 };
    var picture = try stage.draw();
    defer picture.deinit();
    try testing.expectEqual(48 * 12 * 4, picture.pixels.len);
    try picture.expect(30, 4, orange);
    try picture.expect(39, 7, orange);
    try picture.expect(29, 4, navy);
    try picture.expect(40, 7, navy);
    try picture.expect(47, 11, navy);
}
