//! An element that draws a picture: its records for paint. The picture fits
//! the content box as `Tape.Image.fit` and `.position` say, cut at the content
//! box and its `radius` (css-backgrounds-3 §corner-clipping). Each tile is one
//! image record, cut to whole texels, at the mipmap level `Store.uploadFor` picks.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const scene = @import("../scene.zig");
const Atlas = @import("../text/Atlas.zig");
const Tape = @import("../Tape.zig");
const style = @import("../style.zig");
const fit = @import("fit.zig");
const Store = @import("Store.zig");

/// Appends the records of `entry`, the picture that element `n` of `tape`
/// draws, to `segment`, and returns a rectangle that holds them, or null when
/// nothing shows or the atlas has no room. Its texels go to `target.uploads`
/// the first time a frame draws it. `look` says which part of the picture
/// shows and where, or is null for all of it at `entry.position`.
pub fn paint(
    target: *scene.Scene,
    gpa: Allocator,
    atlas: *Atlas,
    entry: Tape.Image,
    tape: *Tape,
    segment: *scene.Segment,
    n: usize,
    look: ?*const style.Images,
) Allocator.Error!?Rect {
    const store = &target.images;
    const picture = store.at(entry.picture);
    if (picture.state != .ready) return null;

    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[n];
    const insets = nodes.items(.layout)[n].padding;
    const radii = contentRadii(nodes.items(.paint)[n].radius, insets);
    const is_round = (radii.top_left > 0 or radii.top_right > 0 or radii.bottom_right > 0 or radii.bottom_left > 0) and !isOpen(look);
    const content: Rect = .{
        .x = rect.x + insets.left,
        .y = rect.y + insets.top,
        .w = @max(rect.w - insets.left - insets.right, 0),
        .h = @max(rect.h - insets.top - insets.bottom, 0),
    };
    const size: geometry.Size = .{ .w = @floatFromInt(picture.width), .h = @floatFromInt(picture.height) };
    const placed, const cut = placeIn(look, entry, size, content, target.scale);
    const shown = scene.intersect(placed, cut);
    if (!(shown.w > 0 and shown.h > 0)) return null;
    const is_nearest = entry.rendering.isNearest();
    const sampled: geometry.Size = .{ .w = placed.w * target.scale, .h = placed.h * target.scale };
    const level = try (if (is_nearest) store.uploadNearest(gpa, atlas, entry.picture, sampled.w, sampled.h, target, &segment.records) else store.uploadFor(gpa, atlas, entry.picture, sampled.w, sampled.h, target, &segment.records)) orelse return null;

    const columns, const rows = level.tileCounts();
    // Room for every tile, and for the elements after this one.
    try scene.ensureUnusedRecords(&segment.records, gpa, columns * rows + (nodes.len - n) + tape.decors.items.len);
    const first = segment.records.items.len;
    const is_pieces = columns * rows > 1;
    const scale: geometry.Size = .{ .w = placed.w / @as(f32, @floatFromInt(level.width)), .h = placed.h / @as(f32, @floatFromInt(level.height)) };
    for (0..rows) |row| {
        const down = span(placed.y, placed.h, scale.h, row, level.height, cut.y, cut.h) orelse continue;
        for (0..columns) |column| {
            const across = span(placed.x, placed.w, scale.w, column, level.width, cut.x, cut.w) orelse continue;
            const cell = level.tiles[row * columns + column];
            const record = scene.Record.image(
                .{ .x = across.start, .y = down.start, .w = across.length, .h = down.length },
                .{ .x = cell.rect.x + across.first, .y = cell.rect.y + down.first, .w = across.texels, .h = down.texels },
                cell.page,
                entry.tint,
            ).withSerial(cell.serial);
            segment.records.appendAssumeCapacity(if (is_pieces)
                (if (is_round) record.pieceOf(content, radii) else record.pieceOf(shown, .{}))
            else if (is_round) record.cutBy(content, radii) else record);
        }
    }
    if (is_nearest) scene.sampleNearest(segment.records.items[first..]);
    return shown;
}

/// The rectangle that the whole picture of `entry`, of `size` logical pixels,
/// covers in `content` as `look` places it, and the rectangle where it shows,
/// which is in `content` unless the look is open. Its edges go to device
/// pixels, as those of a lone background tile do.
pub inline fn placeIn(look: ?*const style.Images, entry: Tape.Image, size: geometry.Size, content: Rect, scale: f32) struct { Rect, Rect } {
    if (look) |images| return placeAs(images, entry, size, content, scale);
    const placed = fit.place(entry.fit, entry.position, size, content);
    return .{ if (entry.fit == .fill) placed else fit.landed(placed, scale), content };
}

/// `placeIn` for a picture with a `look`. Out of line, as few have one.
noinline fn placeAs(look: *const style.Images, entry: Tape.Image, size: geometry.Size, content: Rect, scale: f32) struct { Rect, Rect } {
    const position = if (look.object_position) |at| fit.positionIn(entry.fit, at, look.viewSize(size), content) else entry.position;
    const shape = look.view_box orelse {
        const placed = fit.landed(fit.place(entry.fit, position, size, content), scale);
        return .{ placed, if (look.is_open) placed else content };
    };
    const viewed = fit.placeView(entry.fit, position, size, shape.viewOf(size), content);
    return .{ viewed.whole, if (look.is_open) viewed.view else scene.intersect(viewed.view, content) };
}

/// Whether a picture with `look` shows past its content box and corners.
pub fn isOpen(look: ?*const style.Images) bool {
    return if (look) |images| images.is_open else false;
}

/// The radii of a content box `insets` inside a border box with `radii`: each
/// less the mean of the two insets at its corner, never below zero. A record
/// has one radius per corner, so a corner whose insets differ stays round
/// where CSS makes it elliptical.
fn contentRadii(radii: geometry.Corners, insets: geometry.Edges) geometry.Corners {
    return .{
        .top_left = @max(radii.top_left - (insets.top + insets.left) / 2, 0),
        .top_right = @max(radii.top_right - (insets.top + insets.right) / 2, 0),
        .bottom_right = @max(radii.bottom_right - (insets.bottom + insets.right) / 2, 0),
        .bottom_left = @max(radii.bottom_left - (insets.bottom + insets.left) / 2, 0),
    };
}

/// What one tile covers along one axis: where its record starts and how
/// long it is, in logical pixels, and the texels of the tile under it.
const Span = struct {
    start: f32,
    length: f32,
    first: u16,
    texels: u16,
};

/// What tile `index` of a picture `extent` texels long covers along one
/// axis, when the picture starts at `start`, is `length` logical pixels
/// long, `scale` of them to a texel, and is cut to the box from `low` that
/// is `box` long. Null when none of the tile shows.
fn span(start: f32, length: f32, scale: f32, index: usize, extent: u32, low: f32, box: f32) ?Span {
    const first_texel: u32 = @intCast(index * Store.tile_size);
    const last_texel = @min(first_texel + Store.tile_size, extent);
    const tile_texels = last_texel - first_texel;
    const from = start + @as(f32, @floatFromInt(first_texel)) * scale;
    // The last tile ends where the picture does, to the bit.
    const to = if (last_texel == extent) start + length else start + @as(f32, @floatFromInt(last_texel)) * scale;
    const shown_from = @max(from, low);
    const shown_to = @min(to, low + box);
    if (!(shown_to > shown_from)) return null;
    if (shown_from == from and shown_to == to) {
        return .{ .start = from, .length = to - from, .first = 0, .texels = @intCast(tile_texels) };
    }
    const texels: f32 = @floatFromInt(tile_texels);
    const first = std.math.clamp(@round((shown_from - from) / scale), 0, texels - 1);
    const end = std.math.clamp(@round((shown_to - from) / scale), first + 1, texels);
    return .{ .start = shown_from, .length = shown_to - shown_from, .first = @intFromFloat(first), .texels = @intFromFloat(end - first) };
}

test span {
    try std.testing.expectEqual(Span{ .start = 10, .length = 40, .first = 0, .texels = 20 }, span(10, 40, 2, 0, 20, 0, 100).?);
    try std.testing.expectEqual(Span{ .start = 14, .length = 30, .first = 2, .texels = 15 }, span(10, 40, 2, 0, 20, 14, 30).?);
    try std.testing.expectEqual(null, span(10, 40, 2, 0, 20, 60, 10));
    const second = span(0, 3000, 1, 1, 3000, 0, 3000).?;
    try std.testing.expectEqual(Span{ .start = Store.tile_size, .length = 3000 - Store.tile_size, .first = 0, .texels = 3000 - Store.tile_size }, second);
}

test placeIn {
    var entry: Tape.Image = .{ .picture = 0, .fit = .contain, .position = .center, .tint = .rgb(0xffffff) };
    const size: geometry.Size = .{ .w = 16, .h = 9 };
    const content: Rect = .{ .x = 0.5, .w = 10, .h = 10 };
    // From 0.5 to 10.5 across, and from 2.1875 to 7.8125 down.
    const contained, _ = placeIn(null, entry, size, content, 1);
    try std.testing.expectEqual(Rect{ .x = 1, .y = 2, .w = 10, .h = 6 }, contained);
    const doubled, _ = placeIn(null, entry, size, content, 2);
    try std.testing.expectEqual(Rect{ .x = 0.5, .y = 2, .w = 10, .h = 6 }, doubled);
    const moved, _ = placeIn(&.{ .object_position = &.{ .x = .{ .distance = .{} }, .y = .{ .distance = .{ .px = 1.5 } } } }, entry, size, content, 1);
    try std.testing.expectEqual(Rect{ .x = 1, .y = 2, .w = 10, .h = 5 }, moved);
    entry.fit = .fill;
    const filling, _ = placeIn(null, entry, size, content, 1);
    try std.testing.expectEqual(content, filling);
}
