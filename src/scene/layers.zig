//! The records of an element's background layers and its mask, each layer
//! sized, placed and tiled in its boxes (css-backgrounds-3 §backgrounds). A
//! gradient is n - 1 ramp records over each tile, with stops placed by
//! css-images-3 §color-stop-fixup. The layer's box clips it to its corners'
//! curves once, not each tile (§corner-clipping).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const Atlas = @import("../text/Atlas.zig");
const Store = @import("../image/Store.zig");
const css_color = @import("../css/color.zig");
const Tape = @import("../Tape.zig");
const layout_position = @import("../layout/position.zig");
const Wake = @import("../input/Wake.zig");
const composed_image = @import("composed_image.zig");
const fit = @import("../image/fit.zig");
const Rect = geometry.Rect;
const Record = scene.Record;
const Background = style.Background;

/// The most stops of one gradient that paint reads. Past them a gradient
/// ends at its last stop read.
pub const max_stops = 64;

/// The most tiles of one layer. A layer of more draws its image larger,
/// so that this many fill its box.
const max_tiles = 1 << 16;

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
    /// Where a mask layer of `mask-clip: no-clip` paints: all that its
    /// group draws, which the border box is until the group says more.
    unclipped: Rect,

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
            // The corners of the inner boxes lose the widths from the
            // radii a renderer draws the border box with.
            .radii = scene.fitCorners(radii, .{ .w = rect.w, .h = rect.h }),
            .widths = widths,
            .padding_widths = padding_widths,
            .border_clip = rect,
            .unclipped = rect,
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

    /// The box a layer whose `background-clip` is `which` is clipped to. A layer
    /// clipped to the text paints in the border box, and the glyphs cut it.
    /// `scene.zig` hands a `border-area` layer over as one clipped to the text.
    pub fn clipOf(boxes: Boxes, which: style.paint.BoxEdge) Rect {
        return switch (which) {
            .border_box, .text => boxes.border_clip,
            .border_area, .border_area_text => unreachable,
            .no_clip => boxes.unclipped,
            .padding_box, .content_box => boxes.edge(which),
        };
    }

    /// One of the boxes, as a layer names it. A layer is placed in no
    /// clip that is not a box, which the parse refuses, so those give the
    /// border box.
    pub fn edge(boxes: Boxes, which: style.paint.BoxEdge) Rect {
        return switch (which) {
            .border_box, .text, .no_clip => boxes.border,
            .border_area, .border_area_text => unreachable,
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
        std.safety.assert(!which.isBorderArea());
        if (which == .border_box or which == .text) lost = .{};
        if (which == .no_clip) return .{};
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

/// Where paint finds the pictures a layer names, and how it draws them.
pub const Pictures = struct {
    target: *scene.Scene,
    atlas: *Atlas,
    /// What the element declares, whose group of images says how it draws them.
    decor: ?*const Tape.Decor = null,
    /// The tape of `decor` where a layer lies in the boxes of its element, and
    /// null where it lies in another box.
    tape: ?*const Tape = null,

    fn isNearest(pictures: Pictures) bool {
        const own = pictures.group() orelse return false;
        return own.rendering.isNearest();
    }

    fn turn(pictures: Pictures) Store.Turn {
        const own = pictures.group() orelse return .from_image;
        return own.turn;
    }

    fn group(pictures: Pictures) ?*const style.Images {
        const decor = pictures.decor orelse return null;
        return decor.effect.images;
    }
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

/// Asks the store of `target` to tell the view with `key` when each loading
/// picture that `effect`'s layers or mask names arrives. A picture a sheet
/// names by `url()` starts to load here the first time, off the frame when
/// `wake` is given, and of a set the one that the window's scale takes. Marks
/// `tape` where a filter of an image needs a run to draw in.
pub fn waitForPictures(target: *scene.Scene, gpa: Allocator, io: Io, wake: ?*Wake, tape: *Tape, effect: Tape.Effect, key: Tape.Key) Allocator.Error!void {
    const turn: Store.Turn = if (effect.images) |group| group.turn else .from_image;
    for (effect.backgrounds) |layer| try waitFor(target, gpa, io, wake, tape, layer.image, turn, key);
    const images = effect.images orelse return;
    for (images.mask) |layer| try waitFor(target, gpa, io, wake, tape, layer.image, turn, key);
    if (images.border) |border| try waitFor(target, gpa, io, wake, tape, border.source, turn, key);
    if (images.mask_border) |border| try waitFor(target, gpa, io, wake, tape, border.source, turn, key);
}

/// Does for `image` alone, turned as `turn` says, what `waitForPictures` does
/// for each layer.
pub fn waitForPicture(target: *scene.Scene, gpa: Allocator, io: Io, wake: ?*Wake, tape: *Tape, image: style.paint.Image, turn: Store.Turn, key: Tape.Key) Allocator.Error!void {
    return waitFor(target, gpa, io, wake, tape, image, turn, key);
}

fn waitFor(target: *scene.Scene, gpa: Allocator, io: Io, wake: ?*Wake, tape: *Tape, image: style.paint.Image, turn: Store.Turn, key: Tape.Key) Allocator.Error!void {
    const store = &target.images;
    const index = switch (image.resolved(target.scale).image) {
        .picture => |picture| store.find(picture) orelse return,
        .url => |url| try store.named(gpa, io, wake, url, turn),
        .composed => |composed| switch (composed.*) {
            .filter => |filtered| {
                if (style.Filter.spreads(filtered.filter)) try tape.markStepped(gpa);
                return waitFor(target, gpa, io, wake, tape, filtered.image, turn, key);
            },
            .cross_fade => |faded| {
                for (faded) |one| try waitFor(target, gpa, io, wake, tape, one.image, turn, key);
                return;
            },
            .fallback => |backed| return waitFor(target, gpa, io, wake, tape, backed.image, turn, key),
            .placed => |placed| return waitFor(target, gpa, io, wake, tape, placed.image, turn, key),
            .calculated => return,
        },
        .none, .linear, .radial, .conic, .set => return,
    };
    if (store.at(index).state == .loading) try store.wait(gpa, index, key);
}

/// Appends the records of one layer. A layer of `none` has none.
pub fn appendLayer(gpa: Allocator, records: *std.ArrayList(Record), pictures: Pictures, boxes: Boxes, layer: Background) Allocator.Error!?Rect {
    return appendPlain(gpa, records, pictures, layer, boxes.edge(layer.origin), boxes.clipOf(layer.clip), boxes.radiiOf(layer.clip));
}

/// Appends the records of one layer placed and sized in `area`, a box that is
/// none of the element's, which paints inside `painted`, a box whose corners have
/// `radii`.
pub fn appendPlaced(gpa: Allocator, records: *std.ArrayList(Record), pictures: Pictures, layer: Background, area: Rect, painted: Rect, radii: geometry.Corners) Allocator.Error!?Rect {
    var apart = pictures;
    apart.tape = null;
    return appendPlain(gpa, records, apart, layer, area, painted, radii);
}

/// `appendTiles` for most layers.
fn appendPlain(gpa: Allocator, records: *std.ArrayList(Record), pictures: Pictures, layer: Background, area: Rect, painted: Rect, radii: geometry.Corners) Allocator.Error!?Rect {
    return appendTiles(false, gpa, records, pictures, layer, layer.position, area, painted, radii);
}

/// `appendTiles` for a layer that is rare to it.
noinline fn appendRare(gpa: Allocator, records: *std.ArrayList(Record), pictures: Pictures, layer: Background, area: Rect, painted: Rect, radii: geometry.Corners) Allocator.Error!?Rect {
    var inner = layer;
    var spot: style.paint.AnyPosition = .{ .x = .{ .distance = layer.position.x }, .y = .{ .distance = layer.position.y } };
    if (layer.image == .composed and layer.image.composed.* == .placed) {
        const placed = layer.image.composed.placed;
        inner.image = placed.image;
        spot = placed.position;
    }
    // One tile lies by where the box stood before its edges moved to device
    // pixels.
    var exact = area;
    if (pictures.tape) |tape| {
        const off = layout_position.cornerOffOf(tape, pictures.decor.?.node);
        if (layer.repeat_x == .no_repeat) exact.x += off.x;
        if (layer.repeat_y == .no_repeat) exact.y += off.y;
    }
    return appendTiles(true, gpa, records, pictures, inner, spot, exact, painted, radii);
}

/// `appendPlaced` of a layer that lies at `spot`, with `is_rare` for an image
/// made of others, for a place that a math function gives, for tiles that
/// `round` fits and for one tile alone. A copy of its own for those, since the
/// calls they take would cost every other layer registers.
fn appendTiles(comptime is_rare: bool, gpa: Allocator, records: *std.ArrayList(Record), pictures: Pictures, layer: Background, spot: if (is_rare) style.paint.AnyPosition else style.paint.Position, area: Rect, painted: Rect, radii: geometry.Corners) Allocator.Error!?Rect {
    if (layer.image == .none) return null;
    if (!(painted.w > 0 and painted.h > 0)) return null;
    const image, const found = if (is_rare) composed_image.find(pictures, layer.image) orelse return null else find(pictures, layer.image);
    if (!is_rare) {
        if (found == .missing and image != .composed) return null;
        if (found == .missing or isRareRepeat(layer.repeat_x) or isRareRepeat(layer.repeat_y)) return appendRare(gpa, records, pictures, layer, area, painted, radii);
    }
    // A gradient that no size is given fills the area it is placed in.
    var tile: geometry.Size = if (!is_rare and found == .gradient and layer.size.isAuto()) .{ .w = area.w, .h = area.h } else tileSize(layer.size, found.size(), .{ .w = area.w, .h = area.h }) orelse return null;
    if (is_rare) tile = roundedTile(layer, tile, .{ .w = area.w, .h = area.h });
    if (!(tile.w > 0 and tile.h > 0)) return null;

    var position: geometry.Point = .{
        .x = area.x + spot.x.resolve(area.w - tile.w),
        .y = area.y + spot.y.resolve(area.h - tile.h),
    };
    if (is_rare) {
        if (layer.repeat_x == .no_repeat) fit.land(&position.x, &tile.w, pictures.target.scale);
        if (layer.repeat_y == .no_repeat) fit.land(&position.y, &tile.h, pictures.target.scale);
    }
    var across = tilesAlong(layer.repeat_x, area.x, area.w, position.x, tile.w, painted.x, painted.w);
    var down = tilesAlong(layer.repeat_y, area.y, area.h, position.y, tile.h, painted.y, painted.h);
    if (across.count > 1 or down.count > 1) {
        // Tiles with a space between them end one by one, as rare ones may.
        if (!is_rare and found == .picture and (layer.repeat_x == .space or layer.repeat_y == .space)) return appendRare(gpa, records, pictures, layer, area, painted, radii);
        spreadTiles(pictures, layer, if (is_rare) found.plain() else found, area, painted, position, &tile, &across, &down);
    }

    if (is_rare) {
        const placement: composed_image.Placement = .{
            .first = .{ .x = across.first, .y = down.first, .w = tile.w, .h = tile.h },
            .step = .{ .w = across.step, .h = down.step },
            .columns = across.count,
            .rows = down.count,
            .own = tile,
            .painted = painted,
            .radii = radii,
        };
        return placement.append(gpa, records, pictures, image, found);
    }
    var prepared: Prepared = undefined;
    if (!try prepared.init(gpa, records, pictures, image, found, tile, tile, @as(usize, across.count) * down.count)) return null;
    var drawn: ?Rect = null;
    for (0..down.count) |row| {
        for (0..across.count) |column| {
            const rect: Rect = .{
                .x = across.first + @as(f32, @floatFromInt(column)) * across.step,
                .y = down.first + @as(f32, @floatFromInt(row)) * down.step,
                .w = tile.w,
                .h = tile.h,
            };
            if (try prepared.appendTile(gpa, records, rect, painted, radii)) |shown| {
                drawn = if (drawn) |inside| hull(inside, shown) else shown;
            }
        }
    }
    return drawn;
}

/// Whether `repeat` is `round` or `no-repeat`, which one bit tells from the
/// others.
inline fn isRareRepeat(repeat: style.paint.Repeat) bool {
    comptime std.safety.assert(@backingInt(style.paint.Repeat.round) & @backingInt(style.paint.Repeat.no_repeat) == 1);
    return @backingInt(repeat) & 1 != 0;
}

/// Draws the tiles of a layer larger where fewer show the same or
/// `max_tiles` are too few. Out of line, as most layers draw one tile.
noinline fn spreadTiles(pictures: Pictures, layer: Background, found: Found, area: Rect, painted: Rect, placed: geometry.Point, tile: *geometry.Size, across: *Tiles, down: *Tiles) void {
    var position = placed;
    if (found == .picture) {
        // A picture of one column of texels looks the same however often it
        // repeats across, and so does one of one row down.
        const texels = pictures.target.images.at(found.picture.index);
        if (texels.width == 1 and layer.repeat_x == .repeat) {
            position.x = painted.x;
            tile.w = painted.w;
        }
        if (texels.height == 1 and layer.repeat_y == .repeat) {
            position.y = painted.y;
            tile.h = painted.h;
        }
    } else if (gradientOf(layer.image) == .linear and gradientOf(layer.image).linear.to_corner == null) {
        // So does a gradient straight down or up repeated across, and one
        // straight across repeated down.
        const angle = @mod(gradientOf(layer.image).linear.angle, 180);
        if (angle == 0 and layer.repeat_x == .repeat) {
            position.x = painted.x;
            tile.w = painted.w;
        }
        if (angle == 90 and layer.repeat_y == .repeat) {
            position.y = painted.y;
            tile.h = painted.h;
        }
    }
    const pixel = 1 / pictures.target.scale;
    if (layer.repeat_x == .repeat) tile.w = coarsened(tile.w, pixel);
    if (layer.repeat_y == .repeat) tile.h = coarsened(tile.h, pixel);
    across.* = tilesAlong(layer.repeat_x, area.x, area.w, position.x, tile.w, painted.x, painted.w);
    down.* = tilesAlong(layer.repeat_y, area.y, area.h, position.y, tile.h, painted.y, painted.h);
    const count = @as(u64, across.count) * down.count;
    if (count <= max_tiles) return;
    const factor = @ceil(@sqrt(@as(f32, @floatFromInt(count)) / max_tiles));
    tile.* = .{ .w = tile.w * factor, .h = tile.h * factor };
    across.* = tilesAlong(layer.repeat_x, area.x, area.w, position.x, tile.w, painted.x, painted.w);
    down.* = tilesAlong(layer.repeat_y, area.y, area.h, position.y, tile.h, painted.y, painted.h);
}

/// What an image draws from the store of `pictures`: none for a gradient, and
/// missing for a picture that is not ready, which draws nothing.
pub const Found = union(enum) {
    gradient,
    missing,
    /// The picture's slot, and its own size in logical pixels.
    picture: struct { index: u32, width: f32, height: f32 },

    /// The picture's own size, or null for a gradient, which has none.
    pub fn size(found: Found) ?geometry.Size {
        return switch (found) {
            .picture => |p| .{ .w = p.width, .h = p.height },
            .gradient, .missing => null,
        };
    }
};

/// The image that `named` stands for in the window of `pictures`, never a set,
/// and what it draws. Inlined for a gradient, which stands for itself. An
/// image made of others is missing here, and `composed_image.find` finds it.
pub inline fn find(pictures: Pictures, named: style.paint.Image) struct { style.paint.Image, Found } {
    return switch (named) {
        .none, .linear, .radial, .conic => .{ named, .gradient },
        .picture, .url, .set, .composed => findPicture(pictures, named),
    };
}

/// `find` for a picture or a set of images.
noinline fn findPicture(pictures: Pictures, named: style.paint.Image) struct { style.paint.Image, Found } {
    const chosen = named.resolved(pictures.target.scale);
    const store = &pictures.target.images;
    const index = switch (chosen.image) {
        .picture => |handle| store.find(handle),
        .url => |url| store.findNamed(url, pictures.turn()) orelse {
            // The scale of the window changed since its set was declared.
            if (named == .set) store.wants.is_rescaled = true;
            return .{ chosen.image, .missing };
        },
        .none => return .{ chosen.image, if (named == .set) .missing else .gradient },
        .composed => return .{ chosen.image, .missing },
        .linear, .radial, .conic, .set => return .{ chosen.image, if (chosen.resolution > 0) .gradient else .missing },
    } orelse return .{ chosen.image, .missing };
    const picture = store.at(index);
    if (picture.state != .ready or !(chosen.resolution > 0)) return .{ chosen.image, .missing };
    return .{ chosen.image, .{ .picture = .{
        .index = index,
        .width = @as(f32, @floatFromInt(picture.width)) / chosen.resolution,
        .height = @as(f32, @floatFromInt(picture.height)) / chosen.resolution,
    } } };
}

/// An image made ready to draw in tiles of one size: a picture uploaded at
/// the level that size samples, or a gradient with its stops expanded
/// where its color space or its hints need more, as `Expanded` says.
pub const Prepared = struct {
    image: style.paint.Image,
    level: Store.Level,
    expanded: Expanded,
    is_expanded: bool,
    is_nearest: bool,
    /// The size a gradient is drawn at before it is stretched to its tile.
    own: geometry.Size,
    /// The box that the tiles of a picture fill, where they do not fill the
    /// one that cuts them.
    filled: ?Rect,
    /// How many records the list may hold once every tile of a gradient is in
    /// it, each of those to come in one piece. The list has room for them.
    most: usize,

    /// Makes `image`, found as `found`, ready for `count` tiles `tile`
    /// large, with room in `records` for them. A gradient is drawn `own`
    /// large and stretched to the tile, as a border image stretches its
    /// slices (css-images-3 §sizing). False when the picture has no level
    /// that fits the atlas.
    pub fn init(prepared: *Prepared, gpa: Allocator, records: *std.ArrayList(Record), pictures: Pictures, image: style.paint.Image, found: Found, tile: geometry.Size, own: geometry.Size, count: usize) Allocator.Error!bool {
        prepared.image = image;
        prepared.is_expanded = false;
        prepared.own = own;
        switch (found) {
            .missing => return false,
            .picture => |picture| {
                prepared.filled = null;
                prepared.is_nearest = pictures.isNearest();
                const store = &pictures.target.images;
                const scale = pictures.target.scale;
                prepared.level = try (if (prepared.is_nearest) store.uploadNearest(gpa, pictures.atlas, picture.index, tile.w * scale, tile.h * scale, pictures.target, records) else store.uploadFor(gpa, pictures.atlas, picture.index, tile.w * scale, tile.h * scale, pictures.target, records)) orelse return false;
                const columns, const rows = prepared.level.tileCounts();
                try records.ensureTotalCapacity(gpa, records.items.len + count * columns * rows);
            },
            .gradient => {
                if (Expanded.isNeeded(image)) {
                    prepared.expanded.fill(image, .{ .x = 0, .y = 0, .w = own.w, .h = own.h });
                    prepared.is_expanded = true;
                }
                const stops = if (prepared.is_expanded) prepared.expanded.len else stopsOf(image).len;
                prepared.most = records.items.len + count * @max(stops, 2);
                try records.ensureTotalCapacity(gpa, prepared.most);
            },
        }
        return true;
    }

    /// Appends the records of one tile at `rect`, of the size it was made
    /// ready for, cut to `painted`, a box whose corners have `radii`, and
    /// returns what shows, or null when nothing does. The records list has
    /// room for it.
    pub fn appendTile(prepared: *Prepared, gpa: Allocator, records: *std.ArrayList(Record), rect: Rect, painted: Rect, radii: geometry.Corners) Allocator.Error!?Rect {
        const shown = intersect(rect, painted) orelse return null;
        switch (prepared.image) {
            .picture, .url => prepared.appendPictures(records, rect, shown, painted, radii),
            else => {
                var pieces: [4]Piece = undefined;
                try appendGradient(gpa, records, prepared.image, rect, prepared.own, piecesOf(shown, painted, radii, &pieces), if (prepared.is_expanded) &prepared.expanded else null, &prepared.most);
            },
        }
        return shown;
    }

    /// Appends the records of one tile of a picture, `shown` of the tile at
    /// `rect`. Out of line, so that a tile of a gradient saves no registers
    /// for it.
    noinline fn appendPictures(prepared: *const Prepared, records: *std.ArrayList(Record), rect: Rect, shown: Rect, painted: Rect, radii: geometry.Corners) void {
        const first = records.items.len;
        appendPicture(records, prepared.level, rect, shown, prepared.filled orelse painted, painted, radii);
        if (prepared.is_nearest) scene.sampleNearest(records.items[first..]);
    }
};

/// The size of a layer's tile, as css-backgrounds-3 §background-size
/// gives it. An image with no size of its own, a gradient, takes the
/// area's size where the layer does not give one. Null when it has no area.
pub fn tileSize(size: style.paint.LayerSize, intrinsic: ?geometry.Size, area: geometry.Size) ?geometry.Size {
    const own = intrinsic orelse return switch (size) {
        .contain, .cover => area,
        .size => |given| .{ .w = given.width.resolve(area.w) orelse area.w, .h = given.height.resolve(area.h) orelse area.h },
    };
    if (!(own.w > 0 and own.h > 0)) return null;
    switch (size) {
        .contain, .cover => {
            const across = area.w / own.w;
            const down = area.h / own.h;
            const factor = if (size == .contain) @min(across, down) else @max(across, down);
            return .{ .w = own.w * factor, .h = own.h * factor };
        },
        .size => |given| {
            const height = given.height.resolve(area.h);
            if (given.width.resolve(area.w)) |width| return .{ .w = width, .h = height orelse (width * own.h / own.w) };
            return if (height) |h| .{ .w = h * own.w / own.h, .h = h } else own;
        },
    }
}

/// The least whole multiple of `length` that is a device pixel or longer:
/// tiles smaller than a pixel show no more than their colors.
fn coarsened(length: f32, pixel: f32) f32 {
    return if (length < pixel) length * @ceil(pixel / length) else length;
}

/// The tile of `layer` with each side that `round` repeats scaled to fit
/// `area`. An `auto` side beside one keeps the tile's ratio
/// (css-backgrounds-3 §2.9).
fn roundedTile(layer: Background, tile: geometry.Size, area: geometry.Size) geometry.Size {
    var fitted = tile;
    if (layer.repeat_x == .round) fitted.w = rounded(area.w, tile.w);
    if (layer.repeat_y == .round) fitted.h = rounded(area.h, tile.h);
    if (layer.size != .size or !(tile.w > 0 and tile.h > 0)) return fitted;
    if (layer.repeat_y != .round and layer.size.size.height == .auto) fitted.h = tile.h * fitted.w / tile.w;
    if (layer.repeat_x != .round and layer.size.size.width == .auto) fitted.w = tile.w * fitted.h / tile.h;
    return fitted;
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
/// long, painted in a box from `paint_start` of `paint_length`. Inlined, as
/// each layer asks it twice.
pub inline fn tilesAlong(repeat: style.paint.Repeat, start: f32, length: f32, position: f32, tile: f32, paint_start: f32, paint_length: f32) Tiles {
    switch (repeat) {
        .no_repeat => return .{ .first = position, .step = tile, .count = 1 },
        .space => {
            const fits = @floor(length / tile);
            if (fits < 2) return .{ .first = position, .step = tile, .count = 1 };
            // The tiles go on at the same gaps to the ends of the box they
            // paint in.
            const step = tile + (length - fits * tile) / (fits - 1);
            const first = start - @ceil((start - paint_start) / step) * step;
            const count = @ceil((paint_start + paint_length - first) / step);
            return .{ .first = first, .step = step, .count = @trunc(std.math.clamp(count, 0, max_tiles)) };
        },
        .repeat, .round => {
            // One tile covers the box in most layers.
            if (position <= paint_start and position + tile >= paint_start + paint_length) return .{ .first = position, .step = tile, .count = 1 };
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

/// The pieces that draw `shown`, a tile cut to `painted`, a box with `radii`,
/// into `out`. A tile that reaches no curve, or only the curves of corners it
/// shares that a renderer would draw as large on it (`scene.isFitted`), is one
/// piece. Any other is cut between each two corners it reaches.
pub fn piecesOf(shown: Rect, painted: Rect, radii: geometry.Corners, out: *[4]Piece) []Piece {
    // A renderer scales the radii of the box's own quad where they overlap
    // along a side, and the layers follow the curves it draws.
    const r = scene.fitRadii(.{ radii.top_left, radii.top_right, radii.bottom_right, radii.bottom_left }, painted.w, painted.h);
    const reached = reachedCorners(shown, painted, r);
    const left = shown.x <= painted.x + 0.01;
    const top = shown.y <= painted.y + 0.01;
    const right = shown.x + shown.w >= painted.x + painted.w - 0.01;
    const bottom = shown.y + shown.h >= painted.y + painted.h - 0.01;
    const shares: [4]bool = .{ top and left, top and right, bottom and right, bottom and left };
    var is_whole = true;
    var own: [4]f32 = @splat(0);
    for (reached, shares, r, &own) |is_reached, is_shared, radius, *corner| {
        if (!is_reached) continue;
        if (!is_shared) is_whole = false;
        corner.* = radius;
    }
    // The tile's own quad holds the box's curves where a renderer draws
    // them as large on the tile as on the box.
    if (is_whole and !scene.isFitted(own, shown.w, shown.h)) is_whole = false;
    if (is_whole) {
        out[0] = .{ .rect = shown, .radii = .{ .top_left = own[0], .top_right = own[1], .bottom_right = own[2], .bottom_left = own[3] } };
        return out[0..1];
    }

    const split_x = (reached[0] or reached[3]) and (reached[1] or reached[2]);
    const split_y = (reached[0] or reached[1]) and (reached[2] or reached[3]);
    // The middle lies between the curves of every two corners, unless one
    // is rounder than half a side: then the cut moves to lie past it.
    const middle_x = between(painted.x + painted.w / 2, painted.x + @max(r[0], r[3]), painted.x + painted.w - @max(r[1], r[2]));
    const middle_y = between(painted.y + painted.h / 2, painted.y + @max(r[0], r[1]), painted.y + painted.h - @max(r[2], r[3]));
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

/// `middle` moved to lie from `low` to `high`, or left where those leave no
/// room.
fn between(middle: f32, low: f32, high: f32) f32 {
    if (low > high) return middle;
    return std.math.clamp(middle, low, high);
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

/// `image`, or the gradient whose lengths math functions give that it is.
fn gradientOf(image: style.paint.Image) style.paint.Image {
    return if (image == .composed and image.composed.* == .calculated) image.composed.calculated.image else image;
}

fn stopsOf(image: style.paint.Image) []const style.Stop {
    return switch (image) {
        .linear => |g| g.stops,
        .radial => |g| g.stops,
        .conic => |g| g.stops,
        .none, .picture, .url, .set, .composed => &.{},
    };
}

/// The opaque color whose luminance corrects the glyphs that cut `run`,
/// layers over `color`: the mean of the stops of the first gradient, or
/// `color` when no layer draws an image. Null where a picture shows, whose
/// colors the scene does not know.
pub fn tintOf(run: []const style.Background, color: geometry.Color) ?geometry.Color {
    for (run) |layer| {
        if (layer.image == .none) continue;
        var sum: [3]u32 = @splat(0);
        var count: u32 = 0;
        for (stopsOf(gradientOf(layer.image))) |stop| {
            if (stop.is_hint) continue;
            for (&sum, [_]u8{ stop.color.r, stop.color.g, stop.color.b }) |*channel, value| channel.* += value;
            count += 1;
        }
        if (count == 0) return null;
        return .{ .r = @intCast(sum[0] / count), .g = @intCast(sum[1] / count), .b = @intCast(sum[2] / count), .a = 255 };
    }
    return if (color.a == 0) null else .{ .r = color.r, .g = color.g, .b = color.b, .a = 255 };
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
        // A `calc()` may make a place infinite, which no mix could reach.
        at.* = if (stop.at) |d| std.math.clamp(d.px / @max(basis, 1e-6) + d.percent, -1e9, 1e9) else 0;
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

/// Appends the ramps of a gradient whose tile is `tile`, in `pieces`, between
/// the stops of `expansion` or its own. The gradient is drawn `own` large and
/// stretched to the tile: a linear one turns its direction with the stretch,
/// since css-images-3 draws the line's ends through any box's corners, a radial
/// one stretches its radii, and a conic one takes each angle in its own box.
fn appendGradient(gpa: Allocator, records: *std.ArrayList(Record), image: style.paint.Image, tile: Rect, own: geometry.Size, pieces: []const Piece, expansion: ?*const Expanded, most: *usize) Allocator.Error!void {
    const stops = stopsOf(image);
    if (stops.len == 0) return;
    const count = if (expansion) |found| found.len else stops.len;
    // `Prepared.init` made room for one piece of each tile, and the tiles
    // after this one count on theirs.
    if (pieces.len > 1) {
        most.* += (pieces.len - 1) * @max(count, 2);
        try records.ensureTotalCapacity(gpa, most.*);
    }
    var positions: [max_stops]f32 = undefined;
    var shape: Record.Ramp.Shape = undefined;
    var origin: geometry.Point = undefined;
    var size: [2]f32 = undefined;
    var angle: f32 = 0;
    var turn_stretch: f32 = 1;
    var repeating = false;
    const center: geometry.Point = .{ .x = tile.x + tile.w / 2, .y = tile.y + tile.h / 2 };
    const own_rect: Rect = .{ .x = 0, .y = 0, .w = own.w, .h = own.h };
    const is_stretched = own.w != tile.w or own.h != tile.h;
    const stretch: [2]f32 = .{ tile.w / own.w, tile.h / own.h };
    var placed: []f32 = undefined;
    switch (image) {
        .linear => |g| {
            shape = .linear;
            repeating = g.repeating;
            angle = g.angleIn(own.w, own.h);
            var radians = angle * (std.math.tau / 360.0);
            placed = place(stops, lineLength(.{ .x = @sin(radians), .y = -@cos(radians) }, own_rect), &positions);
            if (is_stretched) {
                radians = std.math.atan2(@sin(radians) / stretch[0], @cos(radians) / stretch[1]);
                angle = radians * (360.0 / std.math.tau);
            }
            const direction: geometry.Point = .{ .x = @sin(radians), .y = -@cos(radians) };
            const line = lineLength(direction, tile);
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
        },
        .radial => |g| {
            shape = .radial;
            repeating = g.repeating;
            const c = centerOf(g.center, own.w, own.h);
            const radii_xy = radiiOf(g, c, own_rect);
            placed = place(stops, radii_xy[0], &positions);
            const first, const period = periodOf(placed, repeating);
            origin = .{ .x = tile.x + c.x * stretch[0], .y = tile.y + c.y * stretch[1] };
            size = .{ radii_xy[0] * stretch[0] * period, radii_xy[1] * stretch[1] * period };
            // The far corner of a tile may lie further out than a record's
            // range reaches, in radii.
            if (!repeating and placed[placed.len - 1] > max_range) {
                const reach = std.math.hypot(@max(c.x, own.w - c.x) / radii_xy[0], @max(c.y, own.h - c.y) / radii_xy[1]);
                return appendFar(records, pieces, origin, size, @max(1, reach / max_range), placed, stops, expansion);
            }
            angle = if (repeating) first / period - @floor(first / period) else 0;
        },
        .conic => |g| {
            shape = .conic;
            repeating = g.repeating;
            const c = centerOf(g.center, own.w, own.h);
            origin = .{ .x = tile.x + c.x * stretch[0], .y = tile.y + c.y * stretch[1] };
            placed = place(stops, 360, &positions);
            const first, const period = periodOf(placed, repeating);
            size = .{ period, 0 };
            angle = g.from + first * 360;
            turn_stretch = stretch[1] / stretch[0];
        },
        .none, .picture, .url, .set, .composed => unreachable,
    }
    const first, const period = periodOf(placed, repeating);
    const ramp: RampOf = .{ .shape = shape, .repeating = repeating, .origin = origin, .size = size, .angle = angle, .first = first, .period = period };
    const start = records.items.len;
    if (repeating and !isLong(placed)) {
        // Stops at one place repeat as the last one's color
        // (css-images-4 §repeating-gradients).
        ramp.append(false, records, pieces, placed[placed.len - 1 ..], stops[placed.len - 1 ..][0..1]);
    } else if (expansion) |found| {
        ramp.append(false, records, pieces, found.at[0..found.len], found.colors[0..found.len]);
    } else {
        ramp.append(false, records, pieces, placed, stops);
    }
    if (turn_stretch != 1) for (records.items[start..]) |*record| {
        record.* = record.stretched(turn_stretch);
    };
}

/// Appends the ramps of a radial gradient that does not repeat and has stops
/// further out than a record's range reaches: each record is `unit` times as
/// large as the gradient, whose center is at `origin` and whose radii are
/// `size`. Out of line, as few gradients are.
noinline fn appendFar(records: *std.ArrayList(Record), pieces: []const Piece, origin: geometry.Point, size: [2]f32, unit: f32, placed: []const f32, stops: []const style.Stop, expansion: ?*const Expanded) void {
    const ramp: RampOf = .{ .shape = .radial, .repeating = false, .origin = origin, .size = .{ size[0] * unit, size[1] * unit }, .angle = 0, .first = 0, .period = unit };
    if (expansion) |found| {
        ramp.append(true, records, pieces, found.at[0..found.len], found.colors[0..found.len]);
    } else {
        ramp.append(true, records, pieces, placed, stops);
    }
}

/// The parts of every ramp of one tile of a gradient: its shape, where it
/// is, and its period when it repeats.
const RampOf = struct {
    shape: Record.Ramp.Shape,
    repeating: bool,
    /// As `Record.Ramp.origin` has it, from the segment's origin.
    origin: geometry.Point,
    size: [2]f32,
    angle: f32,
    first: f32,
    period: f32,

    /// Appends the ramps between each two of the stops at `placed`, whose
    /// colors are `colors`, a slice of `style.Stop` or of colors, to each
    /// of `pieces`. A repeating gradient's places are taken into its
    /// period, and so are those of one that `is_far`, as `appendFar` says.
    fn append(ramp: RampOf, comptime is_far: bool, records: *std.ArrayList(Record), pieces: []const Piece, placed: []const f32, colors: anytype) void {
        for (pieces) |piece| {
            const relative: geometry.Point = .{ .x = ramp.origin.x - piece.rect.x, .y = ramp.origin.y - piece.rect.y };
            if (placed.len == 1) {
                records.appendAssumeCapacity(.ramp(piece.rect, piece.radii, .{
                    .shape = ramp.shape,
                    .extends_before = true,
                    .extends_after = true,
                    .origin = relative,
                    .size = ramp.size,
                    .angle = ramp.angle,
                    .range = .{ ramp.at(is_far, placed[0]), ramp.at(is_far, placed[0]) },
                    .from = colorOf(colors[0]),
                    .to = colorOf(colors[0]),
                    .cut = piece.cut,
                }));
                continue;
            }
            const last = placed.len - 2;
            for (0..placed.len - 1) |i| {
                const extends_before = i == 0 and !ramp.repeating;
                const extends_after = i == last and !ramp.repeating;
                // A span between two stops at one place draws nothing.
                if (placed[i + 1] <= placed[i] and !extends_before and !extends_after) continue;
                const whole: Span = .{ .range = .{ ramp.at(is_far, placed[i]), ramp.at(is_far, placed[i + 1]) }, .from = colorOf(colors[i]), .to = colorOf(colors[i + 1]) };
                const span = if (whole.range[0] >= -max_range and whole.range[1] <= max_range) whole else whole.held();
                records.appendAssumeCapacity(.ramp(piece.rect, piece.radii, .{
                    .shape = ramp.shape,
                    .repeating = ramp.repeating,
                    .extends_before = extends_before,
                    .extends_after = extends_after,
                    .origin = relative,
                    .size = ramp.size,
                    .angle = ramp.angle,
                    .range = span.range,
                    .from = span.from,
                    .to = span.to,
                    .cut = piece.cut,
                }));
            }
        }
    }

    /// A stop's place in the ramp's period, for a gradient that has one.
    fn at(ramp: RampOf, comptime is_far: bool, placed: f32) f32 {
        return if (is_far or ramp.repeating) (placed - ramp.first) / ramp.period else placed;
    }

    /// What lies between two stops: its places, and the colors there.
    const Span = struct {
        range: [2]f32,
        from: geometry.Color,
        to: geometry.Color,

        /// The part of the span that a record's range holds. Out of line, as
        /// most stops lie near their gradient's line.
        noinline fn held(span: Span) Span {
            const range: [2]f32 = .{ clampRange(span.range[0]), clampRange(span.range[1]) };
            return .{
                .range = range,
                .from = if (range[0] == span.range[0]) span.from else span.colorAt(range[0]),
                .to = if (range[1] == span.range[1]) span.to else span.colorAt(range[1]),
            };
        }

        fn colorAt(span: Span, place_at: f32) geometry.Color {
            const share = (@as(f64, place_at) - span.range[0]) / (@as(f64, span.range[1]) - span.range[0]);
            const mix: Expanded.Mix = .{ .from = .fromColor(span.from), .to = .fromColor(span.to), .method = .{ .space = .srgb }, .hint = null };
            return mix.at(@floatCast(std.math.clamp(share, 0, 1)));
        }
    };

    fn colorOf(item: anytype) geometry.Color {
        return if (@TypeOf(item) == style.Stop) item.color else item;
    }
};

/// How long a linear gradient's line is across `tile` when it points along
/// `direction`, a unit vector: as long as the corners farthest along it
/// need, as css-images-3 §linear-gradient-syntax measures it.
pub fn lineLength(direction: geometry.Point, tile: Rect) f32 {
    return @max(@abs(tile.w * direction.x) + @abs(tile.h * direction.y), 1e-3);
}

/// `lineLength` of `linear` drawn `width` by `height` large.
pub fn lengthIn(linear: style.paint.Linear, width: f32, height: f32) f32 {
    const radians = linear.angleIn(width, height) * (std.math.tau / 360.0);
    return lineLength(.{ .x = @sin(radians), .y = -@cos(radians) }, .{ .x = 0, .y = 0, .w = width, .h = height });
}

/// The stops a gradient paints between when it mixes colors other than as a
/// ramp does, straight in premultiplied sRGB: in another color space
/// (css-color-4 §12) or past a hint (css-images-4 §color-transition-hint). It
/// puts as many stops between two as a straight line needs to follow the
/// curve within `tolerance`, where WebKit and Blink turn a hint into nine.
const Expanded = struct {
    colors: [max_expanded]geometry.Color,
    at: [max_expanded]f32,
    len: usize,

    /// The most stops one gradient expands to, which `fill` keeps to by
    /// halving each span fewer times when there are many.
    const max_expanded = 512;
    /// How many times a span is halved at most.
    const max_depth = 8;
    /// How far a ramp's straight line may stray from the curve, in steps of
    /// 255 in a channel.
    const tolerance = 0.5;

    /// Whether the gradient needs its stops expanded: it mixes in another
    /// space than sRGB, or it has a hint or a color eight bits do not hold.
    fn isNeeded(image: style.paint.Image) bool {
        const space = switch (image) {
            .linear => |g| g.interpolation.space,
            .radial => |g| g.interpolation.space,
            .conic => |g| g.interpolation.space,
            .none, .picture, .url, .set, .composed => return false,
        };
        if (space != .srgb) return true;
        for (stopsOf(image)) |stop| {
            if (stop.is_hint or stop.exact != null) return true;
        }
        return false;
    }

    /// Expands the stops of `image`, a gradient, over a tile the size of
    /// `tile`, whose size gives a place in pixels its share.
    fn fill(expanded: *Expanded, image: style.paint.Image, tile: Rect) void {
        const stops = stopsOf(image);
        const interpolation: style.paint.Interpolation, const basis: f32 = switch (image) {
            .linear => |g| linear: {
                const radians = g.angleIn(tile.w, tile.h) * (std.math.tau / 360.0);
                break :linear .{ g.interpolation, lineLength(.{ .x = @sin(radians), .y = -@cos(radians) }, tile) };
            },
            .radial => |g| .{ g.interpolation, radiiOf(g, centerOf(g.center, tile.w, tile.h), .{ .x = 0, .y = 0, .w = tile.w, .h = tile.h })[0] },
            .conic => |g| .{ g.interpolation, 360 },
            .none, .picture, .url, .set, .composed => unreachable,
        };
        var positions: [max_stops]f32 = undefined;
        const placed = place(stops, basis, &positions);
        const method: css_color.Method = .{ .space = spaceOf(interpolation.space), .hue = @fromBackingInt(@backingInt(interpolation.hue)) };
        // Each span may be halved as often as leaves room for every span.
        const spans = @max(placed.len, 2) - 1;
        const room = (max_expanded - placed.len) / spans;
        const depth: u32 = @min(max_depth, std.math.log2_int(usize, @max(room, 1)));
        expanded.len = 0;
        var previous: ?usize = null;
        var hint: ?f32 = null;
        for (stops[0..placed.len], placed, 0..) |stop, at, i| {
            if (stop.is_hint) {
                hint = at;
                continue;
            }
            if (previous) |p| if (at > placed[p]) {
                const mix: Mix = .{ .from = absoluteOf(stops[p]), .to = absoluteOf(stop), .method = method, .hint = if (hint) |h| (h - placed[p]) / (at - placed[p]) else null };
                // A missing component takes its neighbor's on each side, so
                // such a stop has a color of its own in each span.
                if (stops[p].exact != null) expanded.addTurn(mix.at(0), placed[p]);
                expanded.between(mix, placed[p], at, depth);
                expanded.add(if (stop.exact != null) mix.at(1) else stop.color, at);
                previous = i;
                hint = null;
                continue;
            };
            expanded.add(quantize(clipped(absoluteOf(stop))), at);
            previous = i;
            hint = null;
        }
    }

    /// Puts the stops between two color stops at `start` and `end`, as
    /// `mix` mixes their colors, past a stop at `start` already there,
    /// halving the span at most `depth` times.
    fn between(expanded: *Expanded, mix: Mix, start: f32, end: f32, depth: u32) void {
        if (mix.hint) |h| {
            // A hint at a stop changes color sharply there.
            if (h <= 0) {
                expanded.add(mix.at(1), start);
                return;
            }
            if (h >= 1) {
                expanded.add(mix.at(0), end);
                return;
            }
        }
        expanded.halve(mix, start, end, 0, mix.exact(0), 1, mix.exact(1), depth);
    }

    /// Puts the stops strictly between `low` and `high` of the span from
    /// `start` to `end`, whose exact colors there are `c0` and `c1`,
    /// halving the span where a straight line strays from the curve, at
    /// most `depth` times more.
    fn halve(expanded: *Expanded, mix: Mix, start: f32, end: f32, low: f32, c0: Premultiplied, high: f32, c1: Premultiplied, depth: u32) void {
        if (depth == 0) return;
        const q0 = premultiply(quantize(c0));
        const q1 = premultiply(quantize(c1));
        var is_close = true;
        for ([_]f32{ 0.25, 0.5, 0.75 }) |q| {
            const curve = mix.exact(low + (high - low) * q);
            const line = q0 + (q1 - q0) * @as(Premultiplied, @splat(q));
            if (@reduce(.Max, @abs(curve - line)) * 255 > tolerance) {
                is_close = false;
                break;
            }
        }
        if (is_close) return;
        const middle = (low + high) / 2;
        const color = mix.exact(middle);
        expanded.halve(mix, start, end, low, c0, middle, color, depth - 1);
        expanded.add(quantize(color), start + (end - start) * middle);
        expanded.halve(mix, start, end, middle, color, high, c1, depth - 1);
    }

    /// Puts a stop at the place of the last one, unless that has its color.
    fn addTurn(expanded: *Expanded, color: geometry.Color, at: f32) void {
        if (!std.meta.eql(expanded.colors[expanded.len - 1], color)) expanded.add(color, at);
    }

    fn add(expanded: *Expanded, color: geometry.Color, at: f32) void {
        if (expanded.len == max_expanded) return;
        expanded.colors[expanded.len] = color;
        expanded.at[expanded.len] = at;
        expanded.len += 1;
    }

    /// A color from 0 to 1 in each channel with its alpha multiplied in.
    const Premultiplied = @Vector(4, f32);

    fn premultiply(color: geometry.Color) Premultiplied {
        const alpha: f32 = @as(f32, @floatFromInt(color.a)) / 255;
        return .{ @as(f32, @floatFromInt(color.r)) / 255 * alpha, @as(f32, @floatFromInt(color.g)) / 255 * alpha, @as(f32, @floatFromInt(color.b)) / 255 * alpha, alpha };
    }

    /// `color` cut into sRGB's gamut a channel at a time, with its alpha
    /// multiplied in.
    fn clipped(color: css_color.Absolute) Premultiplied {
        const srgb = color.convert(.srgb);
        const alpha: f32 = @floatCast(std.math.clamp(color.alpha, 0, 1));
        const channel = struct {
            fn of(v: f64) f32 {
                return @floatCast(std.math.clamp(v, 0, 1));
            }
        }.of;
        const c = srgb.components;
        return .{ channel(c[0]) * alpha, channel(c[1]) * alpha, channel(c[2]) * alpha, alpha };
    }

    /// The nearest color of 8 bits a channel to `color`.
    fn quantize(color: Premultiplied) geometry.Color {
        const alpha = color[3];
        if (!(alpha > 0)) return .transparent;
        const byte = struct {
            fn of(v: f32) u8 {
                return @round(std.math.clamp(v, 0, 1) * 255);
            }
        }.of;
        return .{ .r = byte(color[0] / alpha), .g = byte(color[1] / alpha), .b = byte(color[2] / alpha), .a = byte(alpha) };
    }

    /// How two stops' colors mix along the span between them.
    const Mix = struct {
        from: css_color.Absolute,
        to: css_color.Absolute,
        method: css_color.Method,
        /// Where a hint stands, as a share of the span, or null.
        hint: ?f32,

        /// The color at `u` of the span, mixed in the method's space, as
        /// `clipped` has it.
        fn exact(mix: Mix, u: f32) Premultiplied {
            return clipped(css_color.interpolate(mix.from, mix.to, mix.method, mix.weight(u)));
        }

        fn at(mix: Mix, u: f32) geometry.Color {
            return quantize(mix.exact(u));
        }

        /// How much of the second color there is at `u`, as a hint bends
        /// the line: `u` raised to the power that takes the hint to one
        /// half (css-images-4 §coloring-gradient-line).
        fn weight(mix: Mix, u: f32) f64 {
            const h = mix.hint orelse return u;
            if (!(u > 0)) return 0;
            if (!(u < 1)) return 1;
            return std.math.pow(f64, u, @log(0.5) / @log(@as(f64, h)));
        }
    };
};

/// The color of `stop` as `css_color.interpolate` takes it.
fn absoluteOf(stop: style.Stop) css_color.Absolute {
    const exact = stop.exact orelse return .fromColor(stop.color);
    return .{
        .space = spaceOf(exact.space),
        .components = .{ exact.components[0], exact.components[1], exact.components[2] },
        .alpha = exact.alpha,
        .missing = exact.missing,
    };
}

/// The color space of css/color.zig that a gradient's space names.
fn spaceOf(space: style.paint.ColorSpace) css_color.Space {
    return switch (space) {
        inline else => |tag| @field(css_color.Space, @tagName(tag)),
    };
}

/// Where a repeating gradient's period starts and how long it is, or 0 and
/// 1 for one that does not repeat.
fn periodOf(placed: []const f32, repeating: bool) [2]f32 {
    if (!repeating or placed.len < 2) return .{ 0, 1 };
    if (!isLong(placed)) return .{ 0, 1 };
    return .{ placed[0], placed[placed.len - 1] - placed[0] };
}

/// Whether the stops of a repeating gradient are far enough apart to repeat.
fn isLong(placed: []const f32) bool {
    return placed[placed.len - 1] - placed[0] > 1e-4;
}

/// The farthest place a ramp record's range holds.
const max_range = 7.99;

/// A stop's place as a ramp record holds it.
fn clampRange(t: f32) f32 {
    return std.math.clamp(t, -max_range, max_range);
}

/// The center `center` of a gradient in a tile of `w` by `h`. One that
/// `calc()` puts at infinity stays near enough for `f32` to square its
/// distance.
pub fn centerOf(center: style.paint.Position, w: f32, h: f32) geometry.Point {
    const far = 1 << 40;
    const at: geometry.Point = .{ .x = center.x.resolve(w), .y = center.y.resolve(h) };
    // Compared first, as a clamp costs each gradient more.
    if (@abs(at.x) <= far and @abs(at.y) <= far) return at;
    return .{ .x = std.math.clamp(at.x, -far, far), .y = std.math.clamp(at.y, -far, far) };
}

/// The radii of a radial gradient's ending shape, across and down, as
/// css-images-3 §radial-size sizes it, centered at `c` in `tile`.
pub fn radiiOf(gradient: style.Radial, c: geometry.Point, tile: Rect) [2]f32 {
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
/// `shown`: one for each atlas tile of `level`, the level the tile's size
/// samples. Each is cut by `painted`, rounded by `radii` (css-backgrounds-3
/// §corner-clipping), so a corner rounder than the tile rounds the tiles it
/// reaches. The picture ends at the sides of `filled`, which the tiles fill.
fn appendPicture(records: *std.ArrayList(Record), level: Store.Level, rect: Rect, shown: Rect, filled: Rect, painted: Rect, radii: geometry.Corners) void {
    const is_round = radii.top_left > 0 or radii.top_right > 0 or radii.bottom_right > 0 or radii.bottom_left > 0;
    const columns, const rows = level.tileCounts();
    const is_pieces = columns * rows > 1 or !std.meta.eql(shown, filled);
    const scale_x = rect.w / @as(f32, @floatFromInt(level.width));
    const scale_y = rect.h / @as(f32, @floatFromInt(level.height));
    for (0..rows) |row| {
        const down = cut(rect.y, rect.h, scale_y, row, level.height, shown.y, shown.h) orelse continue;
        for (0..columns) |column| {
            const across = cut(rect.x, rect.w, scale_x, column, level.width, shown.x, shown.w) orelse continue;
            const cell = level.tiles[row * columns + column];
            const record = Record.image(
                .{ .x = across.start, .y = down.start, .w = across.length, .h = down.length },
                .{ .x = cell.rect.x + across.first, .y = cell.rect.y + down.first, .w = across.texels, .h = down.texels },
                cell.page,
                .rgb(0xffffff),
            ).withSerial(cell.serial);
            records.appendAssumeCapacity(if (is_pieces)
                (if (is_round) record.pieceOf(painted, radii) else record.pieceOf(filled, .{}))
            else if (is_round) record.cutBy(painted, radii) else record);
        }
    }
}

/// What tile `index` of a picture covers along one axis.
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

/// What both hold, or null when they share nothing.
pub fn intersect(a: Rect, b: Rect) ?Rect {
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

test "a layer tiles its whole box however small its tiles are" {
    const gpa = testing.allocator;
    var target: scene.Scene = .{};
    var records: std.ArrayList(Record) = .empty;
    defer records.deinit(gpa);
    const stops = [_]style.Stop{ .{ .color = .rgb(0x008000) }, .{ .color = .rgb(0x008000) } };
    const image: style.paint.Image = .{ .linear = .{ .angle = 45, .stops = &stops } };
    const boxes: Boxes = .of(.{ .x = 0, .y = 0, .w = 400, .h = 300 }, .{}, .{}, .{});
    const pictures: Pictures = .{ .target = &target, .atlas = undefined };
    // Tiles of 4 by 4, more than 64 across and down, and tiles of a fifth
    // of a pixel, each drawn as one of a whole pixel.
    for ([_]f32{ 4, 0.2 }, [_]usize{ 100 * 75, 400 * 300 / 4 }) |length, count| {
        records.clearRetainingCapacity();
        const layer: Background = .{ .image = image, .size = .{ .size = .{ .width = .{ .length = .pixels(length) }, .height = .{ .length = .pixels(length) } } } };
        const drawn = (try appendLayer(gpa, &records, pictures, boxes, layer)).?;
        try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 400, .h = 300 }, drawn);
        try testing.expectEqual(count, records.items.len);
    }
}

test "a gradient straight down or across draws one tile where its tiles repeat the same" {
    const gpa = testing.allocator;
    var target: scene.Scene = .{};
    var records: std.ArrayList(Record) = .empty;
    defer records.deinit(gpa);
    const stops = [_]style.Stop{ .{ .color = .rgb(0x008000) }, .{ .color = .rgb(0x000080) } };
    // The layer is sized to the padding box and repeats into the border.
    const border: geometry.Edges = .all(1);
    const boxes: Boxes = .of(.{ .x = 0, .y = 0, .w = 60, .h = 40 }, .{}, border, border);
    const pictures: Pictures = .{ .target = &target, .atlas = undefined };
    for ([_]f32{ 180, 0, 90, -90, 45 }, [_]usize{ 3, 3, 3, 3, 9 }) |angle, count| {
        records.clearRetainingCapacity();
        const drawn = (try appendLayer(gpa, &records, pictures, boxes, .{ .image = .{ .linear = .{ .angle = angle, .stops = &stops } } })).?;
        try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 60, .h = 40 }, drawn);
        try testing.expectEqual(count, records.items.len);
    }
    // One that does not repeat stays in its box.
    records.clearRetainingCapacity();
    const drawn = (try appendLayer(gpa, &records, pictures, boxes, .{ .image = .{ .linear = .{ .stops = &stops } }, .repeat_x = .no_repeat })).?;
    try testing.expectEqual(Rect{ .x = 1, .y = 0, .w = 58, .h = 40 }, drawn);
}

test "a layer that rounds its tiles draws a whole number of them (css-backgrounds-3 2.9)" {
    const gpa = testing.allocator;
    var target: scene.Scene = .{};
    var records: std.ArrayList(Record) = .empty;
    defer records.deinit(gpa);
    const stops = [_]style.Stop{ .{ .color = .rgb(0x008000) }, .{ .color = .rgb(0x008000) } };
    const boxes: Boxes = .of(.{ .x = 10, .y = 20, .w = 100, .h = 100 }, .{}, .{}, .{});
    const size: style.paint.LayerSize = .{ .size = .{ .width = .{ .length = .pixels(24) }, .height = .{ .length = .pixels(60) } } };
    const layer: Background = .{ .image = .{ .linear = .{ .stops = &stops } }, .size = size, .repeat_x = .round, .repeat_y = .round };
    const drawn = try appendLayer(gpa, &records, .{ .target = &target, .atlas = undefined }, boxes, layer);
    try testing.expectEqual(Rect{ .x = 10, .y = 20, .w = 100, .h = 100 }, drawn);
    try testing.expectEqual(8, records.items.len);
    for (records.items, 0..) |record, i| {
        const column: f32 = @floatFromInt(i % 4);
        const row: f32 = @floatFromInt(i / 4);
        try testing.expectEqual(Rect{ .x = 10 + 25 * column, .y = 20 + 50 * row, .w = 25, .h = 50 }, record.rect);
    }
}

test "a tile that round corners cut into pieces leaves the tiles after it their room" {
    const gpa = testing.allocator;
    var target: scene.Scene = .{};
    const violet: geometry.Color = .rgb(0x7c3aed);
    const stops = [_]style.Stop{ .{ .color = .transparent }, .{ .color = violet }, .{ .color = .transparent }, .{ .color = violet } };
    // The gradient fills the padding box and repeats into the border, as nine
    // tiles, of which the middle one reaches into every corner.
    const boxes: Boxes = .of(.{ .x = 0, .y = 0, .w = 16, .h = 16 }, .all(8), .all(1), .all(1));
    // From each room the list grows at another tile.
    for (0..64) |room| {
        var records: std.ArrayList(Record) = try .initCapacity(gpa, room);
        defer records.deinit(gpa);
        _ = try appendLayer(gpa, &records, .{ .target = &target, .atlas = undefined }, boxes, .{ .image = .{ .linear = .{ .angle = 45, .stops = &stops } } });
        try testing.expectEqual((stops.len - 1) * 16, records.items.len);
    }
}

test tilesAlong {
    // A layer that repeats starts a whole number of tiles before its
    // position, at or before the box it paints in.
    try testing.expectEqual(Tiles{ .first = -5, .step = 20, .count = 6 }, tilesAlong(.repeat, 0, 100, 15, 20, 0, 100));
    // One tile as large as the box or larger covers it, and one that starts
    // inside it does not.
    try testing.expectEqual(Tiles{ .first = 0, .step = 100, .count = 1 }, tilesAlong(.repeat, 0, 100, 0, 100, 0, 100));
    try testing.expectEqual(Tiles{ .first = -30, .step = 150, .count = 1 }, tilesAlong(.repeat, 0, 100, -30, 150, 0, 100));
    try testing.expectEqual(Tiles{ .first = -110, .step = 120, .count = 2 }, tilesAlong(.repeat, 0, 100, 10, 120, 0, 100));
    try testing.expectEqual(Tiles{ .first = -10, .step = 100, .count = 2 }, tilesAlong(.repeat, 0, 100, -10, 100, 0, 100));
    // `space` puts whole tiles at both ends with the space between them.
    try testing.expectEqual(Tiles{ .first = 0, .step = 35, .count = 3 }, tilesAlong(.space, 0, 100, 0, 30, 0, 100));
    try testing.expectEqual(Tiles{ .first = 30, .step = 20, .count = 1 }, tilesAlong(.no_repeat, 0, 100, 30, 20, 0, 100));
    // Tiles that spread out go on under a border at the same gaps.
    const under = tilesAlong(.space, 35, 65, 35, 30, 0, 135);
    try std.testing.expectEqual(Tiles{ .first = 0, .step = 35, .count = 4 }, under);
    // They stand there and not at the position, though one there covers the box.
    try testing.expectEqual(Tiles{ .first = 35, .step = 35, .count = 1 }, tilesAlong(.space, 0, 100, 30, 30, 40, 10));
}

/// The color the ramps of `records`, a gradient drawn across one tile from
/// left to right, give at `t` along it, mixed as a renderer mixes a ramp's
/// two colors, straight in sRGB with alpha multiplied in.
fn rampColorAt(records: []const Record, t: f32) [4]f32 {
    for (records) |record| {
        const ramp = record.rampOf();
        if (t < ramp.range[0] or t > ramp.range[1]) continue;
        const share = if (ramp.range[1] > ramp.range[0]) (t - ramp.range[0]) / (ramp.range[1] - ramp.range[0]) else 0;
        const from = Expanded.premultiply(ramp.from);
        const to = Expanded.premultiply(ramp.to);
        const mixed = from + (to - from) * @as(Expanded.Premultiplied, @splat(share));
        return .{ mixed[0] * 255, mixed[1] * 255, mixed[2] * 255, mixed[3] * 255 };
    }
    return @splat(-1);
}

/// The records of one layer of `image` over a box of 100 by 10.
fn gradientRecords(records: *std.ArrayList(Record), image: style.paint.Image) !void {
    var target: scene.Scene = .{};
    const box: Rect = .{ .x = 0, .y = 0, .w = 100, .h = 10 };
    _ = try appendLayer(testing.allocator, records, .{ .target = &target, .atlas = undefined }, .of(box, .{}, .{}, .{}), .{ .image = image });
}

test "a tile smaller than the curve over it is cut by the box's curve, not rounded as one quad" {
    // A tile 12 square in the corner of a box 80 square whose radius is 30
    // shares the corner, but a renderer would scale a radius of 30 on a
    // quad 12 square down to 12, as css-backgrounds-3 §corner-overlap
    // says, and draw a curve the box has not.
    const box: Rect = .{ .x = 0, .y = 0, .w = 80, .h = 80 };
    var out: [4]Piece = undefined;
    const pieces = piecesOf(.{ .x = 0, .y = 0, .w = 12, .h = 12 }, box, .all(30), &out);
    try testing.expectEqual(1, pieces.len);
    const by = pieces[0].cut orelse return error.TestExpectedCut;
    try testing.expectEqual(.top_left, by.corner);
    try testing.expectEqual(30, by.radius);

    // One 40 square in the same corner holds the curve and reaches no
    // other, so it is one quad rounded by the box's corner.
    const whole = piecesOf(.{ .x = 0, .y = 0, .w = 40, .h = 40 }, box, .all(30), &out);
    try testing.expectEqual(1, whole.len);
    try testing.expectEqual(null, whole[0].cut);
    try testing.expectEqual(30, whole[0].radii.top_left);
}

test "past two stops at one place a gradient has the color of the second (css-images-3 §3.4.1)" {
    const red: geometry.Color = .rgb(0xff0000);
    const lime: geometry.Color = .rgb(0x00ff00);
    var records: std.ArrayList(Record) = .empty;
    defer records.deinit(testing.allocator);
    for ([_]f32{ -0.5, 0, 0.5, 1, 20 }) |at| {
        records.clearRetainingCapacity();
        const stops = [_]style.Stop{ .{ .color = red, .at = .share(at) }, .{ .color = lime, .at = .share(at) } };
        try gradientRecords(&records, .{ .linear = .{ .angle = 90, .stops = &stops } });
        const ramp = records.items[records.items.len - 1].rampOf();
        try testing.expect(ramp.extends_before and ramp.extends_after);
        // The record's range ends before a place 20 lines out, where the
        // whole box still has the first color.
        try testing.expectEqual(red, ramp.from);
        try testing.expectEqual(if (at < 8) lime else red, ramp.to);
    }
}

test "a gradient in oklch mixes its colors in Oklch, round the hue the shorter way, and one in sRGB straight" {
    const stops = [_]style.Stop{ .{ .color = .rgb(0xff0000) }, .{ .color = .rgb(0x0000ff) } };
    var in_oklch: std.ArrayList(Record) = .empty;
    defer in_oklch.deinit(testing.allocator);
    try gradientRecords(&in_oklch, .{ .linear = .{ .angle = 90, .stops = &stops, .interpolation = .{ .space = .oklch } } });
    var in_srgb: std.ArrayList(Record) = .empty;
    defer in_srgb.deinit(testing.allocator);
    try gradientRecords(&in_srgb, .{ .linear = .{ .angle = 90, .stops = &stops } });
    try testing.expectEqual(1, in_srgb.items.len);

    // css-color-4 §12 gives each color as Oklch's mix of the two, its hue
    // the shorter way round, from 29 degrees down through 326, cut into
    // sRGB's gamut a channel at a time.
    for ([_]f32{ 0.5, 0.25, 0.8 }) |t| {
        const want = css_color.interpolate(.fromColor(.rgb(0xff0000)), .fromColor(.rgb(0x0000ff)), .{ .space = .oklch }, t).convert(.srgb);
        const got = rampColorAt(in_oklch.items, t);
        for (0..3) |i| try testing.expectApproxEqAbs(@as(f32, @floatCast(std.math.clamp(want.components[i], 0, 1) * 255)), got[i], 1.5);
    }
    // The middle is a magenta far from sRGB's purple, half of each.
    const middle = rampColorAt(in_oklch.items, 0.5);
    try testing.expectApproxEqAbs(186, middle[0], 1);
    try testing.expectApproxEqAbs(0, middle[1], 1);
    try testing.expectApproxEqAbs(194, middle[2], 1);
    try testing.expectApproxEqAbs(127.5, rampColorAt(in_srgb.items, 0.5)[0], 0.01);

    // The longer way round goes through green.
    var longer: std.ArrayList(Record) = .empty;
    defer longer.deinit(testing.allocator);
    try gradientRecords(&longer, .{ .linear = .{ .angle = 90, .stops = &stops, .interpolation = .{ .space = .oklch, .hue = .longer } } });
    const green = rampColorAt(longer.items, 0.5);
    try testing.expect(green[1] > green[0] and green[1] > green[2]);
}

test "a transition hint bends the mix so that the two colors are half and half at the hint" {
    const stops = [_]style.Stop{ .{ .color = .rgb(0x000000) }, .hint(.share(0.2)), .{ .color = .rgb(0xffffff) } };
    var records: std.ArrayList(Record) = .empty;
    defer records.deinit(testing.allocator);
    try gradientRecords(&records, .{ .linear = .{ .angle = 90, .stops = &stops } });
    try testing.expect(records.items.len > 2);
    // At the hint, half of each; past it, the curve css-images-4
    // §coloring-gradient-line gives, t raised to log(0.5) over log(0.2).
    try testing.expectApproxEqAbs(127.5, rampColorAt(records.items, 0.2)[0], 1.5);
    const exponent = @log(0.5) / @log(0.2);
    for ([_]f32{ 0.05, 0.5, 0.9 }) |t| {
        try testing.expectApproxEqAbs(std.math.pow(f32, t, exponent) * 255, rampColorAt(records.items, t)[0], 1.5);
    }
}

test tileSize {
    const area: geometry.Size = .{ .w = 200, .h = 100 };
    try testing.expectEqual(area, tileSize(.auto, null, area).?);
    try testing.expectEqual(geometry.Size{ .w = 100, .h = 100 }, tileSize(.contain, .{ .w = 50, .h = 50 }, area).?);
    try testing.expectEqual(geometry.Size{ .w = 200, .h = 200 }, tileSize(.cover, .{ .w = 50, .h = 50 }, area).?);
    try testing.expectEqual(geometry.Size{ .w = 40, .h = 20 }, tileSize(.{ .size = .{ .width = .{ .length = .pixels(40) } } }, .{ .w = 80, .h = 40 }, area).?);
    try testing.expectEqual(geometry.Size{ .w = 100, .h = 50 }, tileSize(.{ .size = .{ .height = .{ .length = .share(0.5) } } }, .{ .w = 80, .h = 40 }, area).?);
    try testing.expectEqual(geometry.Size{ .w = 40, .h = 100 }, tileSize(.{ .size = .{ .width = .{ .length = .pixels(40) } } }, null, area).?);
}

/// A window's wake queue whose loop is an event that a test waits on.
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

test roundedTile {
    const area: geometry.Size = .{ .w = 100, .h = 100 };
    const tile: geometry.Size = .{ .w = 24, .h = 60 };
    try testing.expectEqual(geometry.Size{ .w = 25, .h = 62.5 }, roundedTile(.{ .image = .none, .repeat_x = .round }, tile, area));
    try testing.expectEqual(geometry.Size{ .w = 20, .h = 50 }, roundedTile(.{ .image = .none, .repeat_y = .round }, tile, area));
    try testing.expectEqual(geometry.Size{ .w = 25, .h = 50 }, roundedTile(.{ .image = .none, .repeat_x = .round, .repeat_y = .round }, tile, area));
    // A side with a length keeps it.
    const given: style.paint.LayerSize = .{ .size = .{ .height = .{ .length = .pixels(60) } } };
    try testing.expectEqual(geometry.Size{ .w = 25, .h = 60 }, roundedTile(.{ .image = .none, .repeat_x = .round, .size = given }, tile, area));
}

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
