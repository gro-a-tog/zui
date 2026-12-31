//! Where each glyph, icon, picture and path raster sits in the atlas pages.
//! It holds no texels: a new glyph's go to the scene once as an upload, inside
//! a clear border of one texel, so one atlas feeds one renderer. A glyph keeps
//! its room until `clear`, and pictures and path rasters take bands that
//! `removeImage` and `removeCoverage` give back.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const scene = @import("../scene.zig");
const text = @import("../text.zig");
const icon = @import("../icon.zig");
const Atlas = @This();

glyphs: std.hash_map.Custom(text.GlyphKey, Glyph, GlyphContext, std.hash_map.default_max_load_percentage) = .empty,
icons: std.hash_map.Auto(icon.Key, Glyph) = .empty,
sheets: std.EnumArray(scene.AtlasFormat, Sheet) = .initFill(.{}),
/// Holds one glyph's bitmap between the stack and the upload.
bitmap: std.ArrayList(u8) = .empty,
/// Where the ink of a glyph starts and ends in rows of its bitmap that a line
/// crosses, or null where they have none, which only its bitmap says.
crossings: std.hash_map.Auto(Crossing, ?[2]f32) = .empty,
/// Changes whenever `clear` runs. A `Glyph` handed out under an earlier
/// generation, and any record made from one, no longer says where the glyph
/// is.
generation: u32 = 0,
/// How many times `get` and `getIcon` ran.
lookups: u64 = 0,
/// The glyphs `get` found last, in sets of two slots that a hash of the key
/// picks, which it reads before `glyphs` with one integer compare a slot.
/// Empty until the first `get`.
recent: []Recent = &.{},
/// The last glyph `get` found whose key does not pack.
wide: Glyph = undefined,
/// How many cells of pictures `addImage` uploaded.
images_uploaded: u64 = 0,
/// The `ImageCell.serial` of the next picture, and whether one has it already.
serial: u5 = 0,
is_serial_taken: bool = false,

pub const empty: Atlas = .{};

/// Hashes a glyph's key as one integer, as `std.hash.int` does. The key's
/// padding leaves no unique bytes to hash at once, and `AutoContext`'s hash of
/// each field took 29% of a frame that laid a paragraph out again.
pub const GlyphContext = struct {
    pub fn hash(_: GlyphContext, key: text.GlyphKey) u64 {
        const face = @as(u64, key.glyph) | (@as(u64, @backingInt(key.font)) << 32) | (@as(u64, key.subpixel_x) << 48);
        return std.hash.int(face ^ (@as(u64, key.size) *% 0x9e3779b97f4a7c15));
    }

    pub fn eql(_: GlyphContext, a: text.GlyphKey, b: text.GlyphKey) bool {
        return a.glyph == b.glyph and a.size == b.size and a.font == b.font and a.subpixel_x == b.subpixel_x;
    }
};

/// A glyph that `recent` holds.
const Recent = struct {
    /// Its key as `packKey` packs it, or 0 for an empty slot.
    tag: u64 = 0,
    glyph: Glyph = undefined,
};

/// The sets of two slots of `recent` as a power of two: room for a few faces
/// at a few sizes and four places within a pixel, in 48 KiB. One slot to a
/// hash missed 500 times a frame on a paragraph of 324 glyphs in three faces.
const recent_bits = 10;

/// A glyph's key in one integer that is never 0, or null when its glyph or
/// its size is too large to fit, and only `glyphs` holds it.
fn packKey(key: text.GlyphKey) ?u64 {
    if (key.glyph >= 1 << 24 or key.size >= (1 << 22) - 1) return null;
    return @as(u64, key.glyph) | (@as(u64, @backingInt(key.font)) << 24) | (@as(u64, key.subpixel_x) << 40) | ((@as(u64, key.size) + 1) << 42);
}

/// The two slots of `recent` that may hold the key packed in `tag`, the one
/// found last first.
fn recentSet(atlas: *Atlas, tag: u64) *[2]Recent {
    const index: usize = @intCast((tag *% 0x9e3779b97f4a7c15) >> (64 - recent_bits));
    return atlas.recent[2 * index ..][0..2];
}

/// The rows of a glyph's bitmap from `first` up to `end`, whose numbers may lie
/// outside it. `font` says how the glyph is turned too.
pub const Crossing = bitpack struct(u128) {
    glyph: u32,
    size: u32,
    font: u16,
    first: i16,
    end: i16,
    subpixel_x: u2,
    _: u14 = 0,

    pub fn of(key: text.GlyphKey, first: i16, end: i16) Crossing {
        return .{ .glyph = key.glyph, .size = key.size, .font = @backingInt(key.font), .first = first, .end = end, .subpixel_x = key.subpixel_x };
    }
};

/// The most of `crossings`, which start over past it. A page of underlined text
/// has a few for each letter that descends.
pub const max_crossings = 4096;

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

/// A row of the cells of pictures, which gives each back.
const Band = struct {
    y: u16,
    height: u16,
};

/// Columns of a band that hold no picture: from `x`, `w` of them.
const Span = struct {
    /// The band's `y`, which names it in its page.
    y: u16,
    x: u16,
    w: u16,
};

const Page = struct {
    shelves: std.ArrayList(Shelf) = .empty,
    /// The bands of pictures, by `y`.
    bands: std.ArrayList(Band) = .empty,
    /// The columns of the bands that hold no picture, by `y` and then by
    /// `x`. Two spans of one band never touch: they merge.
    spans: std.ArrayList(Span) = .empty,
    /// How many pictures' cells the bands hold.
    cells: u32 = 0,
    /// The first row below the last shelf or band.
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

    /// Finds room for a picture's cell in a band. It takes the band that
    /// wastes the least height, under a quarter of the cell's, among those
    /// with free columns enough. A free band that is taller is cut to the
    /// cell's height, and past that a band is opened below the last shelf.
    fn placeImage(page: *Page, gpa: Allocator, width: u16, height: u16) Allocator.Error!?Corner {
        // Free spans and cells take turns along a band, so a band has at
        // most one span more than it has cells. This cell may add a band,
        // and `removeImage` adds a span before it merges, so with room for
        // that many it never needs more.
        try page.bands.ensureUnusedCapacity(gpa, 1);
        try page.spans.ensureTotalCapacity(gpa, page.cells + page.bands.items.len + 3);
        page.cells += 1;
        var best: ?usize = null;
        var best_height: u16 = std.math.maxInt(u16);
        for (page.spans.items, 0..) |span, index| {
            if (span.w < width) continue;
            const band = page.bandAt(span.y);
            if (band.height < height or band.height - height > height / 4 or band.height >= best_height) continue;
            best = index;
            best_height = band.height;
        }
        if (best) |index| return page.takeSpan(index, width);

        var free: ?usize = null;
        for (page.bands.items, 0..) |band, index| {
            if (band.height < height or !page.isFree(band)) continue;
            if (free == null or band.height < page.bands.items[free.?].height) free = index;
        }
        if (free) |index| {
            const band = &page.bands.items[index];
            if (band.height > height) {
                const rest: Band = .{ .y = band.y + height, .height = band.height - height };
                band.height = height;
                page.bands.insertAssumeCapacity(index + 1, rest);
                page.spans.insertAssumeCapacity(page.spanIndex(rest.y, 0), .{ .y = rest.y, .x = 0, .w = scene.atlas_page_size });
            }
            return page.takeSpan(page.spanIndex(band.y, 0), width);
        }

        if (scene.atlas_page_size - page.bottom < height) {
            page.cells -= 1;
            return null;
        }
        const y = page.bottom;
        page.bands.appendAssumeCapacity(.{ .y = y, .height = height });
        page.spans.appendAssumeCapacity(.{ .y = y, .x = 0, .w = scene.atlas_page_size });
        page.bottom += height;
        return page.takeSpan(page.spans.items.len - 1, width);
    }

    /// Gives back the `width` columns from `x` of the band at `y`. A band
    /// left free merges with the free bands beside it, and gives its rows
    /// back when it is the last thing in its page.
    fn removeImage(page: *Page, x: u16, y: u16, width: u16) void {
        page.cells -= 1;
        const index = page.spanIndex(y, x);
        page.spans.insertAssumeCapacity(index, .{ .y = y, .x = x, .w = width });
        var at = index;
        if (at + 1 < page.spans.items.len) {
            const next = page.spans.items[at + 1];
            if (next.y == y and x + width == next.x) {
                page.spans.items[at].w += next.w;
                _ = page.spans.orderedRemove(at + 1);
            }
        }
        if (at > 0) {
            const previous = &page.spans.items[at - 1];
            if (previous.y == y and previous.x + previous.w == x) {
                previous.w += page.spans.items[at].w;
                _ = page.spans.orderedRemove(at);
                at -= 1;
            }
        }
        if (page.spans.items[at].w != scene.atlas_page_size) return;

        var band_index = page.bandIndex(y);
        if (band_index + 1 < page.bands.items.len) {
            const below = page.bands.items[band_index + 1];
            const band = &page.bands.items[band_index];
            if (band.y + band.height == below.y and page.isFree(below)) {
                band.height += below.height;
                _ = page.bands.orderedRemove(band_index + 1);
                _ = page.spans.orderedRemove(page.spanIndex(below.y, 0));
            }
        }
        if (band_index > 0) {
            const above = &page.bands.items[band_index - 1];
            const band = page.bands.items[band_index];
            if (above.y + above.height == band.y and page.isFree(above.*)) {
                above.height += band.height;
                _ = page.bands.orderedRemove(band_index);
                _ = page.spans.orderedRemove(page.spanIndex(band.y, 0));
                band_index -= 1;
            }
        }
        const band = page.bands.items[band_index];
        if (band.y + band.height == page.bottom) {
            _ = page.bands.orderedRemove(band_index);
            _ = page.spans.orderedRemove(page.spanIndex(band.y, 0));
            page.bottom = band.y;
        }
    }

    /// Cuts `width` columns from the start of span `index`, and returns
    /// where they are.
    fn takeSpan(page: *Page, index: usize, width: u16) Corner {
        const span = &page.spans.items[index];
        const corner: Corner = .{ .x = span.x, .y = span.y };
        if (span.w == width) {
            _ = page.spans.orderedRemove(index);
        } else {
            span.x += width;
            span.w -= width;
        }
        return corner;
    }

    /// Whether no column of `band` holds a picture.
    fn isFree(page: *const Page, band: Band) bool {
        const index = page.spanIndex(band.y, 0);
        if (index == page.spans.items.len) return false;
        const span = page.spans.items[index];
        return span.y == band.y and span.w == scene.atlas_page_size;
    }

    fn bandAt(page: *const Page, y: u16) Band {
        return page.bands.items[page.bandIndex(y)];
    }

    fn bandIndex(page: *const Page, y: u16) usize {
        for (page.bands.items, 0..) |band, index| {
            if (band.y == y) return index;
        }
        unreachable; // Every span and every cell is in a band.
    }

    /// Where a span at `y` and `x` goes among the spans: the index of the
    /// first one past it.
    fn spanIndex(page: *const Page, y: u16, x: u16) usize {
        for (page.spans.items, 0..) |span, index| {
            if (span.y > y or (span.y == y and span.x >= x)) return index;
        }
        return page.spans.items.len;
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

    fn placeImage(sheet: *Sheet, gpa: Allocator, width: u16, height: u16) Allocator.Error!?Cell {
        for (sheet.pages[0..sheet.page_count], 0..) |*page, index| {
            if (try page.placeImage(gpa, width, height)) |corner| return .{ .page = @intCast(index), .x = corner.x, .y = corner.y };
        }
        if (sheet.page_count == sheet.pages.len) return null;
        const index = sheet.page_count;
        const corner = (try sheet.pages[index].placeImage(gpa, width, height)).?;
        sheet.page_count += 1;
        return .{ .page = index, .x = corner.x, .y = corner.y };
    }

    fn clear(sheet: *Sheet) void {
        for (&sheet.pages) |*page| {
            page.shelves.clearRetainingCapacity();
            page.bands.clearRetainingCapacity();
            page.spans.clearRetainingCapacity();
            page.cells = 0;
            page.bottom = 0;
        }
        sheet.page_count = 0;
    }
};

pub fn deinit(atlas: *Atlas, gpa: Allocator) void {
    atlas.glyphs.deinit(gpa);
    gpa.free(atlas.recent);
    atlas.icons.deinit(gpa);
    for (&atlas.sheets.values) |*sheet| {
        for (&sheet.pages) |*page| {
            page.shelves.deinit(gpa);
            page.bands.deinit(gpa);
            page.spans.deinit(gpa);
        }
    }
    atlas.bitmap.deinit(gpa);
    atlas.crossings.deinit(gpa);
    atlas.* = undefined;
}

/// Forgets every glyph and icon, starts every page over, and changes
/// `generation`.
pub fn clear(atlas: *Atlas) void {
    atlas.glyphs.clearRetainingCapacity();
    @memset(atlas.recent, .{});
    atlas.crossings.clearRetainingCapacity();
    atlas.icons.clearRetainingCapacity();
    for (&atlas.sheets.values) |*sheet| sheet.clear();
    atlas.generation +%= 1;
}

/// Forgets the glyphs of each face that is not in `faces`. They keep their room
/// until `clear`, so that a record made from one still draws it.
pub fn retainFaces(atlas: *Atlas, faces: *const text.FaceSet) void {
    // Another face may take the number of one that goes.
    atlas.crossings.clearRetainingCapacity();
    const len = atlas.glyphs.count();
    var keys = atlas.glyphs.keyIterator();
    while (keys.next()) |key| {
        if (!faces.isSet(@backingInt(key.font.face()))) atlas.glyphs.removeByPtr(key);
    }
    if (atlas.glyphs.count() == len) return;
    // std's map leaves a tombstone for each removal, which lookups walk over.
    atlas.glyphs.rehash();
    @memset(atlas.recent, .{});
}

/// Finds where a glyph sits, rasterizing one the atlas has not seen with
/// `stack` and appending its texels to `target` as an upload. When no page has
/// room it calls `clear` first, which `generation` shows. A glyph larger than
/// `max_glyph_size` is kept as an empty one.
pub inline fn get(atlas: *Atlas, gpa: Allocator, stack: anytype, key: text.GlyphKey, target: *scene.Scene) !Glyph {
    atlas.lookups += 1;
    // Both ways end in one pointer, so that a caller that inlines this
    // reads the glyph through it, not through a pointer to each field.
    const found: *const Glyph = found: {
        if (packKey(key)) |tag| {
            if (atlas.recent.len != 0) {
                const set = atlas.recentSet(tag);
                if (set[0].tag == tag) break :found &set[0].glyph;
                if (set[1].tag == tag) break :found &set[1].glyph;
            }
        }
        break :found try atlas.findRecent(gpa, stack, key.font, key.glyph, key.size, key.subpixel_x, target);
    };
    return found.*;
}

/// `get` for a key that `recent` does not hold: finds it in `glyphs` or
/// rasterizes it, and puts it in its slot of `recent`, or in `wide` for a
/// key too large to pack. Out of line, so that a lookup that finds its
/// glyph in `recent` is a few instructions where it is called. It takes the
/// fields of the key, since a key it took by its address would be written to
/// memory for every lookup.
noinline fn findRecent(
    atlas: *Atlas,
    gpa: Allocator,
    stack: anytype,
    font: text.FontId,
    glyph_id: u32,
    size: u32,
    subpixel_x: u2,
    target: *scene.Scene,
) !*const Glyph {
    const key: text.GlyphKey = .{ .font = font, .glyph = glyph_id, .size = size, .subpixel_x = subpixel_x };
    if (atlas.recent.len == 0) {
        atlas.recent = try gpa.alloc(Recent, 2 << recent_bits);
        @memset(atlas.recent, .{});
    }
    const glyph = try atlas.find(gpa, stack, key, target);
    const tag = packKey(key) orelse {
        atlas.wide = glyph;
        return &atlas.wide;
    };
    // `find` may have cleared the slots, and this glyph is of the new
    // generation. The glyph found before it in the set moves over, and the
    // one found before that goes.
    const set = atlas.recentSet(tag);
    set[1] = set[0];
    set[0] = .{ .tag = tag, .glyph = glyph };
    return &set[0].glyph;
}

/// `get` with no look at `recent`.
fn find(atlas: *Atlas, gpa: Allocator, stack: anytype, key: text.GlyphKey, target: *scene.Scene) !Glyph {
    if (atlas.glyphs.get(key)) |glyph| return glyph;

    try atlas.glyphs.ensureUnusedCapacity(gpa, 1);
    atlas.bitmap.clearRetainingCapacity();
    const image: text.GlyphImage = try stack.rasterize(gpa, key, &atlas.bitmap);
    const glyph = try atlas.add(gpa, image, atlas.bitmap.items, target);
    // `add` may have cleared the map, which keeps its capacity.
    atlas.glyphs.putAssumeCapacity(key, glyph);
    return glyph;
}

/// Finds where icon `drawn` sits rasterized `width` by `height` device pixels,
/// making a raster it has not seen with `rasterizer`, which declares
/// `rasterizeIcon` as `icon.record` describes it. It clears and keeps a large
/// icon as `get` does.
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
    copyRows(texels[border * (row_bytes + texel_bytes) ..], row_bytes, bitmap, @as(usize, image.width) * texel_bytes);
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

/// Copies the rows of `from`, `len` bytes each with nothing between them, to
/// `to`, where each starts `stride` bytes after the one above. Most glyphs are
/// a few bytes wide, for which a call of `memcpy` costs more than the copy.
fn copyRows(to: []u8, stride: usize, from: []const u8, len: usize) void {
    switch (len) {
        4...8 => copyNarrowRows(4, to, stride, from, len),
        9...16 => copyNarrowRows(8, to, stride, from, len),
        17...32 => copyNarrowRows(16, to, stride, from, len),
        else => {
            var start: usize = 0;
            var at: usize = 0;
            while (at < from.len) : (at += len) {
                @memcpy(to[start..][0..len], from[at..][0..len]);
                start += stride;
            }
        },
    }
}

/// `copyRows` for rows of `half` bytes to twice as many, each in two copies of
/// `half` bytes that may overlap.
inline fn copyNarrowRows(comptime half: usize, to: []u8, stride: usize, from: []const u8, len: usize) void {
    var start: usize = 0;
    var at: usize = 0;
    while (at < from.len) : (at += len) {
        const row = to[start..][0..len];
        const source = from[at..][0..len];
        row[0..half].* = source[0..half].*;
        row[len - half ..][0..half].* = source[len - half ..][0..half].*;
        start += stride;
    }
}

/// Where the texels of one cell of a picture sit in the `rgba8` atlas.
pub const ImageCell = struct {
    page: u16,
    /// The texels, without the border.
    rect: scene.AtlasRect,
    /// Tells a picture from those that had its room before it. It may wrap,
    /// since a frame's records are compared with those of the last frame alone.
    serial: u5 = 0,
};

/// A rectangle of a picture's texels: `height` rows of `width` texels, four
/// bytes each, RGBA8 with its alpha multiplied in. Each row starts `stride`
/// bytes after the one above.
pub const Texels = struct {
    width: u16,
    height: u16,
    stride: usize,
    bytes: []const u8,

    /// The texels of a whole picture whose rows follow one another.
    pub fn of(width: u16, height: u16, bytes: []const u8) Texels {
        return .{ .width = width, .height = height, .stride = @as(usize, width) * 4, .bytes = bytes };
    }
};

/// Finds room for `texels` in a band of the `rgba8` pages and appends them to
/// `target` as an upload, or returns null when no page has room. It never
/// calls `clear`, since the pictures already in the atlas stay on screen until
/// their owner removes them. Asserts that neither side is zero or past
/// `max_glyph_size`.
pub fn addImage(atlas: *Atlas, gpa: Allocator, texels: Texels, target: *scene.Scene) Allocator.Error!?ImageCell {
    var cell = try atlas.addCell(gpa, .rgba8, texels.width, texels.height, texels.stride, texels.bytes, target) orelse return null;
    atlas.images_uploaded += 1;
    cell.serial = atlas.serial;
    atlas.is_serial_taken = true;
    return cell;
}

/// Gives back the room of a cell that `addImage` returned under the current
/// `generation`. A cell from before the last `clear` has no room to give.
pub fn removeImage(atlas: *Atlas, cell: ImageCell) void {
    // The pictures that go together take one serial, however many cells they had.
    if (atlas.is_serial_taken) {
        atlas.serial +%= 1;
        atlas.is_serial_taken = false;
    }
    atlas.removeCell(.rgba8, cell);
}

/// Finds room for a path's raster, `width` by `height` bytes of coverage, in a
/// band of the `a8` pages and uploads it as `addImage` does. Returns null when
/// no page has room, and never calls `clear`. Asserts that neither side is
/// zero or past `max_glyph_size`.
pub fn addCoverage(atlas: *Atlas, gpa: Allocator, width: u16, height: u16, coverage: []const u8, target: *scene.Scene) Allocator.Error!?ImageCell {
    return atlas.addCell(gpa, .a8, width, height, width, coverage, target);
}

/// Gives back the room of a cell that `addCoverage` returned under the
/// current `generation`.
pub fn removeCoverage(atlas: *Atlas, cell: ImageCell) void {
    atlas.removeCell(.a8, cell);
}

/// Places a cell of `height` rows of `width` texels, each row `stride` bytes
/// after the one above in `bytes`, in a band of `format`, and uploads it.
fn addCell(
    atlas: *Atlas,
    gpa: Allocator,
    format: scene.AtlasFormat,
    texel_width: u16,
    texel_height: u16,
    stride: usize,
    bytes: []const u8,
    target: *scene.Scene,
) Allocator.Error!?ImageCell {
    assert(texel_width > 0);
    assert(texel_width <= max_glyph_size);
    assert(texel_height > 0);
    assert(texel_height <= max_glyph_size);
    const texel_bytes: usize = switch (format) {
        .a8 => 1,
        .rgba8 => 4,
    };
    const width = texel_width + 2 * border;
    const height = texel_height + 2 * border;
    const row_bytes = @as(usize, width) * texel_bytes;
    try target.uploads.ensureUnusedCapacity(gpa, 1);
    try target.upload_bytes.ensureUnusedCapacity(gpa, row_bytes * height);
    const cell = try atlas.sheets.getPtr(format).placeImage(gpa, width, height) orelse return null;

    const start = target.upload_bytes.items.len;
    const uploaded = target.upload_bytes.addManyAsSliceAssumeCapacity(row_bytes * height);
    @memset(uploaded, 0);
    const texel_row_bytes = @as(usize, texel_width) * texel_bytes;
    for (0..texel_height) |row| {
        const from = bytes[row * stride ..][0..texel_row_bytes];
        @memcpy(uploaded[(row + border) * row_bytes + border * texel_bytes ..][0..texel_row_bytes], from);
    }
    target.uploads.appendAssumeCapacity(.{
        .format = format,
        .page = cell.page,
        .rect = .{ .x = cell.x, .y = cell.y, .w = width, .h = height },
        .start = @intCast(start),
    });
    return .{ .page = cell.page, .rect = .{ .x = cell.x + border, .y = cell.y + border, .w = texel_width, .h = texel_height } };
}

fn removeCell(atlas: *Atlas, format: scene.AtlasFormat, cell: ImageCell) void {
    const page = &atlas.sheets.getPtr(format).pages[cell.page];
    page.removeImage(cell.rect.x - border, cell.rect.y - border, cell.rect.w + 2 * border);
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

test copyRows {
    var from: [3 * 40]u8 = undefined;
    for (&from, 0..) |*byte, index| byte.* = @intCast(index + 1);
    for (1..41) |len| {
        const stride = len + 2;
        var to: [3 * 42]u8 = @splat(0);
        copyRows(to[1..], stride, from[0 .. 3 * len], len);
        for (0..3) |row| {
            try std.testing.expectEqual(0, to[row * stride]);
            try std.testing.expectEqualSlices(u8, from[row * len ..][0..len], to[row * stride + 1 ..][0..len]);
            try std.testing.expectEqual(0, to[row * stride + 1 + len]);
        }
    }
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

    atlas.clear();
    _ = try atlas.getIcon(gpa, &covers, drawn, 16, 16, &target);
    try std.testing.expectEqual(4, covers.calls);
}

/// `count` texels of one color, for a stand-in picture.
fn solid(comptime count: usize, value: u8) [count * 4]u8 {
    return @splat(value);
}

test "a picture's cell is uploaded inside a clear border, in a band apart from color glyphs" {
    const gpa = std.testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var boxes: Boxes = .{};

    const emoji = try atlas.get(gpa, &boxes, Boxes.key(6, 6, 0, .rgba8), &target);
    const texels = solid(2 * 2, 0xab);
    const cell = (try atlas.addImage(gpa, .of(2, 2, &texels), &target)).?;
    try std.testing.expectEqual(0, cell.page);
    try std.testing.expectEqual(2, cell.rect.w);
    try std.testing.expect(!overlaps(emoji.rect, cell.rect));
    // The glyph's shelf is 8 rows tall and has room beside the glyph, but
    // the picture opened a band below it.
    try std.testing.expectEqual(8 + border, cell.rect.y);
    try std.testing.expectEqual(1, atlas.images_uploaded);

    const upload = target.uploads.items[1];
    try std.testing.expectEqual(scene.AtlasFormat.rgba8, upload.format);
    try std.testing.expectEqual(scene.AtlasRect{ .x = 0, .y = 8, .w = 4, .h = 4 }, upload.rect);
    const bytes = target.upload_bytes.items[upload.start..];
    try std.testing.expectEqual(4 * 4 * 4, bytes.len);
    try std.testing.expectEqualSlices(u8, &solid(4, 0), bytes[0..16]);
    try std.testing.expectEqualSlices(u8, &(solid(1, 0) ++ solid(2, 0xab) ++ solid(1, 0)), bytes[16..32]);

    // A glyph that comes after goes beside the first, and takes no room in
    // the band.
    const later = try atlas.get(gpa, &boxes, Boxes.key(6, 6, 1, .rgba8), &target);
    try std.testing.expect(!overlaps(later.rect, cell.rect));
    try std.testing.expectEqual(scene.AtlasRect{ .x = 9, .y = 1, .w = 6, .h = 6 }, later.rect);
}

test "a picture's room comes back and the next picture takes it" {
    const gpa = std.testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);

    const texels = solid(30 * 20, 1);
    const first = (try atlas.addImage(gpa, .of(30, 20, &texels), &target)).?;
    const second = (try atlas.addImage(gpa, .of(30, 20, &texels), &target)).?;
    try std.testing.expectEqual(first.rect.y, second.rect.y);
    try std.testing.expectEqual(first.rect.x + 32, second.rect.x);

    atlas.removeImage(first);
    const third = (try atlas.addImage(gpa, .of(28, 19, &texels), &target)).?;
    try std.testing.expectEqual(first.rect.x, third.rect.x);
    try std.testing.expectEqual(first.rect.y, third.rect.y);

    // A picture that leaves the band free gives its rows back, so a picture
    // of a whole page fits, where it would not beside the others.
    atlas.removeImage(second);
    atlas.removeImage(third);
    const page = &atlas.sheets.getPtr(.rgba8).pages[0];
    try std.testing.expectEqual(0, page.bottom);
    try std.testing.expectEqual(0, page.bands.items.len);
    try std.testing.expectEqual(0, page.spans.items.len);
    const whole = try gpa.alloc(u8, @as(usize, max_glyph_size) * max_glyph_size * 4);
    defer gpa.free(whole);
    const large = (try atlas.addImage(gpa, .of(max_glyph_size, max_glyph_size, whole), &target)).?;
    try std.testing.expectEqual(0, large.page);
    try std.testing.expectEqual(scene.AtlasRect{ .x = 1, .y = 1, .w = max_glyph_size, .h = max_glyph_size }, large.rect);
}

test "a free band between glyph shelves merges, is cut to the next picture, and holds no glyph" {
    const gpa = std.testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var boxes: Boxes = .{};

    const texels = solid(10 * 30, 1);
    const top = (try atlas.addImage(gpa, .of(10, 30, &texels), &target)).?;
    const middle = (try atlas.addImage(gpa, .of(10, 10, &texels), &target)).?;
    // A glyph's shelf below the two bands keeps them from the page's bottom.
    const glyph = try atlas.get(gpa, &boxes, Boxes.key(4, 4, 0, .rgba8), &target);
    try std.testing.expectEqual(32 + 12 + border, glyph.rect.y);

    atlas.removeImage(top);
    atlas.removeImage(middle);
    const page = &atlas.sheets.getPtr(.rgba8).pages[0];
    try std.testing.expectEqual(1, page.bands.items.len);
    try std.testing.expectEqual(Band{ .y = 0, .height = 44 }, page.bands.items[0]);

    // A picture shorter than the free band takes its top, and the rest stays
    // free for the next.
    const short = (try atlas.addImage(gpa, .of(50, 5, &texels), &target)).?;
    try std.testing.expectEqual(scene.AtlasRect{ .x = 1, .y = 1, .w = 50, .h = 5 }, short.rect);
    const tall = (try atlas.addImage(gpa, .of(5, 35, &texels), &target)).?;
    try std.testing.expectEqual(scene.AtlasRect{ .x = 1, .y = 8, .w = 5, .h = 35 }, tall.rect);
    const next_glyph = try atlas.get(gpa, &boxes, Boxes.key(4, 4, 1, .rgba8), &target);
    try std.testing.expectEqual(glyph.rect.y, next_glyph.rect.y);
}

test "pictures that come and go in any order never overlap, and leave every page empty" {
    const gpa = std.testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var prng: std.Random.DefaultPrng = .init(0x1ac0);
    const random = prng.random();
    const texels = try gpa.alloc(u8, 400 * 400 * 4);
    defer gpa.free(texels);

    var live: std.ArrayList(ImageCell) = .empty;
    defer live.deinit(gpa);
    for (0..4000) |_| {
        if (live.items.len != 0 and random.uintLessThan(u32, 3) == 0) {
            atlas.removeImage(live.swapRemove(random.uintLessThan(usize, live.items.len)));
        } else {
            const width = random.intRangeAtMost(u16, 1, 400);
            const height = random.intRangeAtMost(u16, 1, 400);
            const cell = try atlas.addImage(gpa, .of(width, height, texels[0 .. @as(usize, width) * height * 4]), &target) orelse {
                // Full: give back half, as an owner that removes pictures
                // no frame shows would.
                for (0..live.items.len / 2) |_| atlas.removeImage(live.pop().?);
                continue;
            };
            try std.testing.expect(cell.rect.x + cell.rect.w + border <= scene.atlas_page_size);
            try std.testing.expect(cell.rect.y + cell.rect.h + border <= scene.atlas_page_size);
            for (live.items) |other| {
                if (other.page != cell.page) continue;
                const grown: scene.AtlasRect = .{ .x = cell.rect.x - border, .y = cell.rect.y - border, .w = cell.rect.w + 2 * border, .h = cell.rect.h + 2 * border };
                try std.testing.expect(!overlaps(grown, other.rect));
            }
            try live.append(gpa, cell);
        }
        target.uploads.clearRetainingCapacity();
        target.upload_bytes.clearRetainingCapacity();
    }
    while (live.pop()) |cell| atlas.removeImage(cell);
    for (atlas.sheets.getPtr(.rgba8).pages) |page| {
        try std.testing.expectEqual(0, page.bottom);
        try std.testing.expectEqual(0, page.bands.items.len);
        try std.testing.expectEqual(0, page.cells);
    }
}

test "clear forgets every picture's cell with the glyphs" {
    const gpa = std.testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);

    const texels = solid(8 * 8, 1);
    _ = (try atlas.addImage(gpa, .of(8, 8, &texels), &target)).?;
    atlas.clear();
    const again = (try atlas.addImage(gpa, .of(8, 8, &texels), &target)).?;
    try std.testing.expectEqual(scene.AtlasRect{ .x = 1, .y = 1, .w = 8, .h = 8 }, again.rect);
    try std.testing.expectEqual(1, atlas.generation);
}

test "a path's raster takes a band of the a8 pages beside glyphs, and its room comes back" {
    const gpa = std.testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var boxes: Boxes = .{};

    const glyph = try atlas.get(gpa, &boxes, Boxes.key(6, 6, 0, .a8), &target);
    const coverage: [3 * 2]u8 = .{ 1, 2, 3, 4, 5, 6 };
    const first = (try atlas.addCoverage(gpa, 3, 2, &coverage, &target)).?;
    try std.testing.expect(!overlaps(glyph.rect, first.rect));
    // The glyph's shelf is 8 rows tall and has room beside the glyph, but
    // the raster opened a band below it.
    try std.testing.expectEqual(8 + border, first.rect.y);
    try std.testing.expectEqual(0, atlas.images_uploaded);

    const upload = target.uploads.items[1];
    try std.testing.expectEqual(scene.AtlasFormat.a8, upload.format);
    try std.testing.expectEqual(scene.AtlasRect{ .x = 0, .y = 8, .w = 5, .h = 4 }, upload.rect);
    try std.testing.expectEqualSlices(u8, &.{
        0, 0, 0, 0, 0,
        0, 1, 2, 3, 0,
        0, 4, 5, 6, 0,
        0, 0, 0, 0, 0,
    }, target.upload_bytes.items[upload.start..]);

    // A second raster goes beside the first, and takes the first's room
    // once it is given back.
    const second = (try atlas.addCoverage(gpa, 3, 2, &coverage, &target)).?;
    try std.testing.expectEqual(first.rect.y, second.rect.y);
    try std.testing.expectEqual(first.rect.x + 5, second.rect.x);
    atlas.removeCoverage(first);
    const third = (try atlas.addCoverage(gpa, 3, 2, &coverage, &target)).?;
    try std.testing.expectEqual(first, third);
    const picture = (try atlas.addImage(gpa, .of(1, 1, &solid(1, 9)), &target)).?;
    try std.testing.expectEqual(scene.AtlasRect{ .x = 1, .y = 1, .w = 1, .h = 1 }, picture.rect);
}
