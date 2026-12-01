//! Draws one frame with the software renderer and saves it as a PNG, to show
//! what each kind of record looks like and how a program gets a picture of a
//! scene with no GPU and no window.
//!
//! Run it from the repository root:
//!
//!     zig run --dep zui -Mroot=src/software/example.zig -Mzui=src/root.zig -- frame.png

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const AtlasRect = zui.scene.AtlasRect;
const Color = zui.geometry.Color;
const Placement = zui.scene.Placement;
const Record = zui.scene.Record;
const Scene = zui.scene.Scene;

/// The frame is 320 by 200 logical pixels, at two device pixels for each.
const viewport: zui.geometry.Size = .{ .w = 320, .h = 200 };
const scale = 2;
const everywhere: Placement = .{ .clip = .{ .w = viewport.w, .h = viewport.h } };

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) std.process.fatal("usage: {s} <file.png>", .{args[0]});

    var scene: Scene = .empty;
    defer scene.deinit(gpa);
    scene.viewport = viewport;
    scene.scale = scale;
    scene.background = .rgb(0x1e222a);
    try addQuads(gpa, &scene);
    try addGlyphs(gpa, &scene);
    try addImages(gpa, &scene);

    const size: [2]u32 = .{ viewport.w * scale, viewport.h * scale };
    var renderer: zui.software.Renderer = try .init(gpa, io, .headless, size);
    defer renderer.deinit();
    try renderer.draw(&scene);

    var file = try std.Io.Dir.cwd().createFile(io, args[1], .{});
    defer file.close(io);
    var buffer: [64 * 1024]u8 = undefined;
    var file_writer = file.writer(io, &buffer);
    try zui.software.png.write(&file_writer.interface, size[0], size[1], renderer.pixels());
    try file_writer.interface.flush();
}

/// Adds a segment that holds `records` and returns its index.
fn addSegment(gpa: Allocator, scene: *Scene, records: []const Record) !u32 {
    try scene.segments.ensureUnusedCapacity(gpa, 1);
    var segment: zui.scene.Segment = .{};
    try segment.records.appendSlice(gpa, records);
    scene.segments.appendAssumeCapacity(segment);
    return @intCast(scene.segments.items.len - 1);
}

/// Draws every record of a segment with `placement`.
fn addItem(gpa: Allocator, scene: *Scene, segment: u32, placement: Placement) !void {
    try scene.placements.append(gpa, placement);
    try scene.items.append(gpa, .{
        .segment = segment,
        .first = 0,
        .len = @intCast(scene.segments.items[segment].records.items.len),
        .placement = @intCast(scene.placements.items.len - 1),
    });
}

/// Adds texels to page 0 of an atlas, as the core does when it rasterizes.
fn addUpload(gpa: Allocator, scene: *Scene, format: zui.scene.AtlasFormat, rect: AtlasRect, texels: []const u8) !void {
    try scene.uploads.append(gpa, .{ .format = format, .page = 0, .rect = rect, .start = @intCast(scene.upload_bytes.items.len) });
    try scene.upload_bytes.appendSlice(gpa, texels);
}

fn addQuads(gpa: Allocator, scene: *Scene) !void {
    const shapes = try addSegment(gpa, scene, &.{
        // A panel behind everything else.
        .quad(.{
            .rect = .{ .x = 8, .y = 8, .w = 304, .h = 184 },
            .background = .rgb(0x282c34),
            .border_color = .rgb(0x3a4150),
            .border_widths = .all(1),
            .corner_radii = .all(12),
        }),
        // A plain rectangle.
        .quad(.{ .rect = .{ .x = 24, .y = 24, .w = 56, .h = 40 }, .background = .rgb(0x61afef) }),
        // Rounded corners and a border.
        .quad(.{
            .rect = .{ .x = 92, .y = 24, .w = 56, .h = 40 },
            .background = .rgb(0x98c379),
            .border_color = .rgb(0xe5c07b),
            .border_widths = .all(3),
            .corner_radii = .all(10),
        }),
        // A radius for each corner and a width for each side.
        .quad(.{
            .rect = .{ .x = 160, .y = 24, .w = 56, .h = 40 },
            .background = .rgb(0xc678dd),
            .border_color = .rgb(0xffffff),
            .border_widths = .{ .top = 1, .right = 2, .bottom = 4, .left = 6 },
            .corner_radii = .{ .top_left = 0, .top_right = 6, .bottom_right = 12, .bottom_left = 18 },
        }),
        // A radius past half the height makes a pill. Its border is
        // translucent, so the background shows through it.
        .quad(.{
            .rect = .{ .x = 228, .y = 24, .w = 68, .h = 40 },
            .background = .rgb(0xe06c75),
            .border_color = .rgba(0x00000066),
            .border_widths = .all(4),
            .corner_radii = .all(1000),
        }),
        // Three translucent circles, each over the ones before it.
        .quad(.{ .rect = .{ .x = 24, .y = 78, .w = 40, .h = 40 }, .background = .rgba(0xe06c75b3), .corner_radii = .all(20) }),
        .quad(.{ .rect = .{ .x = 46, .y = 78, .w = 40, .h = 40 }, .background = .rgba(0x98c379b3), .corner_radii = .all(20) }),
        .quad(.{ .rect = .{ .x = 35, .y = 96, .w = 40, .h = 40 }, .background = .rgba(0x61afefb3), .corner_radii = .all(20) }),
    });
    try addItem(gpa, scene, shapes, everywhere);

    // One segment drawn four times. Each placement moves it and fades it.
    const badge = try addSegment(gpa, scene, &.{
        .quad(.{
            .rect = .{ .x = 0, .y = 0, .w = 32, .h = 24 },
            .background = .rgb(0xe5c07b),
            .border_color = .rgb(0xffffff),
            .border_widths = .all(2),
            .corner_radii = .all(6),
        }),
    });
    for ([_]f32{ 1, 0.75, 0.5, 0.25 }, 0..) |opacity, index| {
        const x: f32 = @floatFromInt(104 + 40 * index);
        try addItem(gpa, scene, badge, .{ .offset = .{ .x = x, .y = 86 }, .clip = everywhere.clip, .opacity = opacity });
    }

    // A circle that its placement's clip cuts on the right and below.
    const disc = try addSegment(gpa, scene, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 56, .h = 56 }, .background = .rgb(0x56b6c2), .corner_radii = .all(28) }),
    });
    try addItem(gpa, scene, disc, .{ .offset = .{ .x = 266, .y = 78 }, .clip = .{ .x = 266, .y = 78, .w = 36, .h = 40 } });
}

/// The width and the height of one cell of a letter, in texels.
const cell = 6;
const letter_width = 5 * cell;
const letter_height = 7 * cell;

/// The letters z, u and i, a row of five cells at a time.
const letters = [_][7]u5{
    .{ 0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b10000, 0b11111 },
    .{ 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01110 },
    .{ 0b00100, 0b00000, 0b01100, 0b00100, 0b00100, 0b00100, 0b01110 },
};

/// The coverage of one letter, as a text stack would rasterize it.
fn letterCoverage(rows: [7]u5) [letter_width * letter_height]u8 {
    var coverage: [letter_width * letter_height]u8 = undefined;
    for (&coverage, 0..) |*texel, index| {
        const column = (index % letter_width) / cell;
        const row = index / letter_width / cell;
        const is_set = ((rows[row] >> @intCast(4 - column)) & 1) == 1;
        texel.* = if (is_set) 255 else 0;
    }
    return coverage;
}

const ring_size = 42;

/// A ring with soft edges, to show coverage between none and all.
fn ringCoverage() [ring_size * ring_size]u8 {
    var coverage: [ring_size * ring_size]u8 = undefined;
    for (&coverage, 0..) |*texel, index| {
        const x: f32 = @floatFromInt(index % ring_size);
        const y: f32 = @floatFromInt(index / ring_size);
        const from_center = @sqrt((x - 20.5) * (x - 20.5) + (y - 20.5) * (y - 20.5));
        const from_ring = @abs(from_center - 14) - 4;
        texel.* = @round(std.math.clamp(0.5 - from_ring, 0, 1) * 255);
    }
    return coverage;
}

fn addGlyphs(gpa: Allocator, scene: *Scene) !void {
    const colors = [_]Color{ .rgb(0x61afef), .rgb(0x98c379), .rgb(0xe5c07b) };
    var records: [letters.len + 1]Record = undefined;
    for (letters, colors, records[0..letters.len], 0..) |rows, color, *record, index| {
        const source: AtlasRect = .{ .x = @intCast(index * letter_width), .y = 0, .w = letter_width, .h = letter_height };
        try addUpload(gpa, scene, .a8, source, &letterCoverage(rows));
        // One texel for each device pixel.
        const x: f32 = @floatFromInt(24 + index * (letter_width / scale + 4));
        record.* = .glyph(.{ .x = x, .y = 150, .w = letter_width / scale, .h = letter_height / scale }, source, 0, color);
    }

    const ring: AtlasRect = .{ .x = 0, .y = letter_height, .w = ring_size, .h = ring_size };
    try addUpload(gpa, scene, .a8, ring, &ringCoverage());
    records[letters.len] = .glyph(.{ .x = 84, .y = 150, .w = ring_size / scale, .h = ring_size / scale }, ring, 0, .rgb(0xe06c75));

    try addItem(gpa, scene, try addSegment(gpa, scene, &records), everywhere);
}

const image_size = 16;

/// A small picture: red grows to the right, green grows downward, and every
/// other block of four texels is translucent.
fn imageTexels() [image_size * image_size * 4]u8 {
    var texels: [image_size * image_size * 4]u8 = undefined;
    for (0..image_size * image_size) |index| {
        const x = index % image_size;
        const y = index / image_size;
        const is_solid = (x / 4 + y / 4) % 2 == 0;
        texels[index * 4 ..][0..4].* = .{ @intCast(x * 17), @intCast(y * 17), 0x80, if (is_solid) 0xff else 0x60 };
    }
    return texels;
}

fn addImages(gpa: Allocator, scene: *Scene) !void {
    const source: AtlasRect = .{ .x = 0, .y = 0, .w = image_size, .h = image_size };
    try addUpload(gpa, scene, .rgba8, source, &imageTexels());
    const images = try addSegment(gpa, scene, &.{
        // One texel for each device pixel.
        .image(.{ .x = 124, .y = 150, .w = image_size / scale, .h = image_size / scale }, source, 0, .rgb(0xffffff)),
        // Six device pixels for each texel.
        .image(.{ .x = 144, .y = 130, .w = 48, .h = 48 }, source, 0, .rgb(0xffffff)),
        // The same, with a tint that keeps no blue.
        .image(.{ .x = 200, .y = 130, .w = 48, .h = 48 }, source, 0, .rgb(0xffff00)),
        // The same, with a tint that is half transparent.
        .image(.{ .x = 256, .y = 130, .w = 48, .h = 48 }, source, 0, .rgba(0xffffff80)),
    });
    try addItem(gpa, scene, images, everywhere);
}
