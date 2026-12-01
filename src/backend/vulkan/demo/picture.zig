//! The picture the demo draws: one of everything the renderer does, laid out
//! so that a screenshot shows whether each part worked.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const Color = zui.geometry.Color;
const Rect = zui.geometry.Rect;
const Size = zui.geometry.Size;
const scene = zui.scene;

const disk: scene.AtlasRect = .{ .x = 16, .y = 16, .w = 64, .h = 64 };
const disk_page = 1;
const tiles: scene.AtlasRect = .{ .x = 128, .y = 32, .w = 64, .h = 64 };
const tiles_page = 2;

const palette = [_]Color{ .rgb(0xe06c75), .rgb(0xe5c07b), .rgb(0x98c379), .rgb(0x56b6c2), .rgb(0x61afef), .rgb(0xc678dd) };

/// Replaces `drawn` with the demo picture for a window `size` logical pixels
/// large. `progress`, from 0 to 1, moves the one part that moves.
/// `with_uploads` adds the texels of the two atlas bitmaps, which the first
/// draw of a renderer needs.
pub fn build(gpa: Allocator, drawn: *scene.Scene, size: Size, progress: f32, with_uploads: bool) !void {
    drawn.deinit(gpa);
    drawn.* = .empty;
    drawn.viewport = size;
    drawn.background = .rgb(0x282c34);
    const window: Rect = .{ .w = size.w, .h = size.h };

    if (with_uploads) {
        try uploadDisk(gpa, drawn);
        try uploadTiles(gpa, drawn);
    }

    // A row of opaque rectangles, each in a color of its own.
    var swatches: [palette.len]scene.Record = undefined;
    for (&swatches, palette, 0..) |*record, color, index| {
        record.* = .quad(.{ .rect = .{ .x = 40 + 110 * @as(f32, @floatFromInt(index)), .y = 40, .w = 100, .h = 100 }, .background = color });
    }
    try add(gpa, drawn, .{ .clip = window }, &swatches);

    // Later records over earlier ones, each half transparent.
    try add(gpa, drawn, .{ .offset = .{ .x = 40, .y = 180 }, .clip = window }, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 160, .h = 160 }, .background = .rgba(0xe06c7580) }),
        .quad(.{ .rect = .{ .x = 80, .y = 40, .w = 160, .h = 160 }, .background = .rgba(0x98c37980) }),
        .quad(.{ .rect = .{ .x = 160, .y = 80, .w = 160, .h = 160 }, .background = .rgba(0x61afef80) }),
    });

    // One rectangle as large as the window, cut down by its clip.
    try add(gpa, drawn, .{ .clip = .{ .x = 420, .y = 180, .w = 200, .h = 120 } }, &.{
        .quad(.{ .rect = window, .background = .rgb(0xd19a66) }),
    });

    // The same segment four times, fading.
    const fading: scene.Record = .quad(.{ .rect = .{ .w = 100, .h = 100 }, .background = .rgb(0xffffff) });
    for ([_]f32{ 1, 0.75, 0.5, 0.25 }, 0..) |opacity, index| {
        try add(gpa, drawn, .{
            .offset = .{ .x = 720 + 110 * @as(f32, @floatFromInt(index)), .y = 40 },
            .clip = window,
            .opacity = opacity,
        }, &.{fading});
    }

    // Coverage from the `a8` atlas in each color, at its own size and doubled.
    var glyphs: [palette.len + 1]scene.Record = undefined;
    for (glyphs[0..palette.len], palette, 0..) |*record, color, index| {
        record.* = .glyph(.{ .x = 40 + 74 * @as(f32, @floatFromInt(index)), .y = 460, .w = 64, .h = 64 }, disk, disk_page, color);
    }
    glyphs[palette.len] = .glyph(.{ .x = 500, .y = 430, .w = 128, .h = 128 }, disk, disk_page, .rgb(0xffffff));
    try add(gpa, drawn, .{ .clip = window }, &glyphs);

    // Texels from the `rgba8` atlas: as they are, tinted, and doubled.
    try add(gpa, drawn, .{ .clip = window }, &.{
        .image(.{ .x = 720, .y = 180, .w = 64, .h = 64 }, tiles, tiles_page, .rgb(0xffffff)),
        .image(.{ .x = 800, .y = 180, .w = 64, .h = 64 }, tiles, tiles_page, .rgb(0xe5c07b)),
        .image(.{ .x = 880, .y = 180, .w = 128, .h = 128 }, tiles, tiles_page, .rgb(0xffffff)),
    });

    // The part that moves: a bar that crosses the bottom of the window.
    try add(gpa, drawn, .{ .offset = .{ .x = progress * (size.w - 240), .y = size.h - 80 }, .clip = window }, &.{
        .quad(.{ .rect = .{ .w = 240, .h = 40 }, .background = .rgb(0x98c379) }),
    });
}

/// Adds a segment that holds `records` and an item that draws all of it with
/// `placement`.
fn add(gpa: Allocator, drawn: *scene.Scene, placement: scene.Placement, records: []const scene.Record) !void {
    var segment: scene.Segment = .{};
    errdefer segment.records.deinit(gpa);
    try segment.records.appendSlice(gpa, records);
    try drawn.segments.append(gpa, segment);
    errdefer _ = drawn.segments.pop();
    try drawn.placements.append(gpa, placement);
    errdefer _ = drawn.placements.pop();
    try drawn.items.append(gpa, .{
        .segment = @intCast(drawn.segments.items.len - 1),
        .first = 0,
        .len = @intCast(records.len),
        .placement = @intCast(drawn.placements.items.len - 1),
    });
}

fn upload(gpa: Allocator, drawn: *scene.Scene, format: scene.AtlasFormat, page: u16, rect: scene.AtlasRect, texels: []const u8) !void {
    try drawn.uploads.append(gpa, .{
        .format = format,
        .page = page,
        .rect = rect,
        .start = @intCast(drawn.upload_bytes.items.len),
    });
    errdefer _ = drawn.uploads.pop();
    try drawn.upload_bytes.appendSlice(gpa, texels);
}

/// A disk whose edge fades over two texels, as a glyph's does.
fn uploadDisk(gpa: Allocator, drawn: *scene.Scene) !void {
    var texels: [@as(usize, disk.w) * disk.h]u8 = undefined;
    for (&texels, 0..) |*texel, index| {
        const x: f32 = @floatFromInt(index % disk.w);
        const y: f32 = @floatFromInt(index / disk.w);
        const distance = @sqrt((x - 31.5) * (x - 31.5) + (y - 31.5) * (y - 31.5));
        texel.* = @round(255 * std.math.clamp((30 - distance) / 2, 0, 1));
    }
    try upload(gpa, drawn, .a8, disk_page, disk, &texels);
}

/// Eight by eight tiles of two colors, with one transparent corner.
fn uploadTiles(gpa: Allocator, drawn: *scene.Scene) !void {
    var texels: [@as(usize, tiles.w) * tiles.h * 4]u8 = undefined;
    for (0..@as(usize, tiles.w) * tiles.h) |index| {
        const x = index % tiles.w;
        const y = index / tiles.w;
        const color: Color = if (x >= 48 and y >= 48)
            .transparent
        else if ((x / 8 + y / 8) % 2 == 0)
            .rgb(0x61afef)
        else
            .rgb(0xc678dd);
        texels[index * 4 ..][0..4].* = .{ color.r, color.g, color.b, color.a };
    }
    try upload(gpa, drawn, .rgba8, tiles_page, tiles, &texels);
}
