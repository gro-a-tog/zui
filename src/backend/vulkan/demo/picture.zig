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
/// large, at `scale` device pixels for each of them. `progress`, from 0 to
/// 1, moves the one part that moves. `with_uploads` adds the texels of the
/// two atlas bitmaps, which the first draw of a renderer needs.
///
/// Every segment gets `generation`. A renderer keeps a copy of a segment
/// until its generation changes, so a caller that builds the picture again
/// passes a new one. `io` runs the core that paints the part an app would
/// declare.
pub fn build(gpa: Allocator, io: std.Io, drawn: *scene.Scene, size: Size, scale: f32, progress: f32, with_uploads: bool, generation: u32) !void {
    drawn.deinit(gpa);
    drawn.* = .empty;
    drawn.viewport = size;
    drawn.scale = scale;
    drawn.background = .rgb(0x282c34);
    const window: Rect = .{ .w = size.w, .h = size.h };

    if (with_uploads) {
        try uploadDisk(gpa, drawn);
        try uploadTiles(gpa, drawn);
    }

    // A row of opaque rectangles, each in a color of its own and rounder
    // than the one before, from square corners to a disk.
    var swatches: [palette.len]scene.Record = undefined;
    for (&swatches, palette, 0..) |*record, color, index| {
        const step: f32 = @floatFromInt(index);
        record.* = .quad(.{
            .rect = .{ .x = 40 + 110 * step, .y = 40, .w = 100, .h = 100 },
            .background = color,
            .corner_radii = .all(10 * step),
        });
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

    // Borders and corners: a card, a wide translucent border, a width for
    // each side and a radius for each corner, a pill, a ring, two hairlines,
    // and a rounded rectangle that lies between pixels.
    const ink: Color = .rgb(0xabb2bf);
    const card: Color = .rgb(0x21252b);
    try add(gpa, drawn, .{ .offset = .{ .x = 720, .y = 340 }, .clip = window }, &.{
        .quad(.{ .rect = .{ .w = 200, .h = 120 }, .background = card, .border_color = ink, .border_widths = .all(2), .corner_radii = .all(12) }),
        .quad(.{ .rect = .{ .x = 220, .w = 140, .h = 120 }, .background = .rgb(0x61afef), .border_color = .rgba(0xffffff80), .border_widths = .all(10), .corner_radii = .all(24) }),
        .quad(.{
            .rect = .{ .x = 380, .w = 140, .h = 120 },
            .background = card,
            .border_color = .rgb(0xe5c07b),
            .border_widths = .{ .top = 2, .right = 6, .bottom = 10, .left = 14 },
            .corner_radii = .{ .top_right = 12, .bottom_right = 24, .bottom_left = 48 },
        }),
        .quad(.{ .rect = .{ .y = 140, .w = 200, .h = 40 }, .background = .rgb(0x98c379), .border_color = card, .border_widths = .all(1), .corner_radii = .all(100) }),
        .quad(.{ .rect = .{ .x = 220, .y = 140, .w = 80, .h = 80 }, .border_color = .rgb(0xe06c75), .border_widths = .all(4), .corner_radii = .all(40) }),
        .quad(.{ .rect = .{ .x = 320, .y = 140, .w = 1, .h = 80 }, .background = ink }),
        .quad(.{ .rect = .{ .x = 330.25, .y = 140, .w = 0.5, .h = 80 }, .background = ink }),
        .quad(.{ .rect = .{ .x = 380.5, .y = 140.5, .w = 139, .h = 79 }, .background = .rgb(0xc678dd), .corner_radii = .all(8.5) }),
    });

    // Shadows and gradients: a card on a soft shadow, a sharp shadow, a
    // horizontal and a diagonal gradient, and a gradient pill with a border.
    try add(gpa, drawn, .{ .offset = .{ .x = 400, .y = 330 }, .clip = window }, &.{
        .shadow(.{ .rect = .{ .x = 0, .y = 6, .w = 80, .h = 60 }, .corner_radii = .all(10), .blur = 16, .color = .rgba(0x000000c0) }),
        .quad(.{ .rect = .{ .w = 80, .h = 60 }, .background = .rgb(0xdcdfe4), .corner_radii = .all(8) }),
        .shadow(.{ .rect = .{ .x = 104, .y = 4, .w = 56, .h = 56 }, .corner_radii = .all(28), .color = .rgb(0x000000) }),
        .gradient(.{ .rect = .{ .x = 100, .y = 0, .w = 56, .h = 56 }, .corner_radii = .all(28) }, .{ .angle = 135, .from = .rgb(0xe5c07b), .to = .rgb(0xe06c75) }),
        .gradient(.{ .rect = .{ .x = 180, .y = 0, .w = 110, .h = 26 }, .corner_radii = .all(4) }, .{ .angle = 90, .from = .rgb(0x61afef), .to = .rgb(0xc678dd) }),
        .gradient(.{ .rect = .{ .x = 180, .y = 34, .w = 110, .h = 26 }, .border_color = ink, .border_widths = .all(2), .corner_radii = .all(13) }, .{ .from = .rgb(0x98c379), .to = .rgba(0x56b6c240) }),
    });

    try addDeclared(gpa, io, drawn, .{ .x = 40, .y = 570 }, window);

    // The part that moves: a pill that crosses the bottom of the window.
    try add(gpa, drawn, .{ .offset = .{ .x = progress * (size.w - 240), .y = size.h - 80 }, .clip = window }, &.{
        .quad(.{ .rect = .{ .w = 240, .h = 40 }, .background = .rgb(0x98c379), .border_color = ink, .border_widths = .all(2), .corner_radii = .all(20) }),
    });

    for (drawn.segments.items) |*segment| segment.generation = generation;
    // The picture moves as a whole, and is drawn whole.
    drawn.damageAll();
}

/// A row as an app declares it, which the core lays out and paints: cards
/// on shadows of three blurs, a gradient button with a hover look, and a
/// panel at half opacity that holds a gradient and a mounted view.
const Declared = struct {
    pub const Props = struct {};

    pub fn render(_: *Declared, ui: *zui.Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .gap = 24, .align_cross = .center });
        defer ui.close(row);
        for ([_]f32{ 2, 8, 20 }, 0..) |blur, index| {
            ui.close(ui.open(.{
                .id = .index(index),
                .width = .{ .fixed = 80 },
                .height = .{ .fixed = 40 },
                .background = .rgb(0x3b4252),
                .radius = .all(6),
                .shadow = .{ .offset = .{ .y = blur / 2 }, .blur = blur, .color = .rgba(0x000000d0) },
            }));
        }
        ui.close(ui.open(.{
            .width = .{ .fixed = 120 },
            .height = .{ .fixed = 36 },
            .radius = .all(18),
            .border = .{ .widths = .all(1), .color = .rgba(0xffffff60) },
            .gradient = .{ .angle = 180, .from = .rgb(0x61afef), .to = .rgb(0x3b6fd0) },
            .shadow = .{ .offset = .{ .y = 3 }, .blur = 8, .color = .rgba(0x3b6fd0a0) },
            .hover = .{ .gradient = .{ .angle = 180, .from = .rgb(0x7cc0f5), .to = .rgb(0x4a80e0) } },
        }));
        const panel = ui.open(.{ .direction = .row, .opacity = 0.5, .padding = .all(6), .gap = 6, .background = .rgb(0xabb2bf), .radius = .all(6) });
        defer ui.close(panel);
        ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 32 }, .radius = .all(4), .gradient = .{ .angle = 90, .from = .rgb(0xe06c75), .to = .rgb(0xe5c07b) } }));
        _ = ui.mount(Swatch, .{}, .{});
    }
};

/// A view of one green square, which takes the opacity of the panel that
/// mounts it through its placement.
const Swatch = struct {
    pub const Props = struct {};

    pub fn render(_: *Swatch, ui: *zui.Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .{ .fixed = 32 }, .height = .{ .fixed = 32 }, .radius = .all(4), .background = .rgb(0x98c379) }));
    }
};

/// Lays out and paints `Declared` with the core, on the testing backend, and
/// adds what it painted to `drawn` at `origin`, cut by `clip`.
fn addDeclared(gpa: Allocator, io: std.Io, drawn: *scene.Scene, origin: zui.geometry.Point, clip: Rect) !void {
    var window: zui.testing.Window = try .init(gpa, io, Declared, .{}, .{ .size = .{ .w = 960, .h = 60 } });
    defer window.deinit();
    try window.frame();
    const painted = &window.core.scene;
    for (painted.items.items) |item| {
        const placement = painted.placements.items[item.placement];
        try add(gpa, drawn, .{
            .offset = .{ .x = origin.x + placement.offset.x, .y = origin.y + placement.offset.y },
            .clip = clip,
            .opacity = placement.opacity,
        }, painted.segments.items[item.segment].records.items[item.first..][0..item.len]);
    }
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
