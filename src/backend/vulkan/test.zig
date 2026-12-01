//! Tests of the renderer through what a user of it sees: a scene goes in,
//! and pixels come back. They need a GPU, so `zig build test-vulkan` runs
//! them and `zig build test` does not.
//!
//! A debug build loads the validation layer and logs what it reports as
//! errors, and the test runner fails a test that logged one. So every test
//! here also checks that the renderer used Vulkan as the layer demands.
//!
//! What a pixel holds follows from one rule of the record shader. A quad
//! covers a pixel by how far the pixel's center is inside the quad's edge:
//! all of it from half a pixel inside, none of it from half a pixel outside,
//! and in between the share that grows evenly with the distance. The center
//! of pixel 10 is at 10.5. So a quad from 16 to 48 fills the pixels 16 to 47
//! and leaves 15 and 48 alone, a quad from 10.5 covers half of pixel 10, and
//! a quad from 10.25 covers three quarters of it. `shaders/test.zig` tests
//! the shader itself. These tests are about what the renderer hands it.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Color = zui.geometry.Color;
const Rect = zui.geometry.Rect;
const scene = zui.scene;
const Renderer = @import("Renderer.zig");
const test_context = @import("test_context.zig");

/// A headless renderer and a scene to fill by hand.
const Stage = struct {
    renderer: Renderer,
    drawn: scene.Scene = .empty,

    /// The target is `size` device pixels large, and so is the scene's
    /// viewport in logical pixels, until a test sets a scale.
    fn init(size: [2]u32) !Stage {
        var stage: Stage = .{ .renderer = try .init(gpa, testing.io, try test_context.get(), .headless, size) };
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

    /// Draws all of the scene, which a test changes by hand, and reads the
    /// picture back. Empties the uploads afterwards, as the core does.
    fn draw(stage: *Stage) !Picture {
        stage.drawn.damageAll();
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

    /// Fails unless the pixel is `color` over nothing, where the record
    /// covers `share` of the pixel. One step either way is the rounding of a
    /// float to a byte.
    fn expectShare(picture: Picture, x: u32, y: u32, color: Color, share: f32) !void {
        const alpha = @as(f32, color.a) / 255 * share;
        return picture.expectNear(x, y, .{
            .r = @round(@as(f32, color.r) * alpha),
            .g = @round(@as(f32, color.g) * alpha),
            .b = @round(@as(f32, color.b) * alpha),
            .a = @round(255 * alpha),
        }, 1);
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
const yellow: Color = .rgb(0xffcc00);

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
    var renderer: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, .{ 4, 4 });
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

test "an edge inside a pixel covers the share of the pixel that lies inside it" {
    var stage: Stage = try .init(.{ 64, 16 });
    defer stage.deinit();
    try stage.add(.{ .clip = everything }, &.{
        // Edges at 10.5 and 30.5, through the centers of two pixels.
        .quad(.{ .rect = .{ .x = 10.5, .y = 2, .w = 20, .h = 4 }, .background = orange }),
        // Edges at 10.25 and 30.25, a quarter of a pixel before two centers.
        .quad(.{ .rect = .{ .x = 10.25, .y = 10, .w = 20, .h = 4 }, .background = orange }),
    });
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(9, 3, .transparent);
    try picture.expectShare(10, 3, orange, 0.5);
    try picture.expect(11, 3, orange);
    try picture.expect(29, 3, orange);
    try picture.expectShare(30, 3, orange, 0.5);
    try picture.expect(31, 3, .transparent);

    try picture.expect(9, 11, .transparent);
    try picture.expectShare(10, 11, orange, 0.75);
    try picture.expect(11, 11, orange);
    try picture.expect(29, 11, orange);
    try picture.expectShare(30, 11, orange, 0.25);
    try picture.expect(31, 11, .transparent);
}

test "a clip cuts an antialiased edge at the nearest pixel boundary" {
    var stage: Stage = try .init(.{ 64, 24 });
    defer stage.deinit();
    // The quad covers half of the pixels 10 and 30, as the test above shows.
    const quad: scene.Record = .quad(.{ .rect = .{ .x = 10.5, .w = 20, .h = 4 }, .background = orange });
    // A clip from 11 to 30 lets neither half through.
    try stage.add(.{ .offset = .{ .y = 2 }, .clip = .{ .x = 11, .w = 19, .h = 16 } }, &.{quad});
    // A clip from 10.25 to 30.25 becomes one from 10 to 30.
    try stage.add(.{ .offset = .{ .y = 10 }, .clip = .{ .x = 10.25, .w = 20, .h = 16 } }, &.{quad});
    // A clip from 10.75 to 29.75 becomes one from 11 to 30.
    try stage.add(.{ .offset = .{ .y = 18 }, .clip = .{ .x = 10.75, .y = 18, .w = 19, .h = 6 } }, &.{quad});
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(10, 3, .transparent);
    try picture.expect(11, 3, orange);
    try picture.expect(29, 3, orange);
    try picture.expect(30, 3, .transparent);

    try picture.expect(9, 11, .transparent);
    try picture.expectShare(10, 11, orange, 0.5);
    try picture.expect(29, 11, orange);
    try picture.expect(30, 11, .transparent);

    try picture.expect(10, 19, .transparent);
    try picture.expect(11, 19, orange);
    try picture.expect(29, 19, orange);
    try picture.expect(30, 19, .transparent);
}

test "a quad has its rounded corners and its border at its placement's offset and the scene's scale" {
    var stage: Stage = try .init(.{ 64, 64 });
    defer stage.deinit();
    stage.drawn.viewport = .{ .w = 32, .h = 32 };
    stage.drawn.scale = 2;
    stage.drawn.background = navy;
    // In device pixels the quad covers 8 to 48 across and 12 to 44 down. Its
    // border is 2 wide, and its corners turn with a radius of 8.
    try stage.add(.{ .offset = .{ .x = 3, .y = 5 }, .clip = everything }, &.{.quad(.{
        .rect = .{ .x = 1, .y = 1, .w = 20, .h = 16 },
        .background = blue,
        .border_color = yellow,
        .border_widths = .all(1),
        .corner_radii = .all(4),
    })});
    var picture = try stage.draw();
    defer picture.deinit();

    try picture.expect(7, 28, navy);
    try picture.expect(8, 28, yellow);
    try picture.expect(9, 28, yellow);
    try picture.expect(10, 28, blue);
    try picture.expect(45, 28, blue);
    try picture.expect(46, 28, yellow);
    try picture.expect(47, 28, yellow);
    try picture.expect(48, 28, navy);
    try picture.expect(28, 11, navy);
    try picture.expect(28, 12, yellow);
    try picture.expect(28, 13, yellow);
    try picture.expect(28, 14, blue);
    try picture.expect(28, 43, yellow);
    try picture.expect(28, 44, navy);
    // The top-left arc has its center at 16, 20. These two centers are more
    // than 8.5 from it.
    try picture.expect(8, 12, navy);
    try picture.expect(9, 13, navy);
    // 7.1 from it: inside the outer arc and outside the inner one, of 6.
    try picture.expect(10, 15, yellow);
    // 3.5 from it.
    try picture.expect(13, 17, blue);
    // The bottom-right arc has its center at 40, 36.
    try picture.expect(47, 43, navy);
}

test "a glyph larger than its source mixes the texels on either side of a pixel" {
    var stage: Stage = try .init(.{ 16, 16 });
    defer stage.deinit();
    stage.drawn.background = black;
    // Two texels, drawn four pixels wide. The four centers lie at 0.25,
    // 0.75, 1.25 and 1.75 texels, and a texel's own center at half a texel.
    const source: scene.AtlasRect = .{ .x = 100, .y = 50, .w = 2, .h = 1 };
    try stage.upload(.a8, 0, source, &.{ 0, 255 });
    // The texels around the source, which the glyph must not show.
    try stage.upload(.a8, 0, .{ .x = 99, .y = 50, .w = 1, .h = 1 }, &.{255});
    try stage.upload(.a8, 0, .{ .x = 102, .y = 50, .w = 1, .h = 1 }, &.{0});
    try stage.add(.{ .clip = everything }, &.{.glyph(.{ .x = 4, .y = 4, .w = 4, .h = 2 }, source, 0, white)});
    var picture = try stage.draw();
    defer picture.deinit();

    // Before the first texel's center there is nothing to mix it with.
    try picture.expect(4, 4, black);
    // A quarter of the way from the first texel to the second, then three.
    try picture.expectNear(5, 4, .{ .r = 64, .g = 64, .b = 64, .a = 255 }, 1);
    try picture.expectNear(6, 4, .{ .r = 191, .g = 191, .b = 191, .a = 255 }, 1);
    try picture.expect(7, 4, white);
    try picture.expect(3, 4, black);
    try picture.expect(8, 4, black);
}

test "a record lands at its rectangle times the scale on a target of another size than the viewport" {
    // A window one device pixel wider and taller than the scene was laid out
    // for, as in the middle of a resize.
    var stage: Stage = try .init(.{ 65, 65 });
    defer stage.deinit();
    stage.drawn.viewport = .{ .w = 64, .h = 64 };
    stage.drawn.background = black;
    var coverage: [16]u8 = undefined;
    for (&coverage, 0..) |*texel, index| texel.* = @intCast(index * 16 + 15);
    const source: scene.AtlasRect = .{ .x = 8, .y = 8, .w = 4, .h = 4 };
    try stage.upload(.a8, 0, source, &coverage);
    try stage.add(.{ .clip = everything }, &.{
        .glyph(.{ .x = 60, .y = 10, .w = 4, .h = 4 }, source, 0, white),
        .quad(.{ .rect = .{ .x = 60, .y = 60, .w = 4, .h = 4 }, .background = orange }),
    });
    var picture = try stage.draw();
    defer picture.deinit();

    // Every pixel shows one texel, and none shows a mix of two.
    for (coverage, 0..) |texel, index| {
        const x: u32 = @intCast(index % 4);
        const y: u32 = @intCast(index / 4);
        try picture.expect(60 + x, 10 + y, .{ .r = texel, .g = texel, .b = texel, .a = 255 });
    }
    try picture.expect(59, 60, black);
    try picture.expect(60, 60, orange);
    try picture.expect(63, 63, orange);
    // The pixels the scene was not laid out for hold the background.
    try picture.expect(64, 62, black);
    try picture.expect(62, 64, black);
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

test "a steady draw asks neither its allocator nor its io's for anything" {
    var failing: testing.FailingAllocator = .init(gpa, .{});
    // The worker runs on an io of its own, so that a task started for each
    // frame, which takes memory from the io's allocator, would show too.
    var io_failing: testing.FailingAllocator = .init(gpa, .{});
    var threaded: std.Io.Threaded = .init(io_failing.allocator(), .{});
    defer threaded.deinit();
    var renderer: Renderer = try .init(failing.allocator(), threaded.io(), try test_context.get(), .headless, .{ 16, 16 });
    defer renderer.deinit();
    var drawn: scene.Scene = .empty;
    defer drawn.deinit(gpa);
    drawn.viewport = .{ .w = 16, .h = 16 };
    try drawn.segments.append(gpa, .{});
    try drawn.segments.items[0].records.append(gpa, .quad(.{ .rect = .{ .w = 8, .h = 8 }, .background = orange }));
    try drawn.placements.append(gpa, .{ .clip = everything });
    try drawn.items.append(gpa, .{ .segment = 0, .first = 0, .len = 1, .placement = 0 });
    const cold = failing.allocations;
    const io_cold = io_failing.allocations;
    // One draw for each frame in flight warms both.
    for (0..2) |_| try renderer.draw(&drawn);
    // The counts below would see an allocation: the first draw starts the
    // worker, which takes memory from the io.
    try testing.expect(failing.allocations > cold);
    try testing.expect(io_failing.allocations > io_cold);

    const warm = failing.allocations;
    const io_warm = io_failing.allocations;
    for (0..4) |_| {
        drawn.damageAll();
        try renderer.draw(&drawn);
    }
    try renderer.resize(.{ 8, 8 });
    drawn.segments.items[0].records.items[0].color = blue;
    drawn.segments.items[0].generation +%= 1;
    try renderer.draw(&drawn);
    try renderer.waitIdle();
    try testing.expectEqual(warm, failing.allocations);
    try testing.expectEqual(io_warm, io_failing.allocations);
}

test "the scene may change as soon as draw returns" {
    var stage: Stage = try .init(.{ 32, 16 });
    defer stage.deinit();
    stage.drawn.background = navy;
    const source: scene.AtlasRect = .{ .x = 40, .y = 40, .w = 4, .h = 4 };
    try stage.upload(.a8, 0, source, &@as([16]u8, @splat(0xff)));
    try stage.add(.{ .clip = everything, .offset = .{ .x = 2 } }, &.{
        .quad(.{ .rect = .{ .w = 8, .h = 8 }, .background = orange }),
        .glyph(.{ .x = 16, .y = 4, .w = 4, .h = 4 }, source, 0, white),
    });
    try stage.renderer.draw(&stage.drawn);

    // What the core does as it builds the next frame: it rewrites everything
    // the renderer reads of the scene, and gives back the memory of the
    // lists it empties.
    stage.drawn.background = black;
    stage.drawn.scale = 2;
    stage.drawn.segments.items[0].records.items[0].color = blue;
    stage.drawn.segments.items[0].generation +%= 1;
    stage.drawn.placements.items[0] = .{ .clip = .{ .w = 1, .h = 1 }, .offset = .{ .x = 20 } };
    stage.drawn.items.clearAndFree(gpa);
    try stage.drawn.items.append(gpa, .{ .segment = 0, .first = 1, .len = 1, .placement = 0 });
    stage.drawn.uploads.clearAndFree(gpa);
    stage.drawn.upload_bytes.clearAndFree(gpa);

    var picture: Picture = .{ .pixels = try stage.renderer.readPixels(gpa), .width = 32 };
    defer picture.deinit();
    try picture.expect(1, 4, navy);
    try picture.expect(2, 4, orange);
    try picture.expect(9, 7, orange);
    try picture.expect(10, 4, navy);
    try picture.expect(18, 4, white);
    try picture.expect(21, 7, white);
    try picture.expect(22, 4, navy);
    try picture.expect(31, 15, navy);
}

test "a renderer whose io runs nothing concurrently draws all the same" {
    var single: std.Io.Threaded = .init_single_threaded;
    var stage: Stage = .{ .renderer = try .init(gpa, single.io(), try test_context.get(), .headless, .{ 16, 8 }) };
    defer stage.deinit();
    stage.drawn.viewport = .{ .w = 16, .h = 8 };
    stage.drawn.background = navy;
    try stage.add(.{ .clip = everything }, &.{.quad(.{ .rect = .{ .x = 4, .w = 8, .h = 8 }, .background = orange })});
    for (0..3) |_| {
        var picture = try stage.draw();
        defer picture.deinit();
        try picture.expect(3, 4, navy);
        try picture.expect(4, 4, orange);
        try picture.expect(11, 4, orange);
        try picture.expect(12, 4, navy);
    }
}

test "a draw copies only the segments that changed" {
    var stage: Stage = try .init(.{ 32, 8 });
    defer stage.deinit();
    stage.drawn.background = black;
    for (0..3) |index| {
        const x: f32 = @floatFromInt(index * 8);
        try stage.add(.{ .clip = everything }, &.{
            .quad(.{ .rect = .{ .x = x, .w = 4, .h = 8 }, .background = red }),
            .quad(.{ .rect = .{ .x = x + 4, .w = 4, .h = 8 }, .background = green }),
        });
    }
    // The first draw of each frame in flight copies everything.
    for (0..2) |_| {
        var picture = try stage.draw();
        defer picture.deinit();
        try testing.expectEqual(6, stage.renderer.stats.records_uploaded);
        try picture.expect(12, 4, green);
    }
    {
        var picture = try stage.draw();
        defer picture.deinit();
        try testing.expectEqual(0, stage.renderer.stats.records_uploaded);
        try picture.expect(12, 4, green);
    }

    // The middle segment changes. Each frame in flight copies it once.
    const middle = &stage.drawn.segments.items[1];
    middle.records.items[1].color = blue;
    middle.generation +%= 1;
    for ([_]usize{ 2, 2, 0, 0 }) |expected| {
        var picture = try stage.draw();
        defer picture.deinit();
        try testing.expectEqual(expected, stage.renderer.stats.records_uploaded);
        try picture.expect(4, 4, green);
        try picture.expect(12, 4, blue);
        try picture.expect(20, 4, green);
    }

    // A segment that grows past its run moves, and the others stay.
    try stage.drawn.segments.items[0].records.append(gpa, .quad(.{ .rect = .{ .x = 24, .w = 8, .h = 8 }, .background = white }));
    stage.drawn.segments.items[0].generation +%= 1;
    stage.drawn.items.items[0].len = 3;
    for ([_]usize{ 3, 3, 0 }) |expected| {
        var picture = try stage.draw();
        defer picture.deinit();
        try testing.expectEqual(expected, stage.renderer.stats.records_uploaded);
        try picture.expect(0, 4, red);
        // The middle segment's first record, which a grown copy that did
        // not move would write over.
        try picture.expect(8, 4, red);
        try picture.expect(12, 4, blue);
        try picture.expect(20, 4, green);
        // The record the first segment gained, past the third segment.
        try picture.expect(28, 4, white);
    }
}

test "unpremultiply gives the picture straight alpha" {
    var stage: Stage = try .init(.{ 4, 1 });
    defer stage.deinit();
    try stage.add(.{ .clip = everything }, &.{
        .quad(.{ .rect = .{ .w = 1, .h = 1 }, .background = orange }),
        .quad(.{ .rect = .{ .x = 1, .w = 1, .h = 1 }, .background = .rgba(0xff800080) }),
        .quad(.{ .rect = .{ .x = 2, .w = 1, .h = 1 }, .background = .rgba(0xff800040) }),
    });
    var picture = try stage.draw();
    defer picture.deinit();
    // Half of orange is stored as half of each channel.
    try picture.expectNear(1, 0, .{ .r = 128, .g = 64, .b = 0, .a = 128 }, 1);

    Renderer.unpremultiply(picture.pixels);
    try picture.expect(0, 0, orange);
    // A channel stored in few steps comes back to within one of them.
    try picture.expectNear(1, 0, .rgba(0xff800080), 2);
    try picture.expectNear(2, 0, .rgba(0xff800040), 4);
    try picture.expect(3, 0, .transparent);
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

/// A window of the core on the testing backend, whose scene two renderers
/// draw: `partial` draws only the damage, as a window's renderer does, and
/// `whole` draws all of every frame.
const Pair = struct {
    window: zui.testing.Window,
    partial: Renderer,
    whole: Renderer,

    fn init(pair: *Pair, comptime Root: type, props: Root.Props, options: zui.testing.Window.Options) !void {
        var damaged = options;
        damaged.has_damage = true;
        pair.window = try .init(gpa, testing.io, Root, props, damaged);
        errdefer pair.window.deinit();
        const size = pair.window.core.scene.pixelSize();
        pair.partial = try .init(gpa, testing.io, try test_context.get(), .headless, size);
        errdefer pair.partial.deinit();
        pair.whole = try .init(gpa, testing.io, try test_context.get(), .headless, size);
        try pair.frame();
    }

    fn deinit(pair: *Pair) void {
        pair.whole.deinit();
        pair.partial.deinit();
        pair.window.deinit();
    }

    /// Hands the window an event and draws the frames it asks for.
    fn act(pair: *Pair, event: zui.input.Event) !void {
        try pair.window.dispatch(event);
        while (pair.window.needsFrame()) try pair.frame();
    }

    /// Draws one frame as `Window.frame` does, with both renderers, and
    /// fails unless the two pictures are the same.
    fn frame(pair: *Pair) !void {
        const core = &pair.window.core;
        if (!try core.update(&pair.window.text)) return;
        try pair.partial.draw(&core.scene);
        pair.whole.is_kept = false;
        try pair.whole.draw(&core.scene);
        core.scene.uploads.clearRetainingCapacity();
        core.scene.upload_bytes.clearRetainingCapacity();
        core.scene.damage.clear();

        const partial = try pair.partial.readPixels(gpa);
        defer gpa.free(partial);
        const whole = try pair.whole.readPixels(gpa);
        defer gpa.free(whole);
        try testing.expectEqualSlices(u8, whole, partial);
    }
};

const Ui = zui.Ui;

/// A label over a button with looks, and a list that scrolls, whose rows
/// have a hover look and every other one is a view of its own.
const Panel = struct {
    pub const Props = struct { cells: *const [4]u8, clicks: *u32, fade: *const f32 };

    pub fn render(_: *Panel, ui: *Ui, props: Props) !void {
        // A translucent page, so that drawing a pixel twice shows.
        const page = ui.open(.{ .width = .fill, .height = .fill, .gap = 6, .padding = .all(5), .background = .rgba(0x14161ac0) });
        defer ui.close(page);
        ui.print("Clicked {d} times", .{props.clicks.*}, .{ .size = 12, .color = .rgb(0xe6e9ef) });
        const button = ui.open(.{
            .id = .named("increment"),
            .padding = .symmetric(8, 4),
            .background = .rgb(0x3e63dd),
            .border = .{ .widths = .all(2), .color = .rgb(0x3e63dd) },
            .radius = .all(4),
            .shadow = .{ .offset = .{ .x = 1, .y = 2.5 }, .blur = 5, .spread = 0.5, .color = .rgba(0x000000a0) },
            .hover = .{ .background = .rgb(0x30a46c), .shadow_color = .rgba(0x30a46c80) },
            .active = .{ .background = .rgb(0xe5484d) },
            .clickable = true,
        });
        ui.write("Add", .{ .size = 12, .color = .rgb(0xffffff) });
        if (ui.wasClicked(button)) props.clicks.* += 1;
        ui.close(button);
        const strip = ui.open(.{ .direction = .row, .gap = 2, .opacity = props.fade.* });
        for (props.cells, 0..) |color, i| _ = ui.mount(Cell, .{ .color = color }, .{ .id = .index(i) });
        ui.close(strip);
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .fill, .padding = .all(2), .border = .{ .widths = .all(1), .color = .rgb(0x303030) }, .radius = .all(3) });
        defer ui.close(list);
        for (0..12) |i| {
            if (i % 2 == 0) {
                ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 13.5 }, .radius = .all(2), .background = .rgb(0x202830), .hover = .{ .background = .rgb(0x405060) }, .clickable = true }));
            } else {
                _ = ui.mount(Row, .{}, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = 13.5 } });
            }
        }
    }

    const Cell = struct {
        pub const Props = struct { color: u8 };

        pub fn render(_: *Cell, ui: *Ui, props: Cell.Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = 11 }, .height = .{ .fixed = 7 }, .radius = .all(1.5), .background = .rgb(@as(u24, props.color) * 0x010101) }));
        }
    };

    const Row = struct {
        pub const Props = struct {};

        pub fn render(_: *Row, ui: *Ui, _: Row.Props) !void {
            ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x504030), .border = .{ .widths = .all(1), .color = .rgb(0x806040) }, .hover = .{ .background = .rgb(0x605040) }, .clickable = true }));
        }
    };
};

test "partial frames draw the picture a whole redraw draws, at scale 1 and 2" {
    for ([_]f32{ 1, 2 }) |scale| {
        var cells: [4]u8 = .{ 0x40, 0x60, 0x80, 0xa0 };
        var clicks: u32 = 0;
        var fade: f32 = 1;
        var pair: Pair = undefined;
        try pair.init(Panel, .{ .cells = &cells, .clicks = &clicks, .fade = &fade }, .{ .size = .{ .w = 120, .h = 110 }, .scale = scale });
        defer pair.deinit();
        const size = pair.window.core.scene.pixelSize();
        try testing.expectEqual(@as(u64, size[0]) * size[1], try pair.partial.pixelsDrawn());

        // The pointer comes onto the button, presses, leaves, and clicks,
        // which writes the label anew with another glyph.
        const button: zui.geometry.Point = .{ .x = 14, .y = 26 };
        try pair.act(.{ .pointer_move = button });
        const hovered = try pair.partial.pixelsDrawn();
        try testing.expect(hovered > 0 and hovered < @as(u64, size[0]) * size[1] / 4);
        try pair.act(.{ .pointer_button = .{ .position = button, .button = .left, .pressed = true } });
        try pair.act(.{ .pointer_move = .{ .x = 100, .y = 5 } });
        try pair.act(.{ .pointer_move = button });
        try pair.act(.{ .pointer_button = .{ .position = button, .button = .left, .pressed = false } });
        try testing.expectEqual(1, clicks);

        // One cell changes, and then another.
        cells[1] = 0xf0;
        pair.window.invalidate();
        while (pair.window.needsFrame()) try pair.frame();
        cells[3] = 0x10;
        pair.window.invalidate();
        while (pair.window.needsFrame()) try pair.frame();
        // The cells fade as a whole, and their own records stand.
        fade = 0.5;
        pair.window.invalidate();
        while (pair.window.needsFrame()) try pair.frame();

        // The list scrolls under a pointer that stands on it, by amounts
        // that do not land on whole pixels.
        const in_list: zui.geometry.Point = .{ .x = 60, .y = 80 };
        try pair.act(.{ .pointer_move = in_list });
        for ([_]f32{ 7.25, 13, 3.5, -9 }) |dy| {
            try pair.act(.{ .scroll = .{ .position = in_list, .delta = .{ .y = dy } } });
        }
        try pair.act(.pointer_leave);
    }
}

test "a draw of a scene with no damage draws nothing" {
    var cells: [4]u8 = @splat(0x40);
    var clicks: u32 = 0;
    var fade: f32 = 1;
    var pair: Pair = undefined;
    try pair.init(Panel, .{ .cells = &cells, .clicks = &clicks, .fade = &fade }, .{ .size = .{ .w = 120, .h = 110 } });
    defer pair.deinit();
    const before = try pair.partial.readPixels(gpa);
    defer gpa.free(before);
    try pair.partial.draw(&pair.window.core.scene);
    try testing.expectEqual(0, try pair.partial.pixelsDrawn());
    const after = try pair.partial.readPixels(gpa);
    defer gpa.free(after);
    try testing.expectEqualSlices(u8, before, after);
}

test "a headless renderer presents nothing, so no present carries what a platform asked of the next commit" {
    var stage: Stage = try .init(.{ 8, 4 });
    defer stage.deinit();
    stage.drawn.background = navy;
    var picture = try stage.draw();
    defer picture.deinit();
    try picture.expect(0, 0, navy);
    try testing.expect(!stage.renderer.takePresent());
    try testing.expect(!stage.renderer.takeMissedPresent());
}
