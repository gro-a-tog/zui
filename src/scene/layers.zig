//! The records of an element's background layers and of its mask: each
//! layer sized, placed and tiled in its boxes as css-backgrounds-3
//! §backgrounds says, a gradient as the spans between its stops, and a
//! picture as image records cut to the box it paints in.
//!
//! A gradient of n stops is n - 1 ramp records over each tile, as
//! `scene.Record.Ramp` says, with its stops placed by css-images-3
//! §color-stop-fixup. The box a layer paints in clips it to its corners'
//! curves, as css-backgrounds-3 §corner-clipping clips a background once
//! and not each tile. A tile cut by that box keeps the box's corners where
//! its own corners meet them and are round enough to hold the curve. A tile
//! that reaches into a curve some other way is drawn in pieces, one for
//! each corner it reaches, each cut by its corner as `scene.Record.Ramp.Cut`
//! says. A picture's tiles are cut to that box's rectangle, and each of its
//! records holds that box and its radii, as `scene.Record.cutBy` says.
//!
//! A namespace of functions over the records list of a segment, as
//! `image/element.zig` is.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const Atlas = @import("../text/Atlas.zig");
const Store = @import("../image/Store.zig");
const Tape = @import("../Tape.zig");
const Wake = @import("../input/Wake.zig");
const Rect = geometry.Rect;
const Record = scene.Record;
const Background = style.Background;

/// The most stops of one gradient that paint reads. Past them a gradient
/// ends at its last stop read.
pub const max_stops = 64;

/// The most tiles of one layer along each axis.
pub const max_tiles = 64;

/// An element's three boxes, in its segment's coordinates, and the radii
/// of the outer one.
pub const Boxes = struct {
    border: Rect,
    padding: Rect,
    content: Rect,
    radii: geometry.Corners,
    /// The border's widths, which the corners of the inner boxes lose.
    widths: geometry.Edges,
    /// The widths of the padding inside the border.
    padding_widths: geometry.Edges,
    /// The border box as `background-clip: border-box` clips a layer to
    /// it, which `shrunk` moves in.
    border_clip: Rect,

    /// The boxes of an element whose border box is `rect`, whose border is
    /// `widths` wide, and whose layout padding, which holds the border, is
    /// `insets`.
    pub fn of(rect: Rect, radii: geometry.Corners, widths: geometry.Edges, insets: geometry.Edges) Boxes {
        const padding_widths: geometry.Edges = .{
            .top = @max(insets.top - widths.top, 0),
            .right = @max(insets.right - widths.right, 0),
            .bottom = @max(insets.bottom - widths.bottom, 0),
            .left = @max(insets.left - widths.left, 0),
        };
        return .{
            .border = rect,
            .padding = inset(rect, widths),
            .content = inset(rect, insets),
            .radii = radii,
            .widths = widths,
            .padding_widths = padding_widths,
            .border_clip = rect,
        };
    }

    /// The boxes with the border box that clips a layer moved in by `by`
    /// on each side, as WebKit's `BleedAvoidance::ShrinkBackground` keeps
    /// a background from showing through the smoothed outer edge of an
    /// opaque border.
    pub fn shrunk(boxes: Boxes, by: f32) Boxes {
        var result = boxes;
        result.border_clip = inset(boxes.border, .all(by));
        return result;
    }

    /// The box that a layer whose `background-clip` is `which` is clipped
    /// to.
    pub fn clipOf(boxes: Boxes, which: style.paint.BoxEdge) Rect {
        return if (which == .border_box) boxes.border_clip else boxes.edge(which);
    }

    /// One of the boxes, as a layer names it.
    pub fn edge(boxes: Boxes, which: style.paint.BoxEdge) Rect {
        return switch (which) {
            .border_box => boxes.border,
            .padding_box => boxes.padding,
            .content_box => boxes.content,
        };
    }

    /// The radii of one of the boxes: those of the border box, less the
    /// widths inside it, as css-backgrounds-3 §corner-shaping shrinks
    /// them. A corner here has one radius, so it loses the mean of the two
    /// widths that meet there.
    pub fn radiiOf(boxes: Boxes, which: style.paint.BoxEdge) geometry.Corners {
        var lost = boxes.widths;
        if (which == .content_box) {
            lost.top += boxes.padding_widths.top;
            lost.right += boxes.padding_widths.right;
            lost.bottom += boxes.padding_widths.bottom;
            lost.left += boxes.padding_widths.left;
        }
        if (which == .border_box) lost = .{};
        const r = boxes.radii;
        return .{
            .top_left = @max(r.top_left - (lost.top + lost.left) / 2, 0),
            .top_right = @max(r.top_right - (lost.top + lost.right) / 2, 0),
            .bottom_right = @max(r.bottom_right - (lost.bottom + lost.right) / 2, 0),
            .bottom_left = @max(r.bottom_left - (lost.bottom + lost.left) / 2, 0),
        };
    }
};

fn inset(rect: Rect, by: geometry.Edges) Rect {
    return .{
        .x = rect.x + by.left,
        .y = rect.y + by.top,
        .w = @max(rect.w - by.left - by.right, 0),
        .h = @max(rect.h - by.top - by.bottom, 0),
    };
}

/// Where paint finds the pictures a layer names.
pub const Pictures = struct {
    target: *scene.Scene,
    atlas: *Atlas,
};

/// Appends the records of `layers` to `records`, the last layer first, as
/// CSS paints them bottom up, and returns a rectangle that holds them, or
/// null when they draw nothing.
pub fn append(gpa: Allocator, records: *std.ArrayList(Record), pictures: Pictures, boxes: Boxes, layers: []const Background) Allocator.Error!?Rect {
    var drawn: ?Rect = null;
    var i = layers.len;
    while (i > 0) {
        i -= 1;
        if (try appendLayer(gpa, records, pictures, boxes, layers[i])) |rect| {
            drawn = if (drawn) |inside| hull(inside, rect) else rect;
        }
    }
    return drawn;
}

/// Asks `store` to tell the view with `key` when a picture that `effect`'s
/// layers or mask names arrives, for each one that is loading, so that the
/// view runs again and paints it, as `Ui.image` asks for its own picture.
/// A picture a sheet names by `url()` starts to load here the first time,
/// off the frame when `wake` is given.
pub fn waitForPictures(store: *Store, gpa: Allocator, io: Io, wake: ?*Wake, effect: Tape.Effect, key: Tape.Key) Allocator.Error!void {
    for (effect.backgrounds) |layer| try waitFor(store, gpa, io, wake, layer, key);
    if (effect.mask) |mask| try waitFor(store, gpa, io, wake, mask.*, key);
}

fn waitFor(store: *Store, gpa: Allocator, io: Io, wake: ?*Wake, layer: Background, key: Tape.Key) Allocator.Error!void {
    const index = switch (layer.image) {
        .picture => |picture| store.find(picture) orelse return,
        .url => |url| try store.named(gpa, io, wake, url),
        else => return,
    };
    if (store.at(index).state == .loading) try store.wait(gpa, index, key);
}

/// Appends the records of one layer. A layer of `none` has none.
pub fn appendLayer(gpa: Allocator, records: *std.ArrayList(Record), pictures: Pictures, boxes: Boxes, layer: Background) Allocator.Error!?Rect {
    if (layer.image == .none) return null;
    const area = boxes.edge(layer.origin);
    const painted = boxes.clipOf(layer.clip);
    if (!(painted.w > 0 and painted.h > 0)) return null;
    const radii = boxes.radiiOf(layer.clip);

    var picture: ?*Store.Picture = null;
    var picture_index: u32 = 0;
    var intrinsic: ?geometry.Size = null;
    if (layer.image == .picture or layer.image == .url) {
        const store = &pictures.target.images;
        picture_index = switch (layer.image) {
            .picture => |handle| store.find(handle),
            .url => |url| store.findNamed(url),
            else => unreachable,
        } orelse return null;
        const found = store.at(picture_index);
        if (found.state != .ready) return null;
        picture = found;
        intrinsic = .{ .w = @floatFromInt(found.width), .h = @floatFromInt(found.height) };
    }
    var tile = tileSize(layer.size, intrinsic, .{ .w = area.w, .h = area.h }) orelse return null;
    if (layer.repeat_x == .round) tile.w = rounded(area.w, tile.w);
    if (layer.repeat_y == .round) tile.h = rounded(area.h, tile.h);
    if (!(tile.w > 0 and tile.h > 0)) return null;

    const position: geometry.Point = .{
        .x = area.x + layer.position.x.resolve(area.w - tile.w),
        .y = area.y + layer.position.y.resolve(area.h - tile.h),
    };
    const across = tilesAlong(layer.repeat_x, area.x, area.w, position.x, tile.w, painted.x, painted.w);
    const down = tilesAlong(layer.repeat_y, area.y, area.h, position.y, tile.h, painted.y, painted.h);

    var level: Store.Level = undefined;
    if (picture != null) {
        const scale = pictures.target.scale;
        level = try pictures.target.images.uploadFor(gpa, pictures.atlas, picture_index, tile.w * scale, tile.h * scale, pictures.target) orelse return null;
        const columns, const rows = level.tileCounts();
        try records.ensureTotalCapacity(gpa, records.items.len + @as(usize, across.count) * down.count * columns * rows);
    } else {
        const stops = stopsOf(layer.image).len;
        try records.ensureTotalCapacity(gpa, records.items.len + @as(usize, across.count) * down.count * @max(stops, 2));
    }

    var drawn: ?Rect = null;
    for (0..down.count) |row| {
        for (0..across.count) |column| {
            const rect: Rect = .{
                .x = across.first + @as(f32, @floatFromInt(column)) * across.step,
                .y = down.first + @as(f32, @floatFromInt(row)) * down.step,
                .w = tile.w,
                .h = tile.h,
            };
            const shown = intersect(rect, painted) orelse continue;
            if (picture != null) {
                appendPicture(records, level, rect, shown, painted, radii);
            } else {
                var pieces: [4]Piece = undefined;
                try appendGradient(gpa, records, layer.image, rect, piecesOf(shown, painted, radii, &pieces));
            }
            drawn = if (drawn) |inside| hull(inside, shown) else shown;
        }
    }
    return drawn;
}

/// The size of a layer's tile, as css-backgrounds-3 §background-size
/// gives it. An image with no size of its own, a gradient, takes the
/// area's size where the layer does not give one. Null when it has no area.
pub fn tileSize(size: style.paint.LayerSize, intrinsic: ?geometry.Size, area: geometry.Size) ?geometry.Size {
    const own = intrinsic orelse return switch (size) {
        .contain, .cover => area,
        .size => |given| .{
            .w = switch (given.width) {
                .auto => area.w,
                .length => |d| d.resolve(area.w),
            },
            .h = switch (given.height) {
                .auto => area.h,
                .length => |d| d.resolve(area.h),
            },
        },
    };
    if (!(own.w > 0 and own.h > 0)) return null;
    return switch (size) {
        .contain, .cover => {
            const across = area.w / own.w;
            const down = area.h / own.h;
            const factor = if (size == .contain) @min(across, down) else @max(across, down);
            return .{ .w = own.w * factor, .h = own.h * factor };
        },
        .size => |given| switch (given.width) {
            .auto => switch (given.height) {
                .auto => own,
                .length => |d| .{ .w = d.resolve(area.h) * own.w / own.h, .h = d.resolve(area.h) },
            },
            .length => |w| switch (given.height) {
                .auto => .{ .w = w.resolve(area.w), .h = w.resolve(area.w) * own.h / own.w },
                .length => |h| .{ .w = w.resolve(area.w), .h = h.resolve(area.h) },
            },
        },
    };
}

/// A tile's length made to fit a whole number of times into `area`, as
/// `round` scales it.
fn rounded(area: f32, length: f32) f32 {
    if (!(length > 0)) return length;
    const count = @max(@round(area / length), 1);
    return area / count;
}

/// Where the tiles of one axis are: the first, the step to the next, and
/// how many reach the box they paint in.
pub const Tiles = struct { first: f32, step: f32, count: u32 };

/// The tiles along one axis of a layer that repeats as `repeat` says, in
/// an area from `start` of `length`, whose tile at `position` is `tile`
/// long, painted in a box from `paint_start` of `paint_length`.
pub fn tilesAlong(repeat: style.paint.Repeat, start: f32, length: f32, position: f32, tile: f32, paint_start: f32, paint_length: f32) Tiles {
    switch (repeat) {
        .no_repeat => return .{ .first = position, .step = tile, .count = 1 },
        .space => {
            const fits = @floor(length / tile);
            if (fits < 2) return .{ .first = position, .step = tile, .count = 1 };
            const gap = (length - fits * tile) / (fits - 1);
            return .{ .first = start, .step = tile + gap, .count = @min(@as(u32, @trunc(fits)), max_tiles) };
        },
        .repeat, .round => {
            const back = @ceil((position - paint_start) / tile);
            const first = position - back * tile;
            const count = @ceil((paint_start + paint_length - first) / tile);
            return .{ .first = first, .step = tile, .count = @trunc(std.math.clamp(count, 0, max_tiles)) };
        },
    }
}

/// A part of a tile that one gradient record draws: its rectangle, and its
/// own corners or the corner of the box that cuts it.
pub const Piece = struct {
    rect: Rect,
    radii: geometry.Corners = .{},
    cut: ?Record.Ramp.Cut = null,
};

/// The pieces that draw `shown`, a tile cut to `painted`, a box with
/// `radii`, into `out`. A tile that reaches into no corner's curve, or
/// only into the curves of corners it shares with the box and whose radius
/// is at most half its shorter side, is one piece with those corners
/// rounded and the rest square, as a quad draws its own. Any other is cut
/// at the box's middle between each two corners it reaches, and each piece
/// is cut by the corner it reaches, as `Record.Ramp.Cut` says.
pub fn piecesOf(shown: Rect, painted: Rect, radii: geometry.Corners, out: *[4]Piece) []Piece {
    // A renderer rounds the box's own quad no more than half its shorter
    // side, and the layers follow that curve.
    const largest = @min(painted.w, painted.h) / 2;
    const r: [4]f32 = .{ @min(radii.top_left, largest), @min(radii.top_right, largest), @min(radii.bottom_right, largest), @min(radii.bottom_left, largest) };
    const reached = reachedCorners(shown, painted, r);
    const left = shown.x <= painted.x + 0.01;
    const top = shown.y <= painted.y + 0.01;
    const right = shown.x + shown.w >= painted.x + painted.w - 0.01;
    const bottom = shown.y + shown.h >= painted.y + painted.h - 0.01;
    const shares: [4]bool = .{ top and left, top and right, bottom and right, bottom and left };
    const fits = @min(shown.w, shown.h) / 2;
    var is_whole = true;
    var own: [4]f32 = @splat(0);
    for (reached, shares, r, &own) |is_reached, is_shared, radius, *corner| {
        if (!is_reached) continue;
        if (!is_shared or radius > fits) is_whole = false;
        corner.* = radius;
    }
    if (is_whole) {
        out[0] = .{ .rect = shown, .radii = .{ .top_left = own[0], .top_right = own[1], .bottom_right = own[2], .bottom_left = own[3] } };
        return out[0..1];
    }

    const split_x = (reached[0] or reached[3]) and (reached[1] or reached[2]);
    const split_y = (reached[0] or reached[1]) and (reached[2] or reached[3]);
    const middle_x = painted.x + painted.w / 2;
    const middle_y = painted.y + painted.h / 2;
    const columns: [2][2]f32 = if (split_x) .{ .{ shown.x, middle_x }, .{ middle_x, shown.x + shown.w } } else .{ .{ shown.x, shown.x + shown.w }, undefined };
    const rows: [2][2]f32 = if (split_y) .{ .{ shown.y, middle_y }, .{ middle_y, shown.y + shown.h } } else .{ .{ shown.y, shown.y + shown.h }, undefined };
    var count: usize = 0;
    for (rows[0..if (split_y) 2 else 1], 0..) |row, down| {
        for (columns[0..if (split_x) 2 else 1], 0..) |column, across| {
            const rect: Rect = .{ .x = column[0], .y = row[0], .w = column[1] - column[0], .h = row[1] - row[0] };
            var by: Record.Ramp.Cut = .{ .corner = .top_left, .radius = 0, .reach = .{ 0, 0 }, .seams = .{
                .left = split_x and across == 1,
                .top = split_y and down == 1,
                .right = split_x and across == 0,
                .bottom = split_y and down == 0,
            } };
            // A piece reaches into one corner's curve at most, since the
            // middle lies between every two.
            for (reachedCorners(rect, painted, r), 0..) |is_reached, corner| {
                if (!is_reached) continue;
                by.corner = @fromBackingInt(@as(u2, @intCast(corner)));
                by.radius = r[corner];
                const is_right = corner == 1 or corner == 2;
                const is_bottom = corner == 2 or corner == 3;
                by.reach = .{
                    if (is_right) painted.x + painted.w - (rect.x + rect.w) else rect.x - painted.x,
                    if (is_bottom) painted.y + painted.h - (rect.y + rect.h) else rect.y - painted.y,
                };
            }
            out[count] = .{ .rect = rect, .cut = by };
            count += 1;
        }
    }
    return out[0..count];
}

/// Which corners of `painted`, whose radii are `r`, `rect` reaches into:
/// the square of each corner's radius that holds its curve.
fn reachedCorners(rect: Rect, painted: Rect, r: [4]f32) [4]bool {
    return .{
        r[0] > 0 and rect.x < painted.x + r[0] and rect.y < painted.y + r[0],
        r[1] > 0 and rect.x + rect.w > painted.x + painted.w - r[1] and rect.y < painted.y + r[1],
        r[2] > 0 and rect.x + rect.w > painted.x + painted.w - r[2] and rect.y + rect.h > painted.y + painted.h - r[2],
        r[3] > 0 and rect.x < painted.x + r[3] and rect.y + rect.h > painted.y + painted.h - r[3],
    };
}

fn stopsOf(image: style.paint.Image) []const style.Stop {
    return switch (image) {
        .linear => |g| g.stops,
        .radial => |g| g.stops,
        .conic => |g| g.stops,
        .none, .picture, .url => &.{},
    };
}

/// Where each stop of a gradient is, along it from 0 to 1, as
/// css-images-3 §color-stop-fixup places them: a stop with no position
/// goes at the start, at the end, or half way between its neighbors, and
/// none goes before one ahead of it. `basis` is how many pixels, or for a
/// conic gradient degrees, one is.
pub fn place(stops: []const style.Stop, basis: f32, out: []f32) []f32 {
    const n = @min(stops.len, out.len);
    const placed = out[0..n];
    var known: [max_stops]bool = undefined;
    for (stops[0..n], placed, known[0..n]) |stop, *at, *is_known| {
        is_known.* = stop.at != null;
        at.* = if (stop.at) |d| d.px / @max(basis, 1e-6) + d.percent else 0;
    }
    if (n == 0) return placed;
    if (!known[0]) {
        placed[0] = 0;
        known[0] = true;
    }
    if (!known[n - 1]) {
        placed[n - 1] = @max(1, placed[0]);
        known[n - 1] = true;
    }
    var farthest = placed[0];
    for (placed, known[0..n]) |*at, is_known| {
        if (!is_known) continue;
        at.* = @max(at.*, farthest);
        farthest = at.*;
    }
    var i: usize = 0;
    while (i < n) {
        if (known[i]) {
            i += 1;
            continue;
        }
        var j = i;
        while (!known[j]) j += 1;
        const from = placed[i - 1];
        const to = placed[j];
        const steps: f32 = @floatFromInt(j - i + 1);
        for (i..j, 1..) |k, step| placed[k] = from + (to - from) * @as(f32, @floatFromInt(step)) / steps;
        i = j;
    }
    return placed;
}

/// Appends the ramps of a gradient whose tile is `tile`, drawn in
/// `pieces`, as `piecesOf` gives them. Room for the ramps of one piece is
/// there already.
fn appendGradient(gpa: Allocator, records: *std.ArrayList(Record), image: style.paint.Image, tile: Rect, pieces: []const Piece) Allocator.Error!void {
    const stops = stopsOf(image);
    if (stops.len == 0) return;
    // `appendLayer` makes room for one piece of each tile. A tile split in
    // pieces needs more, and this asks with the call `appendLayer` makes,
    // since a new call of `ensureUnusedCapacity` took it out of line in
    // `paintText` and cost the benchmark's `small text` 1.8%.
    if (pieces.len > 1) try records.ensureTotalCapacity(gpa, records.items.len + pieces.len * @max(stops.len, 2));
    var positions: [max_stops]f32 = undefined;
    var shape: Record.Ramp.Shape = undefined;
    var origin: geometry.Point = undefined;
    var size: [2]f32 = undefined;
    var angle: f32 = 0;
    var repeating = false;
    const center: geometry.Point = .{ .x = tile.x + tile.w / 2, .y = tile.y + tile.h / 2 };
    var placed: []f32 = undefined;
    switch (image) {
        .linear => |g| {
            shape = .linear;
            repeating = g.repeating;
            const radians = g.angle * (std.math.tau / 360.0);
            const direction: geometry.Point = .{ .x = @sin(radians), .y = -@cos(radians) };
            const line = @max(@abs(tile.w * direction.x) + @abs(tile.h * direction.y), 1e-3);
            placed = place(stops, line, &positions);
            const first, const period = periodOf(placed, repeating);
            if (repeating) {
                // A repeating line holds where its period starts and how
                // long it is, which whole pixels of stripes keep exact.
                const start = first - 0.5;
                origin = .{ .x = center.x + direction.x * start * line, .y = center.y + direction.y * start * line };
                size = .{ line * period, 0 };
            } else {
                origin = .{ .x = tile.x, .y = tile.y };
                size = .{ tile.w, tile.h };
            }
            angle = g.angle;
        },
        .radial => |g| {
            shape = .radial;
            repeating = g.repeating;
            const c: geometry.Point = .{ .x = tile.x + g.center.x.resolve(tile.w), .y = tile.y + g.center.y.resolve(tile.h) };
            const radii_xy = radiiOf(g, c, tile);
            placed = place(stops, radii_xy[0], &positions);
            const first, const period = periodOf(placed, repeating);
            origin = c;
            size = .{ radii_xy[0] * period, radii_xy[1] * period };
            angle = if (repeating) first / period - @floor(first / period) else 0;
        },
        .conic => |g| {
            shape = .conic;
            repeating = g.repeating;
            origin = .{ .x = tile.x + g.center.x.resolve(tile.w), .y = tile.y + g.center.y.resolve(tile.h) };
            placed = place(stops, 360, &positions);
            const first, const period = periodOf(placed, repeating);
            size = .{ period, 0 };
            angle = g.from + first * 360;
        },
        .none, .picture, .url => unreachable,
    }
    if (repeating) {
        const first, const period = periodOf(placed, true);
        for (placed) |*at| at.* = (at.* - first) / period;
    }
    for (pieces) |piece| {
        const relative: geometry.Point = .{ .x = origin.x - piece.rect.x, .y = origin.y - piece.rect.y };
        if (placed.len == 1) {
            records.appendAssumeCapacity(.ramp(piece.rect, piece.radii, .{
                .shape = shape,
                .extends_before = true,
                .extends_after = true,
                .origin = relative,
                .size = size,
                .angle = angle,
                .range = .{ placed[0], placed[0] },
                .from = stops[0].color,
                .to = stops[0].color,
                .cut = piece.cut,
            }));
            continue;
        }
        const last = placed.len - 2;
        for (0..placed.len - 1) |i| {
            const extends_before = i == 0 and !repeating;
            const extends_after = i == last and !repeating;
            // A span between two stops at one place draws nothing.
            if (placed[i + 1] <= placed[i] and !extends_before and !extends_after) continue;
            records.appendAssumeCapacity(.ramp(piece.rect, piece.radii, .{
                .shape = shape,
                .repeating = repeating,
                .extends_before = extends_before,
                .extends_after = extends_after,
                .origin = relative,
                .size = size,
                .angle = angle,
                .range = .{ clampRange(placed[i]), clampRange(placed[i + 1]) },
                .from = stops[i].color,
                .to = stops[i + 1].color,
                .cut = piece.cut,
            }));
        }
    }
}

/// Where a repeating gradient's period starts and how long it is, or 0 and
/// 1 for one that does not repeat or whose stops are all at one place.
fn periodOf(placed: []const f32, repeating: bool) [2]f32 {
    if (!repeating or placed.len < 2) return .{ 0, 1 };
    const period = placed[placed.len - 1] - placed[0];
    if (!(period > 1e-4)) return .{ 0, 1 };
    return .{ placed[0], period };
}

/// A stop's place as a ramp record holds it.
fn clampRange(t: f32) f32 {
    return std.math.clamp(t, -7.99, 7.99);
}

/// The radii of a radial gradient's ending shape, across and down, as
/// css-images-3 §radial-size sizes it, centered at `c` in `tile`.
fn radiiOf(gradient: style.Radial, c: geometry.Point, tile: Rect) [2]f32 {
    const left = @abs(c.x - tile.x);
    const right = @abs(tile.x + tile.w - c.x);
    const top = @abs(c.y - tile.y);
    const bottom = @abs(tile.y + tile.h - c.y);
    const near: [2]f32 = .{ @min(left, right), @min(top, bottom) };
    const far: [2]f32 = .{ @max(left, right), @max(top, bottom) };
    const tiny = 1e-3;
    switch (gradient.extent) {
        .radii => |r| {
            const x = @max(r.x.resolve(tile.w), tiny);
            return if (gradient.circle) .{ x, x } else .{ x, @max(r.y.resolve(tile.h), tiny) };
        },
        .closest_side, .farthest_side => {
            const sides = if (gradient.extent == .closest_side) near else far;
            if (gradient.circle) {
                const r = if (gradient.extent == .closest_side) @min(sides[0], sides[1]) else @max(sides[0], sides[1]);
                return .{ @max(r, tiny), @max(r, tiny) };
            }
            return .{ @max(sides[0], tiny), @max(sides[1], tiny) };
        },
        .closest_corner, .farthest_corner => {
            const corner = if (gradient.extent == .closest_corner) near else far;
            if (gradient.circle) {
                const r = @max(@sqrt(corner[0] * corner[0] + corner[1] * corner[1]), tiny);
                return .{ r, r };
            }
            // The ellipse through the corner with the shape the sides give
            // it, which is the side's shape grown by the square root of two.
            const sides = if (gradient.extent == .closest_corner) near else far;
            if (!(sides[0] > 0 and sides[1] > 0)) return .{ tiny, tiny };
            return .{ sides[0] * std.math.sqrt2, sides[1] * std.math.sqrt2 };
        },
    }
}

/// Appends the image records of one tile of a picture, `rect`, cut to
/// `shown`: one for each tile in the atlas of `level`, the level of the
/// picture that the tile's size samples, as `Store.uploadFor` picks it.
/// Each is cut by
/// `painted`, the box the layer paints in, rounded by `radii`, as
/// css-backgrounds-3 §corner-clipping clips a background, so that a corner
/// rounder than the tile under it rounds the tiles it reaches.
fn appendPicture(records: *std.ArrayList(Record), level: Store.Level, rect: Rect, shown: Rect, painted: Rect, radii: geometry.Corners) void {
    const is_round = radii.top_left > 0 or radii.top_right > 0 or radii.bottom_right > 0 or radii.bottom_left > 0;
    const columns, const rows = level.tileCounts();
    const scale_x = rect.w / @as(f32, @floatFromInt(level.width));
    const scale_y = rect.h / @as(f32, @floatFromInt(level.height));
    for (0..rows) |row| {
        const down = cut(rect.y, rect.h, scale_y, row, level.height, shown.y, shown.h) orelse continue;
        for (0..columns) |column| {
            const across = cut(rect.x, rect.w, scale_x, column, level.width, shown.x, shown.w) orelse continue;
            const cell = level.tiles[row * columns + column];
            const record: Record = .image(
                .{ .x = across.start, .y = down.start, .w = across.length, .h = down.length },
                .{ .x = cell.rect.x + across.first, .y = cell.rect.y + down.first, .w = across.texels, .h = down.texels },
                cell.page,
                .rgb(0xffffff),
            );
            records.appendAssumeCapacity(if (is_round) record.cutBy(painted, radii) else record);
        }
    }
}

/// What tile `index` of a picture covers along one axis, as the `span` of
/// `image/element.zig` measures it.
const Cut = struct { start: f32, length: f32, first: u16, texels: u16 };

fn cut(start: f32, length: f32, scale: f32, index: usize, extent: u32, low: f32, box: f32) ?Cut {
    const first_texel: u32 = @intCast(index * Store.tile_size);
    const last_texel = @min(first_texel + Store.tile_size, extent);
    const tile_texels = last_texel - first_texel;
    const from = start + @as(f32, @floatFromInt(first_texel)) * scale;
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

fn intersect(a: Rect, b: Rect) ?Rect {
    const x = @max(a.x, b.x);
    const y = @max(a.y, b.y);
    const right = @min(a.x + a.w, b.x + b.w);
    const bottom = @min(a.y + a.h, b.y + b.h);
    if (!(right > x and bottom > y)) return null;
    return .{ .x = x, .y = y, .w = right - x, .h = bottom - y };
}

fn hull(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(a.x + a.w, b.x + b.w) - x, .h = @max(a.y + a.h, b.y + b.h) - y };
}

const testing = std.testing;

test place {
    var out: [8]f32 = undefined;
    // With no positions, the stops spread evenly from 0 to 1.
    try testing.expectEqualSlices(f32, &.{ 0, 0.5, 1 }, place(&.{ .{ .color = .rgb(0) }, .{ .color = .rgb(0) }, .{ .color = .rgb(0) } }, 100, &out));
    // A position in pixels is a share of the basis, and one behind a stop
    // ahead of it moves up to it.
    try testing.expectEqualSlices(f32, &.{ 0.25, 0.25, 0.625, 1 }, place(&.{
        .{ .color = .rgb(0), .at = .pixels(50) },
        .{ .color = .rgb(0), .at = .share(0.1) },
        .{ .color = .rgb(0) },
        .{ .color = .rgb(0) },
    }, 200, &out));
}

test tilesAlong {
    // A layer that repeats starts a whole number of tiles before its
    // position, at or before the box it paints in.
    try testing.expectEqual(Tiles{ .first = -5, .step = 20, .count = 6 }, tilesAlong(.repeat, 0, 100, 15, 20, 0, 100));
    // `space` puts whole tiles at both ends with the space between them.
    try testing.expectEqual(Tiles{ .first = 0, .step = 35, .count = 3 }, tilesAlong(.space, 0, 100, 0, 30, 0, 100));
    try testing.expectEqual(Tiles{ .first = 30, .step = 20, .count = 1 }, tilesAlong(.no_repeat, 0, 100, 30, 20, 0, 100));
}

test tileSize {
    const area: geometry.Size = .{ .w = 200, .h = 100 };
    // A gradient takes the area's size where the layer gives none.
    try testing.expectEqual(area, tileSize(.auto, null, area).?);
    // A picture keeps its proportion: `contain` fits it inside, `cover`
    // covers the area.
    try testing.expectEqual(geometry.Size{ .w = 100, .h = 100 }, tileSize(.contain, .{ .w = 50, .h = 50 }, area).?);
    try testing.expectEqual(geometry.Size{ .w = 200, .h = 200 }, tileSize(.cover, .{ .w = 50, .h = 50 }, area).?);
    try testing.expectEqual(geometry.Size{ .w = 40, .h = 20 }, tileSize(.{ .size = .{ .width = .{ .length = .pixels(40) } } }, .{ .w = 80, .h = 40 }, area).?);
}

/// A window's wake queue whose loop is an event that a test waits on, as
/// `image/test.zig` has one.
const Inbox = struct {
    wake: @import("../input.zig").Wake = .init(notify),
    woken: std.Io.Event = .unset,

    fn notify(wake: *@import("../input.zig").Wake, io: std.Io) void {
        const inbox: *Inbox = @fieldParentPtr("wake", wake);
        inbox.woken.set(io);
    }

    fn deliver(inbox: *Inbox, window: anytype) !void {
        try inbox.woken.wait(testing.io);
        inbox.woken.reset();
        var buffer: [@import("../input.zig").Wake.capacity]@import("../input.zig").Wake.Token = undefined;
        try window.wake(inbox.wake.drain(testing.io, &buffer));
    }
};

/// A view of one element whose background layers are `layers`.
const Layered = struct {
    pub const Props = struct { layers: *const []const Background, runs: *u32 };

    pub fn render(_: *Layered, ui: *@import("../Ui.zig"), props: Props) !void {
        props.runs.* += 1;
        ui.close(ui.open(.{ .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 }, .backgrounds = props.layers.* }));
    }
};

test "a picture in a background layer wakes its view when it arrives" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const pattern: [2 * 2 * 4]u8 = @splat(0xff);
    const encoded = try @import("../image.zig").encodePng(gpa, 2, 2, &pattern);
    defer gpa.free(encoded);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "tile.png", .data = encoded });

    var inbox: Inbox = .{};
    var runs: u32 = 0;
    var shown: []const Background = &.{};
    var window: @import("../testing.zig").Window = try .init(gpa, testing.io, Layered, .{ .layers = &shown, .runs = &runs }, .{ .wake = &inbox.wake });
    defer window.deinit();
    const layer = [_]Background{.{ .image = .{ .picture = try window.loadImage(tmp.dir, "tile.png") } }};
    shown = &layer;
    try window.frame();
    try testing.expectEqual(1, runs);
    try testing.expectEqual(0, imageRecords(&window.core.scene));
    // The load ends off the frame, and the view runs again and paints it.
    try inbox.deliver(&window);
    try testing.expect(window.needsFrame());
    try window.frame();
    try testing.expectEqual(2, runs);
    try testing.expect(imageRecords(&window.core.scene) > 0);
}

fn imageRecords(drawn: *const scene.Scene) usize {
    var count: usize = 0;
    for (drawn.segments.items) |segment| {
        for (segment.records.items) |record| count += @intFromBool(record.kind == .image);
    }
    return count;
}
