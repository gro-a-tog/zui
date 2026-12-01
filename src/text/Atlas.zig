//! Where each rasterized glyph sits in the atlas textures.
//!
//! The atlas packs glyph bitmaps into pages of `scene.atlas_page_size`, up to
//! `scene.atlas_max_pages` for each `scene.AtlasFormat`. It holds no texels.
//! A glyph it has not seen is rasterized by the text stack, and its texels go
//! to the scene as a `scene.AtlasUpload` for the renderer to copy.
//!
//! A page is a stack of shelves, and a shelf is a row of cells of one height.
//! A cell is the glyph's bitmap inside a border of one clear texel. The upload
//! carries the border, so a renderer that filters never reads a neighbor, nor
//! what the page held before `clear`.
//!
//! One atlas feeds one renderer, because the texels of a glyph are uploaded
//! once, to the scene that first asked for it.
//!
//! Icons share the pages with glyphs. A raster of an icon is keyed by its
//! document and its size in a map of its own, so a lookup of a glyph never
//! hashes an icon's key, nor the reverse.
//!
//! The container follows std/hash_map.zig: `empty`, and the allocator on each
//! call that needs one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const scene = @import("../scene.zig");
const text = @import("../text.zig");
const icon = @import("../icon.zig");
const Atlas = @This();

glyphs: std.AutoHashMapUnmanaged(text.GlyphKey, Glyph) = .empty,
icons: std.AutoHashMapUnmanaged(icon.Key, Glyph) = .empty,
sheets: std.EnumArray(scene.AtlasFormat, Sheet) = .initFill(.{}),
/// Holds one glyph's bitmap between the stack and the upload.
bitmap: std.ArrayList(u8) = .empty,
/// Changes whenever `clear` runs. A `Glyph` handed out under an earlier
/// generation, and any record made from one, no longer says where the glyph
/// is.
generation: u32 = 0,
/// How many times `get` and `getIcon` ran.
lookups: u64 = 0,

pub const empty: Atlas = .{};

/// The clear texels on each side of a glyph's bitmap.
pub const border = 1;

/// The widest and the tallest bitmap a page can hold.
pub const max_glyph_size = scene.atlas_page_size - 2 * border;

/// Where one glyph is, and how to place it against the pen.
pub const Glyph = struct {
    /// The texels of the bitmap, without its border. A glyph that draws
    /// nothing has an empty rectangle.
    rect: scene.AtlasRect,
    page: u16,
    format: scene.AtlasFormat,
    /// The offsets from the glyph's origin on the baseline to the bitmap's
    /// top-left corner, in device pixels, with y growing downward.
    bearing_x: i16,
    bearing_y: i16,

    pub fn isEmpty(glyph: Glyph) bool {
        return glyph.rect.w == 0 or glyph.rect.h == 0;
    }
};

const Shelf = struct {
    y: u16,
    height: u16,
    /// The first column to the right of the last cell.
    right: u16,
};

const Page = struct {
    shelves: std.ArrayList(Shelf) = .empty,
    /// The first row below the last shelf.
    bottom: u16 = 0,

    const Corner = struct { x: u16, y: u16 };

    /// Takes the shelf that wastes the least height. A shelf more than a
    /// quarter too tall is passed over for a new one while rows are left,
    /// since a short glyph in a tall shelf wastes the shelf for tall glyphs.
    fn place(page: *Page, gpa: Allocator, width: u16, height: u16) Allocator.Error!?Corner {
        var best: ?*Shelf = null;
        for (page.shelves.items) |*shelf| {
            if (shelf.height < height or scene.atlas_page_size - shelf.right < width) continue;
            if (best == null or shelf.height < best.?.height) best = shelf;
        }
        const has_rows_left = scene.atlas_page_size - page.bottom >= height;
        if (best) |shelf| {
            if (shelf.height - height <= height / 4 or !has_rows_left) {
                defer shelf.right += width;
                return .{ .x = shelf.right, .y = shelf.y };
            }
        }
        if (!has_rows_left) return null;
        try page.shelves.append(gpa, .{ .y = page.bottom, .height = height, .right = width });
        defer page.bottom += height;
        return .{ .x = 0, .y = page.bottom };
    }
};

/// The pages of one format.
const Sheet = struct {
    pages: [scene.atlas_max_pages]Page = @splat(.{}),
    /// How many of the pages are in use.
    page_count: u16 = 0,

    const Cell = struct { page: u16, x: u16, y: u16 };

    fn place(sheet: *Sheet, gpa: Allocator, width: u16, height: u16) Allocator.Error!?Cell {
        for (sheet.pages[0..sheet.page_count], 0..) |*page, index| {
            if (try page.place(gpa, width, height)) |corner| return .{ .page = @intCast(index), .x = corner.x, .y = corner.y };
        }
        if (sheet.page_count == sheet.pages.len) return null;
        const index = sheet.page_count;
        const corner = (try sheet.pages[index].place(gpa, width, height)).?;
        sheet.page_count += 1;
        return .{ .page = index, .x = corner.x, .y = corner.y };
    }

    fn clear(sheet: *Sheet) void {
        for (&sheet.pages) |*page| {
            page.shelves.clearRetainingCapacity();
            page.bottom = 0;
        }
        sheet.page_count = 0;
    }
};

pub fn deinit(atlas: *Atlas, gpa: Allocator) void {
    atlas.glyphs.deinit(gpa);
    atlas.icons.deinit(gpa);
    for (&atlas.sheets.values) |*sheet| {
        for (&sheet.pages) |*page| page.shelves.deinit(gpa);
    }
    atlas.bitmap.deinit(gpa);
    atlas.* = undefined;
}

/// Forgets every glyph and icon, starts every page over, and changes
/// `generation`.
pub fn clear(atlas: *Atlas) void {
    atlas.glyphs.clearRetainingCapacity();
    atlas.icons.clearRetainingCapacity();
    for (&atlas.sheets.values) |*sheet| sheet.clear();
    atlas.generation +%= 1;
}

/// Finds where a glyph sits. A glyph the atlas has not seen is rasterized
/// with `stack`, a pointer to a text stack, and its texels are appended to
/// `target` as an upload.
///
/// When no page has room, `get` calls `clear` first. Compare `generation`
/// before and after to learn that it did.
///
/// A glyph larger than `max_glyph_size` is kept as an empty one.
pub fn get(atlas: *Atlas, gpa: Allocator, stack: anytype, key: text.GlyphKey, target: *scene.Scene) !Glyph {
    atlas.lookups += 1;
    if (atlas.glyphs.get(key)) |glyph| return glyph;

    try atlas.glyphs.ensureUnusedCapacity(gpa, 1);
    atlas.bitmap.clearRetainingCapacity();
    const image: text.GlyphImage = try stack.rasterize(gpa, key, &atlas.bitmap);
    const glyph = try atlas.add(gpa, image, atlas.bitmap.items, target);
    // `add` may have cleared the map, which keeps its capacity.
    atlas.glyphs.putAssumeCapacity(key, glyph);
    return glyph;
}

/// Finds where icon `drawn` sits when it is rasterized `width` by `height`
/// device pixels. A raster the atlas has not seen is made with
/// `rasterizer`, a pointer to a type that declares `rasterizeIcon`, as
/// `icon.record` describes it, and its texels go to `target` as an upload.
///
/// It may call `clear` and keeps an icon too large for a page as an empty
/// one, as `get` does.
pub fn getIcon(atlas: *Atlas, gpa: Allocator, rasterizer: anytype, drawn: icon.Icon, width: u16, height: u16, target: *scene.Scene) !Glyph {
    atlas.lookups += 1;
    const key: icon.Key = .{ .id = drawn.id, .width = width, .height = height };
    if (atlas.icons.get(key)) |glyph| return glyph;

    try atlas.icons.ensureUnusedCapacity(gpa, 1);
    atlas.bitmap.clearRetainingCapacity();
    try rasterizer.rasterizeIcon(gpa, drawn, width, height, &atlas.bitmap);
    const image: text.GlyphImage = .{ .width = width, .height = height, .bearing_x = 0, .bearing_y = 0, .format = .a8 };
    const glyph = try atlas.add(gpa, image, atlas.bitmap.items, target);
    // `add` may have cleared the map, which keeps its capacity.
    atlas.icons.putAssumeCapacity(key, glyph);
    return glyph;
}

fn add(atlas: *Atlas, gpa: Allocator, image: text.GlyphImage, bitmap: []const u8, target: *scene.Scene) Allocator.Error!Glyph {
    const texel_bytes: usize = switch (image.format) {
        .a8 => 1,
        .rgba8 => 4,
    };
    assert(bitmap.len == @as(usize, image.width) * image.height * texel_bytes);
    const is_drawn = image.width > 0 and image.height > 0;
    if (!is_drawn or image.width > max_glyph_size or image.height > max_glyph_size) {
        return .{ .rect = .{}, .page = 0, .format = image.format, .bearing_x = 0, .bearing_y = 0 };
    }

    const width = image.width + 2 * border;
    const height = image.height + 2 * border;
    try target.uploads.ensureUnusedCapacity(gpa, 1);
    try target.upload_bytes.ensureUnusedCapacity(gpa, @as(usize, width) * height * texel_bytes);

    const sheet = atlas.sheets.getPtr(image.format);
    const cell = try sheet.place(gpa, width, height) orelse cell: {
        atlas.clear();
        break :cell (try sheet.place(gpa, width, height)).?;
    };

    const start = target.upload_bytes.items.len;
    const row_bytes = @as(usize, width) * texel_bytes;
    const texels = target.upload_bytes.addManyAsSliceAssumeCapacity(row_bytes * height);
    @memset(texels, 0);
    const bitmap_row_bytes = @as(usize, image.width) * texel_bytes;
    for (0..image.height) |row| {
        const from = bitmap[row * bitmap_row_bytes ..][0..bitmap_row_bytes];
        @memcpy(texels[(row + border) * row_bytes + border * texel_bytes ..][0..bitmap_row_bytes], from);
    }
    target.uploads.appendAssumeCapacity(.{
        .format = image.format,
        .page = cell.page,
        .rect = .{ .x = cell.x, .y = cell.y, .w = width, .h = height },
        .start = @intCast(start),
    });
    return .{
        .rect = .{ .x = cell.x + border, .y = cell.y + border, .w = image.width, .h = image.height },
        .page = cell.page,
        .format = image.format,
        .bearing_x = image.bearing_x,
        .bearing_y = image.bearing_y,
    };
}

/// A stand-in stack whose glyph is a box of the size its key asks for.
const Boxes = struct {
    rasterize_calls: usize = 0,

    /// The key of box number `id`, `width` by `height` texels.
    fn key(width: u16, height: u16, id: u16, format: scene.AtlasFormat) text.GlyphKey {
        return .{
            .font = @fromBackingInt(id),
            .glyph = (@as(u32, height) << 16) | width,
            .size = 0,
            .subpixel_x = @intCast(@backingInt(format)),
        };
    }

    pub fn rasterize(boxes: *Boxes, gpa: Allocator, k: text.GlyphKey, out: *std.ArrayList(u8)) Allocator.Error!text.GlyphImage {
        boxes.rasterize_calls += 1;
        const width: u16 = @truncate(k.glyph);
        const height: u16 = @truncate(k.glyph >> 16);
        const format: scene.AtlasFormat = @fromBackingInt(@as(u8, k.subpixel_x));
        const texel_bytes: usize = if (format == .a8) 1 else 4;
        try out.appendNTimes(gpa, 0xff, @as(usize, width) * height * texel_bytes);
        return .{ .width = width, .height = height, .bearing_x = 3, .bearing_y = -7, .format = format };
    }
};

fn overlaps(a: scene.AtlasRect, b: scene.AtlasRect) bool {
    return a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h;
}

test "a glyph is rasterized once and uploaded inside a clear border" {
    const gpa = std.testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var boxes: Boxes = .{};

    const first = try atlas.get(gpa, &boxes, Boxes.key(3, 2, 0, .a8), &target);
    try std.testing.expectEqual(scene.AtlasRect{ .x = 1, .y = 1, .w = 3, .h = 2 }, first.rect);
    try std.testing.expectEqual(0, first.page);
    try std.testing.expectEqual(3, first.bearing_x);
    try std.testing.expectEqual(-7, first.bearing_y);
    try std.testing.expect(!first.isEmpty());

    try std.testing.expectEqual(1, target.uploads.items.len);
    const upload = target.uploads.items[0];
    try std.testing.expectEqual(scene.AtlasFormat.a8, upload.format);
    try std.testing.expectEqual(scene.AtlasRect{ .x = 0, .y = 0, .w = 5, .h = 4 }, upload.rect);
    try std.testing.expectEqualSlices(u8, &.{
        0, 0,    0,    0,    0,
        0, 0xff, 0xff, 0xff, 0,
        0, 0xff, 0xff, 0xff, 0,
        0, 0,    0,    0,    0,
    }, target.upload_bytes.items[upload.start..]);

    const again = try atlas.get(gpa, &boxes, Boxes.key(3, 2, 0, .a8), &target);
    try std.testing.expectEqual(first, again);
    try std.testing.expectEqual(1, boxes.rasterize_calls);
    try std.testing.expectEqual(1, target.uploads.items.len);
    try std.testing.expectEqual(2, atlas.lookups);
}

test "each format has pages of its own, and a color texel is four bytes" {
    const gpa = std.testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var boxes: Boxes = .{};

    const gray = try atlas.get(gpa, &boxes, Boxes.key(4, 4, 0, .a8), &target);
    const color = try atlas.get(gpa, &boxes, Boxes.key(2, 1, 1, .rgba8), &target);
    try std.testing.expectEqual(scene.AtlasFormat.rgba8, color.format);
    try std.testing.expectEqual(scene.AtlasRect{ .x = 1, .y = 1, .w = 2, .h = 1 }, color.rect);
    try std.testing.expectEqual(gray.page, color.page);

    const upload = target.uploads.items[1];
    try std.testing.expectEqual(scene.AtlasFormat.rgba8, upload.format);
    try std.testing.expectEqual(scene.AtlasRect{ .x = 0, .y = 0, .w = 4, .h = 3 }, upload.rect);
    const texels = target.upload_bytes.items[upload.start..];
    try std.testing.expectEqual(4 * 3 * 4, texels.len);
    const clear_row: [16]u8 = @splat(0);
    const clear_texel: [4]u8 = @splat(0);
    const solid_texels: [8]u8 = @splat(0xff);
    try std.testing.expectEqualSlices(u8, &clear_row, texels[0..16]);
    try std.testing.expectEqualSlices(u8, &(clear_texel ++ solid_texels ++ clear_texel), texels[16..32]);
    try std.testing.expectEqualSlices(u8, &clear_row, texels[32..48]);
}

test "glyphs of many sizes stay inside their pages and never overlap" {
    const gpa = std.testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var boxes: Boxes = .{};
    var prng: std.Random.DefaultPrng = .init(0x7a7569);
    const random = prng.random();

    const count = 3000;
    var id: u16 = 0;
    while (id < count) : (id += 1) {
        const width = random.intRangeAtMost(u16, 1, 90);
        const height = random.intRangeAtMost(u16, 1, 120);
        const format: scene.AtlasFormat = if (random.boolean()) .a8 else .rgba8;
        const glyph = try atlas.get(gpa, &boxes, Boxes.key(width, height, id, format), &target);
        try std.testing.expectEqual(width, glyph.rect.w);
        try std.testing.expectEqual(height, glyph.rect.h);
    }
    try std.testing.expectEqual(0, atlas.generation);
    try std.testing.expectEqual(count, target.uploads.items.len);

    var page_count: u16 = 0;
    for (target.uploads.items, 0..) |upload, index| {
        page_count = @max(page_count, upload.page + 1);
        try std.testing.expect(upload.rect.x + upload.rect.w <= scene.atlas_page_size);
        try std.testing.expect(upload.rect.y + upload.rect.h <= scene.atlas_page_size);
        for (target.uploads.items[0..index]) |earlier| {
            if (earlier.format != upload.format or earlier.page != upload.page) continue;
            try std.testing.expect(!overlaps(earlier.rect, upload.rect));
        }
    }
    // About 1,500 cells of 47 by 62 texels for each format need more than
    // one page of 2,048 by 2,048 and less than two.
    try std.testing.expectEqual(2, page_count);
}

test "a full page opens the next, and a full atlas starts over with a new generation" {
    const gpa = std.testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var boxes: Boxes = .{};

    // A cell of half a page each way: four fill a page.
    const half = scene.atlas_page_size / 2 - 2 * border;
    const in_a_page = 4;
    var id: u16 = 0;
    while (id < in_a_page * scene.atlas_max_pages) : (id += 1) {
        const glyph = try atlas.get(gpa, &boxes, Boxes.key(half, half, id, .a8), &target);
        try std.testing.expectEqual(id / in_a_page, glyph.page);
    }
    try std.testing.expectEqual(0, atlas.generation);
    const small = try atlas.get(gpa, &boxes, Boxes.key(8, 8, 900, .rgba8), &target);
    try std.testing.expectEqual(0, small.page);
    try std.testing.expectEqual(0, atlas.generation);

    const over = try atlas.get(gpa, &boxes, Boxes.key(half, half, id, .a8), &target);
    try std.testing.expectEqual(1, atlas.generation);
    try std.testing.expectEqual(0, over.page);
    try std.testing.expectEqual(scene.AtlasRect{ .x = 1, .y = 1, .w = half, .h = half }, over.rect);

    // Every glyph from before is gone, in both formats.
    const calls = boxes.rasterize_calls;
    _ = try atlas.get(gpa, &boxes, Boxes.key(half, half, 0, .a8), &target);
    _ = try atlas.get(gpa, &boxes, Boxes.key(8, 8, 900, .rgba8), &target);
    try std.testing.expectEqual(calls + 2, boxes.rasterize_calls);
    try std.testing.expectEqual(1, atlas.generation);
}

test "a glyph with no bitmap, or one too large for a page, takes no room" {
    const gpa = std.testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var boxes: Boxes = .{};

    const space = try atlas.get(gpa, &boxes, Boxes.key(0, 0, 0, .a8), &target);
    try std.testing.expect(space.isEmpty());
    const huge = try atlas.get(gpa, &boxes, Boxes.key(max_glyph_size + 1, 4, 1, .a8), &target);
    try std.testing.expect(huge.isEmpty());
    const largest = try atlas.get(gpa, &boxes, Boxes.key(max_glyph_size, max_glyph_size, 2, .a8), &target);
    try std.testing.expect(!largest.isEmpty());
    try std.testing.expectEqual(1, target.uploads.items.len);

    _ = try atlas.get(gpa, &boxes, Boxes.key(0, 0, 0, .a8), &target);
    _ = try atlas.get(gpa, &boxes, Boxes.key(max_glyph_size + 1, 4, 1, .a8), &target);
    try std.testing.expectEqual(3, boxes.rasterize_calls);
}

/// A stand-in rasterizer of icons that covers the raster and counts.
const Covers = struct {
    calls: usize = 0,

    pub fn rasterizeIcon(covers: *Covers, gpa: Allocator, drawn: icon.Icon, width: u16, height: u16, out: *std.ArrayList(u8)) Allocator.Error!void {
        _ = drawn;
        covers.calls += 1;
        try out.appendNTimes(gpa, 0x80, @as(usize, width) * height);
    }
};

test "an icon's raster shares the pages with glyphs, under a key of its own" {
    const gpa = std.testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var boxes: Boxes = .{};
    var covers: Covers = .{};
    const drawn: icon.Icon = .{ .tvg = "", .width = 24, .height = 24, .id = 7 };

    const glyph = try atlas.get(gpa, &boxes, Boxes.key(4, 4, 0, .a8), &target);
    const small = try atlas.getIcon(gpa, &covers, drawn, 16, 16, &target);
    try std.testing.expectEqual(scene.AtlasFormat.a8, small.format);
    try std.testing.expectEqual(glyph.page, small.page);
    try std.testing.expect(!overlaps(glyph.rect, small.rect));
    try std.testing.expectEqual(16, small.rect.w);
    try std.testing.expectEqual(0, small.bearing_x);

    try std.testing.expectEqual(small, try atlas.getIcon(gpa, &covers, drawn, 16, 16, &target));
    const large = try atlas.getIcon(gpa, &covers, drawn, 32, 32, &target);
    try std.testing.expect(!overlaps(small.rect, large.rect));
    const other = try atlas.getIcon(gpa, &covers, .{ .tvg = "", .width = 24, .height = 24, .id = 8 }, 16, 16, &target);
    try std.testing.expect(!overlaps(small.rect, other.rect));
    try std.testing.expectEqual(3, covers.calls);
    try std.testing.expectEqual(4, target.uploads.items.len);

    // Starting over forgets icons too.
    atlas.clear();
    _ = try atlas.getIcon(gpa, &covers, drawn, 16, 16, &target);
    try std.testing.expectEqual(4, covers.calls);
}
