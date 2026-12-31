//! Images made of other images: `filter()` (filter-effects-1
//! §FilterCSSImageValue), and `cross-fade()` and an `image()` with a color to
//! fall back to (css-images-4). `layers.zig` places the image of a layer whose
//! place a math function gives.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const filter_reach = @import("filter_reach.zig");
const layers = @import("layers.zig");
const CalculatedGradient = style.paint.CalculatedGradient;
const ComposedImage = style.paint.ComposedImage;
const Image = style.paint.Image;
const Pictures = layers.Pictures;
const Rect = geometry.Rect;
const Record = scene.Record;

/// The most tiles of an image that are filtered apart from each other. The
/// tiles of an image with more are filtered as one picture.
const max_filtered = 256;

/// Where the tiles of an image are, and what cuts them.
pub const Placement = struct {
    /// Where the first tile draws the whole image.
    first: Rect,
    /// From one tile to the next, across and down.
    step: geometry.Size = .{},
    columns: u32 = 1,
    rows: u32 = 1,
    /// The size that a gradient is drawn at before it is stretched to a tile.
    own: geometry.Size,
    /// The box that cuts every tile, whose corners have `radii`.
    painted: Rect,
    radii: geometry.Corners = .{},
    /// The part of the first tile that shows, where that is not all of it.
    slice: ?Rect = null,
    /// The box that the image fills with other placements beside this one,
    /// where it does not end with the tiles of this one.
    filled: ?Rect = null,

    /// Appends the records of `image`, found as `found`, to `records`, and
    /// returns a rectangle that holds what they draw, or null when they draw
    /// nothing. The records are those of a segment of the target, where the
    /// image is made of others.
    pub fn append(placement: *const Placement, gpa: Allocator, records: *std.ArrayList(Record), pictures: Pictures, image: Image, found: Found) Allocator.Error!?Rect {
        if (found == .composed) return placement.appendComposed(gpa, records, pictures, image.composed);
        var stops: [layers.max_stops]style.Stop = undefined;
        const alone = if (image == .composed) resolved(&image.composed.calculated, placement.own, &stops) else image;
        var prepared: layers.Prepared = undefined;
        const tile: geometry.Size = .{ .w = placement.first.w, .h = placement.first.h };
        if (!try prepared.init(gpa, records, pictures, alone, found.alone, tile, placement.own, @as(usize, placement.columns) * placement.rows)) return null;
        var drawn: ?Rect = null;
        for (0..placement.rows) |row| {
            for (0..placement.columns) |column| {
                const cut = placement.cutAt(column, row) orelse continue;
                if (found.alone == .picture) prepared.filled = placement.filledAt(column, row);
                if (try prepared.appendTile(gpa, records, placement.moved(placement.first, column, row), cut, placement.radii)) |shown| drawn = joined(drawn, shown);
            }
        }
        return drawn;
    }

    fn appendComposed(placement: *const Placement, gpa: Allocator, records: *std.ArrayList(Record), pictures: Pictures, composed: *const ComposedImage) Allocator.Error!?Rect {
        switch (composed.*) {
            .filter => |filtered| {
                const inner, const found = find(pictures, filtered.image) orelse return null;
                const elements = pictures.target.filters;
                if (!style.Filter.resolves(filtered.filter, elements)) return placement.append(gpa, records, pictures, inner, found);
                const reach = style.Filter.reachOf(filtered.filter, elements);
                if (reach > 0 and @as(u64, placement.columns) * placement.rows <= max_filtered) return placement.appendSpread(gpa, records, pictures, inner, found, filtered.filter, reach);
                const group: Group = try .open(gpa, records, pictures, .{ .box = placement.painted, .radii = .{}, .filter = filtered.filter });
                const drawn = try placement.append(gpa, records, pictures, inner, found);
                try group.close(gpa, records, drawn);
                return drawn;
            },
            .cross_fade => |images| {
                const all: Group = try .open(gpa, records, pictures, .{ .box = placement.painted, .radii = .{} });
                var drawn: ?Rect = null;
                for (images) |*faded| {
                    if (!(faded.share() > 0)) continue;
                    const inner, const found = find(pictures, faded.image) orelse continue;
                    const one: Group = try .open(gpa, records, pictures, .{ .box = placement.painted, .radii = .{}, .filter = if (faded.share() < 1) &faded.fade else &.{}, .blend = .plus_lighter });
                    const shown = try placement.append(gpa, records, pictures, inner, found);
                    try one.close(gpa, records, shown);
                    if (shown) |rect| drawn = joined(drawn, rect);
                }
                try all.close(gpa, records, drawn);
                return drawn;
            },
            .fallback, .placed, .calculated => unreachable,
        }
    }

    /// Appends each tile in a group of its own, filtered whole and then cut
    /// to what shows of it, since a filter that reaches past what it reads
    /// draws nothing past the image it is part of.
    fn appendSpread(placement: *const Placement, gpa: Allocator, records: *std.ArrayList(Record), pictures: Pictures, image: Image, found: Found, filter: []const style.Filter, reach: f32) Allocator.Error!?Rect {
        const index = indexOf(pictures.target, records);
        const segment = &pictures.target.segments.items[index];
        // A tape whose image has a filter that reaches is one that
        // `Tape.markStepped` marked, whose paint may open runs.
        const takes_runs = !isSpatial(pictures.target, index);
        var drawn: ?Rect = null;
        for (0..placement.rows) |row| {
            for (0..placement.columns) |column| {
                const rect = placement.moved(placement.first, column, row);
                const cut = placement.cutAt(column, row) orelse continue;
                const shown = layers.intersect(rect, cut) orelse continue;
                const group: Group = try .open(gpa, records, pictures, .{ .box = shown, .radii = .{}, .filter = filter, .has_mask = true, .reach = reach, .source = filter_reach.grown(rect, style.Filter.innerReachOf(filter, pictures.target.filters)) });
                const run: ?u32 = if (takes_runs) try filter_reach.open(pictures.target, gpa, segment, rect, reach) else null;
                const whole: Placement = .{ .first = rect, .own = placement.own, .painted = rect };
                _ = try whole.append(gpa, records, pictures, image, found);
                if (run) |opened| filter_reach.close(segment, opened);
                // The group draws nothing outside `shown`, so where the box has
                // round corners the mask is the box.
                const is_round = !std.meta.eql(placement.radii, .{});
                try records.append(gpa, .maskLayer(group.index, shown, .{}));
                try records.append(gpa, .quad(.{ .rect = if (is_round) cut else shown, .background = .rgb(0), .corner_radii = placement.radii }));
                try group.close(gpa, records, shown);
                drawn = joined(drawn, shown);
            }
        }
        return drawn;
    }

    fn moved(placement: *const Placement, rect: Rect, column: usize, row: usize) Rect {
        return .{
            .x = rect.x + @as(f32, @floatFromInt(column)) * placement.step.w,
            .y = rect.y + @as(f32, @floatFromInt(row)) * placement.step.h,
            .w = rect.w,
            .h = rect.h,
        };
    }

    /// The box that one tile fills with the tiles that touch it, inside
    /// `painted` or, with other placements, inside `filled`.
    fn filledAt(placement: *const Placement, column: usize, row: usize) Rect {
        const first = placement.slice orelse placement.first;
        const tile = placement.moved(first, column, row);
        const last = placement.moved(first, placement.columns - 1, placement.rows - 1);
        const all: Rect = placement.filled orelse .{ .x = first.x, .y = first.y, .w = last.x + last.w - first.x, .h = last.y + last.h - first.y };
        // Tiles with a space between them end one by one.
        const is_alone_across = if (placement.columns == 1) placement.filled == null else placement.step.w > tile.w * (1 + 1e-4);
        const is_alone_down = if (placement.rows == 1) placement.filled == null else placement.step.h > tile.h * (1 + 1e-4);
        const box: Rect = .{
            .x = if (is_alone_across) tile.x else all.x,
            .y = if (is_alone_down) tile.y else all.y,
            .w = if (is_alone_across) tile.w else all.w,
            .h = if (is_alone_down) tile.h else all.h,
        };
        return if (placement.filled == null) layers.intersect(box, placement.painted) orelse box else box;
    }

    /// The box that cuts one tile, or null when none of the tile shows.
    fn cutAt(placement: *const Placement, column: usize, row: usize) ?Rect {
        const slice = placement.slice orelse return placement.painted;
        return layers.intersect(placement.moved(slice, column, row), placement.painted);
    }
};

/// What an image is found to be.
pub const Found = union(enum) {
    /// A picture or a gradient, never `missing`.
    alone: layers.Found,
    /// An image made of others, and its own size, if it has one.
    composed: ?geometry.Size,

    /// The image's own size, or null for one that has none, as a gradient.
    pub fn size(found: Found) ?geometry.Size {
        return switch (found) {
            .alone => |alone| alone.size(),
            .composed => |own| own,
        };
    }

    /// What it draws from, where an image made of others has no texels and
    /// counts as a gradient.
    pub fn plain(found: Found) layers.Found {
        return switch (found) {
            .alone => |alone| alone,
            .composed => .gradient,
        };
    }

    /// `found` in an image with `resolution` pixels to a logical one.
    fn scaled(found: Found, resolution: f32) Found {
        var smaller = found;
        switch (smaller) {
            .alone => |*alone| if (alone.* == .picture) {
                alone.picture.width /= resolution;
                alone.picture.height /= resolution;
            },
            .composed => |*own| if (own.*) |*length| {
                length.* = .{ .w = length.w / resolution, .h = length.h / resolution };
            },
        }
        return smaller;
    }
};

/// `layers.find` for an image that may be made of others, or null when it
/// is missing.
pub fn find(pictures: Pictures, named: Image) ?struct { Image, Found } {
    const image, const alone = layers.find(pictures, named);
    if (alone != .missing) return .{ image, .{ .alone = alone } };
    if (image != .composed) return null;
    const resolution = named.resolved(pictures.target.scale).resolution;
    if (!(resolution > 0)) return null;
    const inner, const found = findComposed(pictures, image.composed) orelse return null;
    return .{ inner, found.scaled(resolution) };
}

/// `find` for an image made of others. Of a `cross-fade()`, the size is the
/// mean of those its images have, each weighted by its share (css-images-4
/// §cross-fade-function).
fn findComposed(pictures: Pictures, composed: *const ComposedImage) ?struct { Image, Found } {
    const image: Image = .{ .composed = composed };
    switch (composed.*) {
        .filter => |filtered| {
            _, const found = find(pictures, filtered.image) orelse return null;
            return .{ image, .{ .composed = found.size() } };
        },
        .cross_fade => |images| {
            var size: geometry.Size = .{};
            var total: f32 = 0;
            var has_any = false;
            for (images) |*faded| {
                _, const found = find(pictures, faded.image) orelse continue;
                has_any = true;
                const own = found.size() orelse continue;
                size.w += own.w * faded.share();
                size.h += own.h * faded.share();
                total += faded.share();
            }
            if (!has_any) return null;
            return .{ image, .{ .composed = if (total > 0) .{ .w = size.w / total, .h = size.h / total } else null } };
        },
        .fallback => |*backed| return find(pictures, backed.image) orelse
            .{ .{ .linear = .{ .stops = &backed.color } }, .{ .alone = .gradient } },
        .placed => |*placed| return find(pictures, placed.image),
        .calculated => return .{ image, .{ .alone = .gradient } },
    }
}

/// The gradient that `calculated` is in a box of `size`, its stops in `buffer`
/// where a function places one.
pub fn resolved(calculated: *const CalculatedGradient, size: geometry.Size, buffer: *[layers.max_stops]style.Stop) Image {
    var image = calculated.image;
    const basis = switch (image) {
        .linear => |linear| layers.lengthIn(linear, size.w, size.h),
        .radial => |*radial| radial: {
            placeAt(&radial.center, calculated.center, size);
            if (radial.extent == .radii) placeAt(&radial.extent.radii, calculated.radii, size);
            const center = layers.centerOf(radial.center, size.w, size.h);
            break :radial layers.radiiOf(radial.*, center, .{ .x = 0, .y = 0, .w = size.w, .h = size.h })[0];
        },
        .conic => |*conic| conic: {
            placeAt(&conic.center, calculated.center, size);
            break :conic 360;
        },
        .none, .picture, .url, .set, .composed => unreachable,
    };
    if (calculated.stops.len == 0) return image;
    switch (image) {
        inline .linear, .radial, .conic => |*gradient| {
            const placed = buffer[0..gradient.stops.len];
            for (placed, gradient.stops, calculated.stops) |*to, stop, calculation| {
                to.* = stop;
                if (calculation) |found| to.at = .pixels(found.resolve(basis, 0));
            }
            gradient.stops = placed;
        },
        else => unreachable,
    }
    return image;
}

/// Sets each side of `pair`, a `Distance` across and one down, that has one of
/// `calculations` to what it comes to in a box of `size`.
fn placeAt(pair: anytype, calculations: [2]?*const style.Calculation, size: geometry.Size) void {
    if (calculations[0]) |across| pair.x = .pixels(across.resolve(size.w, 0));
    if (calculations[1]) |down| pair.y = .pixels(down.resolve(size.h, 0));
}

/// The index of the segment of `target` that holds `records`.
fn indexOf(target: *const scene.Scene, records: *const std.ArrayList(Record)) u32 {
    for (target.segments.items, 0..) |*segment, index| {
        if (&segment.records == records) return @intCast(index);
    }
    unreachable;
}

/// Whether segment `index` holds a view's planes, which take no run.
fn isSpatial(target: *const scene.Scene, index: u32) bool {
    for (target.spatial.items) |spatial| {
        if (spatial.segment == index) return true;
    }
    return false;
}

/// An effect group open among the records of a segment.
const Group = struct {
    index: u32,
    record: usize,

    fn open(gpa: Allocator, records: *std.ArrayList(Record), pictures: Pictures, group: scene.Group) Allocator.Error!Group {
        const target = pictures.target;
        const segment = indexOf(target, records);
        if (target.effects.items.len <= segment) try scene.growEffects(target, gpa, segment);
        const groups = &target.effects.items[segment].groups;
        try groups.append(gpa, group);
        const index: u32 = @intCast(groups.items.len - 1);
        try records.append(gpa, .group(index, group.box, .open));
        return .{ .index = index, .record = records.items.len - 1 };
    }

    /// Ends the group, whose records draw inside `drawn`.
    fn close(group: Group, gpa: Allocator, records: *std.ArrayList(Record), drawn: ?Rect) Allocator.Error!void {
        const opened = &records.items[group.record];
        if (drawn) |rect| opened.rect = rect;
        try records.append(gpa, .group(group.index, opened.rect, .close));
    }
};

fn joined(drawn: ?Rect, shown: Rect) Rect {
    return if (drawn) |inside| scene.hull(inside, shown) else shown;
}
