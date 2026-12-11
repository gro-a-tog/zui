//! An element that draws a picture, between a tape and the scene: its
//! records for paint.
//!
//! The picture fits the element's content box as `Tape.Image.fit` and
//! `.position` say, and what of it reaches past the box is cut away, as CSS
//! cuts a replaced element's content at its content box, rounded where the
//! element's `radius` rounds it (css-backgrounds-3 §corner-clipping). Each
//! tile of the picture is one image record. A tile cut by the box takes the
//! texels under what is left of it, to the nearest whole texel, since a
//! record names whole texels. A tile at a rounded corner of the content box
//! holds the corner's radius, which the renderer cuts it by.
//!
//! A picture drawn smaller than half its size draws the level of its
//! mipmaps that `Store.uploadFor` picks for its size in device pixels, and
//! one larger than the atlas a level that fits in it. Its records take that
//! level's texels.
//!
//! An animated picture draws the frame it shows, and plays from its first
//! paint on, as `Store` says.
//!
//! It takes the atlas as `text/element.zig` takes its text system, as a
//! pointer whose type is known, and the element's entry from its decor.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const Rect = geometry.Rect;
const scene = @import("../scene.zig");
const Atlas = @import("../text/Atlas.zig");
const Tape = @import("../Tape.zig");
const fit = @import("fit.zig");
const Store = @import("Store.zig");

/// Appends the records of `entry`, the picture that element `n` of `tape`
/// draws, to `segment`, and returns a rectangle that holds them, or null
/// when it draws nothing: its picture is not ready, nothing of it shows in
/// its box, or the atlas has no room for it. The picture is in
/// `target.images`, and its texels go to `target.uploads` the first time a
/// frame draws it.
pub fn paint(
    target: *scene.Scene,
    gpa: Allocator,
    atlas: *Atlas,
    entry: Tape.Image,
    tape: *Tape,
    segment: *scene.Segment,
    n: usize,
) Allocator.Error!?Rect {
    const store = &target.images;
    const picture = store.at(entry.picture);
    if (picture.state != .ready) return null;

    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[n];
    const insets = nodes.items(.layout)[n].padding;
    const radii = contentRadii(nodes.items(.paint)[n].radius, insets);
    const is_round = radii.top_left > 0 or radii.top_right > 0 or radii.bottom_right > 0 or radii.bottom_left > 0;
    const content: Rect = .{
        .x = rect.x + insets.left,
        .y = rect.y + insets.top,
        .w = @max(rect.w - insets.left - insets.right, 0),
        .h = @max(rect.h - insets.top - insets.bottom, 0),
    };
    const size: geometry.Size = .{ .w = @floatFromInt(picture.width), .h = @floatFromInt(picture.height) };
    const placed = fit.place(entry.fit, entry.position, size, content);
    const shown = scene.intersect(placed, content);
    if (!(shown.w > 0 and shown.h > 0)) return null;
    const level = try store.uploadFor(gpa, atlas, entry.picture, placed.w * target.scale, placed.h * target.scale, target, &segment.records) orelse return null;

    const columns, const rows = level.tileCounts();
    // Room for the records of every tile, and back for the elements after
    // this one, as `paintText` gives it back. Through `ensureTotalCapacity`:
    // one more call of `ensureUnusedCapacity` took it out of line, and text
    // then cost 1.7% more on the benchmark's grid of labels.
    try segment.records.ensureTotalCapacity(gpa, segment.records.items.len + columns * rows + (nodes.len - n) + tape.decors.items.len);
    const scale: geometry.Size = .{ .w = placed.w / @as(f32, @floatFromInt(level.width)), .h = placed.h / @as(f32, @floatFromInt(level.height)) };
    for (0..rows) |row| {
        const down = span(placed.y, placed.h, scale.h, row, level.height, content.y, content.h) orelse continue;
        for (0..columns) |column| {
            const across = span(placed.x, placed.w, scale.w, column, level.width, content.x, content.w) orelse continue;
            const cell = level.tiles[row * columns + column];
            var record: scene.Record = .image(
                .{ .x = across.start, .y = down.start, .w = across.length, .h = down.length },
                .{ .x = cell.rect.x + across.first, .y = cell.rect.y + down.first, .w = across.texels, .h = down.texels },
                cell.page,
                entry.tint,
            );
            if (is_round) record.b = fixedCorners(cornersAt(record.rect, content, radii));
            segment.records.appendAssumeCapacity(record);
        }
    }
    return shown;
}

/// The radii of the content box of an element whose border box has
/// `radii` and whose content box is `insets` inside it: each less the mean
/// of the two insets that meet at its corner, as `scene/layers.zig` takes a
/// background's box in from its border box, and never below zero. A record
/// rounds a corner by one radius, so a corner whose two insets differ is
/// round where CSS would make it an ellipse.
fn contentRadii(radii: geometry.Corners, insets: geometry.Edges) geometry.Corners {
    return .{
        .top_left = @max(radii.top_left - (insets.top + insets.left) / 2, 0),
        .top_right = @max(radii.top_right - (insets.top + insets.right) / 2, 0),
        .bottom_right = @max(radii.bottom_right - (insets.bottom + insets.right) / 2, 0),
        .bottom_left = @max(radii.bottom_left - (insets.bottom + insets.left) / 2, 0),
    };
}

/// The corners of `box`, with `radii`, that `shown`, a tile cut to it,
/// shares: those keep their radius, and the others are square.
fn cornersAt(shown: Rect, box: Rect, radii: geometry.Corners) geometry.Corners {
    const left = shown.x <= box.x + 0.01;
    const top = shown.y <= box.y + 0.01;
    const right = shown.x + shown.w >= box.x + box.w - 0.01;
    const bottom = shown.y + shown.h >= box.y + box.h - 0.01;
    return .{
        .top_left = if (top and left) radii.top_left else 0,
        .top_right = if (top and right) radii.top_right else 0,
        .bottom_right = if (bottom and right) radii.bottom_right else 0,
        .bottom_left = if (bottom and left) radii.bottom_left else 0,
    };
}

/// `radii` as an image record holds them in `b`: top-left, top-right,
/// bottom-right, bottom-left, in fixed point.
fn fixedCorners(radii: geometry.Corners) [4]u16 {
    return .{ scene.Record.fixed(radii.top_left), scene.Record.fixed(radii.top_right), scene.Record.fixed(radii.bottom_right), scene.Record.fixed(radii.bottom_left) };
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
    // A tile shown whole names every texel.
    try std.testing.expectEqual(Span{ .start = 10, .length = 40, .first = 0, .texels = 20 }, span(10, 40, 2, 0, 20, 0, 100).?);
    // Cut on both sides, it names the texels under what shows.
    try std.testing.expectEqual(Span{ .start = 14, .length = 30, .first = 2, .texels = 15 }, span(10, 40, 2, 0, 20, 14, 30).?);
    // A tile outside the box shows nothing.
    try std.testing.expectEqual(null, span(10, 40, 2, 0, 20, 60, 10));
    // The second tile of a picture longer than one starts where the first
    // ends, at one texel a pixel.
    const second = span(0, 3000, 1, 1, 3000, 0, 3000).?;
    try std.testing.expectEqual(Span{ .start = Store.tile_size, .length = 3000 - Store.tile_size, .first = 0, .texels = 3000 - Store.tile_size }, second);
}
