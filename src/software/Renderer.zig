//! A renderer that draws a scene on the CPU into its own image, so a test or an
//! agent can look at a frame with no GPU and no window. It is the reference for
//! what a record looks like, keeps the last frame, and redraws only the scene's
//! damage. The rules:
//!
//! - A record lands at its rectangle plus its placement's offset, times the
//!   scene's scale. A pixel is drawn from its center.
//! - A placement's clip cuts hard, its edges moved to the nearest pixel
//!   boundary, as a GPU's scissor rectangle does.
//! - A quad covers a pixel by the signed distance from its center to the edge,
//!   over a band one device pixel wide centered on the edge.
//! - A gradient mixes its two colors premultiplied at each pixel's center, and
//!   its border is drawn over that.
//! - A blurred shadow covers a pixel by Raph Levien's closed-form blur of a
//!   rounded rectangle, as gpui's shader does.
//! - A glyph or an image mixes the four texels nearest each pixel's center, as
//!   a linear GPU sampler does.
//! - Colors blend premultiplied, source over destination, on sRGB bytes, kept
//!   at 8 bits a channel between records, as a GPU target does.
//! - A record of a 3D context maps each pixel's center back into its plane and
//!   smooths its edge over one device pixel by the map's Jacobian.
//! - A rounded clip cuts by the curve of its element's padding edge, over the
//!   same band as a quad's edge. Nested rounded clips multiply.

const Renderer = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const backend = @import("../backend.zig");
const trace = @import("../trace.zig");
const video = @import("video.zig");
const contour = @import("../scene/contour.zig");
const Outline = @import("../scene/Outline.zig");
const geometry = @import("../geometry.zig");
const Color = geometry.Color;
const Point = geometry.Point;
const Rect = geometry.Rect;
const AtlasFormat = @import("../scene.zig").AtlasFormat;
const Damage = @import("../scene.zig").Damage;
const PixelRect = @import("../scene.zig").PixelRect;
const Picture = @import("../scene.zig").Picture;
const Placement = @import("../scene.zig").Placement;
const Curve = @import("../scene.zig").Curve;
const PlaneItem = @import("../scene.zig").PlaneItem;
const Record = @import("../scene.zig").Record;
const Scene = @import("../scene.zig").Scene;
const Group = @import("../scene.zig").Group;
const Stops = @import("../scene/Stops.zig");
const context_stamp = @import("../scene/context_stamp.zig");
const group_stamp = @import("../scene/group_stamp.zig");
const drawnRect = @import("../scene.zig").drawnRect;
const grownRadius = @import("../scene.zig").grownRadius;
const filter_reach = @import("../scene/filter_reach.zig");
const fitCorners = @import("../scene.zig").fitCorners;
const fitRadii = @import("../scene.zig").fitRadii;
const emitContext = @import("../scene.zig").emitContext;
const space = @import("../space.zig");
const atlas_max_pages = @import("../scene.zig").atlas_max_pages;
const atlas_page_size = @import("../scene.zig").atlas_page_size;
const intersect = @import("../scene.zig").intersect;
const style = @import("../style.zig");
const Player = @import("../video/Player.zig");
const effects = @import("effects.zig");
const ClipCoverage = @import("ClipCoverage.zig");

gpa: Allocator,
/// The width and the height of the image, in device pixels.
size: [2]u32,
/// The image, row by row, four bytes a pixel. `pixels` gives it out.
image: []u8,
/// The texels of each atlas, a page at a time. A page holds room for the
/// whole page from its first upload on, and its items are its rows from the
/// top down to the lowest that an upload reached, which alone are written.
/// A row past those reads as zero, as a texel that no upload reached does.
pages: std.EnumArray(AtlasFormat, [atlas_max_pages]std.ArrayList(u8)),
/// Whether the image holds the last frame, so that a draw needs to draw
/// only the damage.
is_kept: bool = false,
/// The device pixels the last draw drew.
pixels_drawn: u64 = 0,
/// How many of them an opaque record hid all before it from.
pixels_covered: u64 = 0,
/// Whether a draw leaves out nothing that an opaque record hides, for a test
/// that compares the two.
is_exhaustive: bool = false,
/// The rectangles the last draw drew: the scene's damage, and around it what
/// the filters of the effect groups spread it to.
areas_drawn: Damage = .{},
/// The half-planes of the pieces of a 3D context while it draws, kept for
/// their capacity.
half_planes: std.ArrayList(space.HalfPlane) = .empty,
/// The effect groups open while a draw walks the items, innermost last.
/// What a record draws goes to the innermost one's texture.
open_groups: std.ArrayList(OpenGroup) = .empty,
/// The texture of each effect group the last draw drew, which a group whose
/// records did not change composites again with no drawing.
kept: std.ArrayList(Kept) = .empty,
/// The segment and the open record of each group with a backdrop filter that
/// the draw under way reaches, in the order they draw.
backdrops: std.ArrayList([2]u32) = .empty,
/// The curves of the rounded clips that cut what draws now, innermost
/// first, in device pixels, kept for their capacity. Empty where no rounded
/// clip cuts.
cuts: std.ArrayList(ClipCurve) = .empty,
/// The rows of the outlines among `cuts`, kept for their capacity. The first
/// `cut_rows_len` are of the curves that cut now.
cut_rows: std.ArrayList(Outline.Rows) = .empty,
cut_rows_len: u32 = 0,
/// The curve of `Scene.curves` whose chain `cuts` holds, or `Curve.none`.
cut_curve: u32 = Curve.none,
/// The curve at which that chain stopped: the one that cuts the innermost
/// open group's texture as it closes, or `Curve.none`.
cut_stop: u32 = Curve.none,
/// Room for the filters and for a backdrop's rows, kept for its capacity.
scratch: std.ArrayList(effects.Color) = .empty,
kernel: std.ArrayList(f32) = .empty,
/// The clip path of the group that draws, and the path its backdrop is cut
/// by.
clip_cut: ClipCoverage = .{},
backdrop_cut: ClipCoverage = .{},
/// How many groups the last draw drew into their textures, and how many it
/// took from what it kept.
groups_drawn: u32 = 0,
groups_kept: u32 = 0,
/// The picture of a video that the draw under way asked last whether it is
/// opaque, and the answer.
asked_picture: ?*const Player.Picture = null,
is_asked_opaque: bool = false,

/// The renderer draws only the scene's damage, so the core works it out.
pub const draws_damage = true;

comptime {
    backend.checkRenderer(Renderer);
}

pub const InitError = Allocator.Error || error{
    /// The software renderer draws only into its own image.
    UnsupportedSurface,
};

/// `surface` must be `.headless`. `size` is in device pixels. The image is
/// transparent until the first `draw`.
pub fn init(gpa: Allocator, io: std.Io, surface: backend.Surface, size: [2]u32) InitError!Renderer {
    _ = io;
    switch (surface) {
        .headless => {},
        .wayland => return error.UnsupportedSurface,
    }
    const image = try gpa.alloc(u8, imageLength(size));
    @memset(image, 0);
    return .{
        .gpa = gpa,
        .size = size,
        .image = image,
        .pages = .initFill(@splat(.empty)),
    };
}

pub fn deinit(renderer: *Renderer) void {
    for (&renderer.pages.values) |*format_pages| {
        for (format_pages) |*page| page.deinit(renderer.gpa);
    }
    renderer.half_planes.deinit(renderer.gpa);
    for (renderer.kept.items) |*kept| kept.deinit(renderer.gpa);
    renderer.kept.deinit(renderer.gpa);
    renderer.backdrops.deinit(renderer.gpa);
    renderer.open_groups.deinit(renderer.gpa);
    renderer.cuts.deinit(renderer.gpa);
    for (renderer.cut_rows.items) |*rows| rows.deinit(renderer.gpa);
    renderer.cut_rows.deinit(renderer.gpa);
    renderer.scratch.deinit(renderer.gpa);
    renderer.kernel.deinit(renderer.gpa);
    renderer.clip_cut.deinit(renderer.gpa);
    renderer.backdrop_cut.deinit(renderer.gpa);
    renderer.gpa.free(renderer.image);
    renderer.* = undefined;
}

/// Gives the image a new size in device pixels. The image is transparent
/// until the next `draw`.
pub fn resize(renderer: *Renderer, size: [2]u32) Allocator.Error!void {
    renderer.image = try renderer.gpa.realloc(renderer.image, imageLength(size));
    renderer.size = size;
    @memset(renderer.image, 0);
    renderer.is_kept = false;
}

/// Copies the scene's atlas uploads, then clears each rectangle of the scene's
/// damage to the background and draws the items inside it, but for those under
/// an opaque record or behind a backdrop filter with nothing new behind it. An
/// image with nothing kept is drawn whole, as the draw after an error is.
/// Asserts that every upload lies inside an atlas page, and that every glyph
/// and image names a page an atlas can hold.
pub fn draw(renderer: *Renderer, scene: *const Scene) Allocator.Error!void {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "software draw" });
    defer zone.end();
    try renderer.copyUploads(scene);

    const whole: PixelRect = .{ .w = renderer.size[0], .h = renderer.size[1] };
    var areas: Damage = .{};
    errdefer renderer.is_kept = false;
    renderer.open_groups.clearRetainingCapacity();
    if (renderer.is_kept) {
        for (scene.damage.rects()) |rect| areas.add(rect.intersect(whole));
    } else {
        areas.add(whole);
    }
    try renderer.prepareGroups(scene, &areas);
    renderer.areas_drawn = areas;
    renderer.pixels_drawn = 0;
    renderer.pixels_covered = 0;
    renderer.groups_drawn = 0;
    renderer.groups_kept = 0;
    // The scene's curves are new each frame.
    renderer.cuts.clearRetainingCapacity();
    renderer.cut_rows_len = 0;
    renderer.cut_curve = Curve.none;
    renderer.cut_stop = Curve.none;
    renderer.asked_picture = null;
    for (areas.rects()) |area| {
        renderer.pixels_drawn += area.pixels();
        try renderer.drawArea(scene, area);
    }
    for (renderer.kept.items) |*kept| {
        defer kept.is_patched = false;
        if (kept.is_drawn) continue;
        var reached: u64 = 0;
        for (areas.rects()) |area| reached += area.intersect(kept.held.inWindow(renderer.size)).pixels();
        if (kept.patched == reached) {
            if (kept.is_patched) kept.is_drawn = true;
        } else {
            kept.is_whole = false;
            kept.is_behind = true;
        }
    }
    renderer.is_kept = true;
}

/// Draws `area` of the image in parts, those that an opaque record covers and
/// what is left around them, so that a part starts at the record that covers it.
fn drawArea(renderer: *Renderer, scene: *const Scene, area: PixelRect) Allocator.Error!void {
    const background = toBytes(premultiply(scene.background));
    var parts: [16]PixelRect = undefined;
    parts[0] = area;
    var len: usize = 1;
    while (len != 0) {
        len -= 1;
        var part = parts[len];
        // What is left of a part is four more at most.
        if (len + 4 <= parts.len) if (renderer.coveredPart(scene, part)) |covered| {
            for (restOf(part, covered)) |rest| {
                if (rest.isEmpty()) continue;
                parts[len] = rest;
                len += 1;
            }
            part = covered;
            renderer.pixels_covered += part.pixels();
        };
        renderer.fill(part, background);
        // The part as a clip in logical pixels, whose edges land on the
        // part's pixel boundaries again.
        const cut: Rect = .{
            .x = @as(f32, @floatFromInt(part.x)) / scene.scale,
            .y = @as(f32, @floatFromInt(part.y)) / scene.scale,
            .w = @as(f32, @floatFromInt(part.w)) / scene.scale,
            .h = @as(f32, @floatFromInt(part.h)) / scene.scale,
        };
        try renderer.drawItems(scene, cut, renderer.findStarts(scene, part) orelse .{});
        // The records blended into premultiplied colors. The image leaves
        // here with straight alpha.
        renderer.unpremultiplyArea(part);
    }
}

/// What is left of `whole` above, below and beside `part`, which it holds.
fn restOf(whole: PixelRect, part: PixelRect) [4]PixelRect {
    const below = part.y + part.h;
    const past = part.x + part.w;
    return .{
        .{ .x = whole.x, .y = whole.y, .w = whole.w, .h = part.y - whole.y },
        .{ .x = whole.x, .y = below, .w = whole.w, .h = whole.y + whole.h - below },
        .{ .x = whole.x, .y = part.y, .w = part.x - whole.x, .h = part.h },
        .{ .x = past, .y = part.y, .w = whole.x + whole.w - past, .h = part.h },
    };
}

/// The fewest pixels that are worth a part of their own.
const least_part = 256;

/// The pixels of `part` that the last record covers which is opaque over half
/// of it or more, or null where none is or a backdrop filter reads across
/// their edge.
fn coveredPart(renderer: *Renderer, scene: *const Scene, part: PixelRect) ?PixelRect {
    if (part.pixels() < least_part or renderer.is_exhaustive) return null;
    var found: ?PixelRect = null;
    for (scene.items.items) |item| {
        const placement = scene.placements.items[item.placement];
        const curve = scene.curveOf(item.placement);
        for (scene.segments.items[item.segment].records.items[item.first..][0..item.len]) |*record| {
            const covered = renderer.opaquePart(scene, record, placement, curve, part, part.pixels() / 2) orelse continue;
            found = covered;
        }
    }
    const covered = found orelse return null;
    if (std.meta.eql(covered, part)) return covered;
    for (renderer.kept.items) |*kept| {
        const backdrop = &kept.backdrop;
        if (!backdrop.is_there or backdrop.isKept()) continue;
        for ([2]PixelRect{ backdrop.reads.inWindow(renderer.size), if (backdrop.is_held) kept.bounds else .{} }) |read| {
            const inside = read.intersect(part);
            if (!inside.isEmpty() and !covered.contains(inside)) return null;
        }
    }
    return covered;
}

/// The pixels of `part` that `record` covers whole with an opaque color, as
/// one rectangle, or null when they are fewer than `least` or none: a plain
/// quad, or a video. `curve` cuts it, an index into the scene's curves.
fn opaquePart(renderer: *Renderer, scene: *const Scene, record: *const Record, placement: Placement, curve: u32, part: PixelRect, least: u64) ?PixelRect {
    if (record.kind != .quad or placement.opacity != 1) return null;
    const scale = scene.scale;
    // With room for the rounding of a scale.
    if (record.rect.w * record.rect.h * scale * scale * 1.001 < @as(f32, @floatFromInt(least))) return null;
    const box: Box = .init(record.rect, placement.offset, scale);
    var shape = record.*;
    if (record.videoIndex()) |index| {
        if (!renderer.isOpaque(scene, record.*, index)) return null;
        shape.rect = record.videoCut().box;
        shape.b = @splat(0);
        shape.padding = 0;
    } else {
        if (record.color.a != 255 or record.page != 0) return null;
        if (record.groupOf() != null or record.contextIndex() != null) return null;
    }
    const quad: Quad = .init(shape, .init(shape.rect, placement.offset, scale), scale);
    // Inside the straight sides of every edge that cuts it. Between the
    // corners, either all of its rows or all of its columns.
    var min = @max(box.min, quad.inner.center - quad.inner.half_size);
    var max = @min(box.max, quad.inner.center + quad.inner.half_size);
    var corner = quad.inner_corners.longest;
    var at = curve;
    while (at != Curve.none) : (at = scene.curves.items[at].parent) {
        const edge: ClipCurve = .init(scene, scene.curves.items[at]);
        if (edge.traced != null) return null;
        min = @max(min, edge.inner.center - edge.inner.half_size);
        max = @min(max, edge.inner.center + edge.inner.half_size);
        corner = @max(corner, edge.corners[0], edge.corners[1], edge.corners[2], edge.corners[3]);
    }
    const clip: Box = .init(placement.clip, .{}, scale);
    const across: PixelRange = PixelRange.of(@intCast(part.x), part.w).intersect(.scissored(clip.min[0], clip.max[0], .of(@intCast(part.x), part.w)));
    const down: PixelRange = PixelRange.of(@intCast(part.y), part.h).intersect(.scissored(clip.min[1], clip.max[1], .of(@intCast(part.y), part.h)));
    var best: ?PixelRect = null;
    for ([2]Vec2{ .{ 0, corner[1] }, .{ corner[0], 0 } }) |inset| {
        const covered = wholeInside(scene, &quad, curve, min + inset, max - inset, across, down) orelse continue;
        if (covered.pixels() < @max(least, 1)) continue;
        if (best) |other| if (other.pixels() >= covered.pixels()) continue;
        best = covered;
    }
    return best;
}

/// The pixels of `across` and `down` between `min` and `max`, less the
/// outermost where `quad` or a curve covers only a share of a corner.
fn wholeInside(scene: *const Scene, quad: *const Quad, curve: u32, min: Vec2, max: Vec2, across: PixelRange, down: PixelRange) ?PixelRect {
    var columns: PixelRange = .between(@ceil(min[0]), @floor(max[0]), across);
    var rows: PixelRange = .between(@ceil(min[1]), @floor(max[1]), down);
    for (0..2) |_| {
        if (columns.start >= columns.end or rows.start >= rows.end) return null;
        const is_whole = for ([2]i32{ rows.start, rows.end - 1 }) |y| {
            const is_covered = for ([2]i32{ columns.start, columns.end - 1 }) |x| {
                const center: Vec2 = .{ @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5 };
                if (quad.coverageAt(center)[1] != 1) break false;
                var at = curve;
                while (at != Curve.none) : (at = scene.curves.items[at].parent) {
                    if (ClipCurve.init(scene, scene.curves.items[at]).coverage(center) != 1) break;
                }
                if (at != Curve.none) break false;
            } else true;
            if (!is_covered) break false;
        } else true;
        if (is_whole) return .{
            .x = @intCast(columns.start),
            .y = @intCast(rows.start),
            .w = @intCast(columns.end - columns.start),
            .h = @intCast(rows.end - rows.start),
        };
        columns = .{ .start = columns.start + 1, .end = columns.end - 1 };
        rows = .{ .start = rows.start + 1, .end = rows.end - 1 };
    }
    return null;
}

/// Whether every texel of the video that `record` draws, entry `index` of the
/// scene's videos, is opaque.
fn isOpaque(renderer: *Renderer, scene: *const Scene, record: Record, index: u32) bool {
    const sampler = video.Sampler.init(scene, record, index) orelse return false;
    if (sampler.alpha != 1) return false;
    if (renderer.asked_picture == sampler.picture) return renderer.is_asked_opaque;
    renderer.asked_picture = sampler.picture;
    renderer.is_asked_opaque = sampler.isOpaque();
    return renderer.is_asked_opaque;
}

/// Works out for each group where what it draws in `part` starts, and returns
/// where what lies in no group does, or null for the first record: at the last
/// opaque record that covers all of the part, or the last group that keeps all
/// of what is behind it. Nothing before it shows there.
fn findStarts(renderer: *Renderer, scene: *const Scene, part: PixelRect) ?Cursor {
    for (renderer.kept.items) |*kept| kept.start = null;
    if (renderer.is_exhaustive) return null;
    const Level = struct {
        /// The group, or null outside them all.
        kept: ?*Kept,
        /// What of the part it holds.
        part: PixelRect,
        start: ?Cursor = null,
    };
    var levels: [32]Level = undefined;
    levels[0] = .{ .kept = null, .part = part };
    var depth: usize = 0;
    for (scene.items.items, 0..) |item, item_index| {
        const placement = scene.placements.items[item.placement];
        const curve = scene.curveOf(item.placement);
        for (scene.segments.items[item.segment].records.items[item.first..][0..item.len], 0..) |*record, record_index| {
            const level = &levels[depth];
            const at: Cursor = .{ .item = item_index, .record = @intCast(record_index) };
            if (record.groupOf()) |mark| switch (mark.part) {
                .open => {
                    const found = Kept.find(renderer.kept.items, item.segment, item.first + at.record) orelse return null;
                    const kept = &renderer.kept.items[found];
                    if (kept.backdrop.isKept() and holdsAll(kept.backdrop.reads.inWindow(renderer.size), level.part)) level.start = at;
                    if (depth + 1 == levels.len) return null;
                    depth += 1;
                    levels[depth] = .{ .kept = kept, .part = level.part.intersect(kept.held.inWindow(renderer.size)) };
                },
                .mask => {},
                .close => {
                    if (depth == 0) continue;
                    depth -= 1;
                    level.kept.?.start = level.start;
                },
            } else if (!level.part.isEmpty()) {
                const covered = renderer.opaquePart(scene, record, placement, curve, level.part, level.part.pixels()) orelse continue;
                if (std.meta.eql(covered, level.part)) level.start = at;
            }
        }
    }
    return levels[0].start;
}

/// Whether `rect` holds every pixel of `part`, which has some.
fn holdsAll(rect: PixelRect, part: PixelRect) bool {
    return !part.isEmpty() and rect.contains(part);
}

/// Draws every item in order from `start`, cut to `cut`. An effect group's
/// records draw uncut into its texture, since a filter reads past what shows,
/// and the texture is composited, cut, at its close. A texture that holds what
/// they drew before takes them cut, and one whose records did not change is
/// composited as is.
fn drawItems(renderer: *Renderer, scene: *const Scene, cut: Rect, start: Cursor) Allocator.Error!void {
    const items = scene.items.items;
    const has_videos = scene.videos.entries.items.len != 0;
    var at = start;
    while (at.item < items.len) : (at.record +%= 1) {
        const item = items[at.item];
        if (at.record >= item.len) {
            at = .{ .item = at.item + 1, .record = std.math.maxInt(u32) };
            continue;
        }
        const record = scene.segments.items[item.segment].records.items[item.first + at.record];
        var placement = scene.placements.items[item.placement];
        if (renderer.isCut()) placement.clip = intersect(placement.clip, cut);
        try renderer.cutBy(scene, scene.curveOf(item.placement));
        if (record.groupOf()) |mark| {
            switch (mark.part) {
                .open => switch (try renderer.openGroup(scene, item, placement, cut, mark.index, at)) {
                    .next => |next| at = next,
                    .close => |close| {
                        at = close;
                        try renderer.closeGroup(scene);
                    },
                },
                .mask => try renderer.beginMaskLayer(mark.mask),
                .close => try renderer.closeGroup(scene),
            }
            continue;
        }
        if (record.contextIndex()) |context| {
            try renderer.setCutRows();
            try renderer.drawContext(scene, item.segment, context, placement);
            continue;
        }
        if (has_videos) if (record.videoIndex()) |index| {
            try renderer.setCutRows();
            renderer.drawVideo(scene, record, index, placement);
            continue;
        };
        if (renderer.cuts.items.len != 0) {
            try renderer.drawPieces(record, placement, scene.scale);
            continue;
        }
        renderer.drawRecord(record, placement, scene.scale);
    }
}

/// Draws the picture of the video that `record` stands for, entry `index`
/// of the scene's videos, over the record's rectangle, cut by the rounded
/// corners of its box, as `video.zig` reads it from the player. Out of line,
/// so that its loops keep their registers whatever is around them.
noinline fn drawVideo(renderer: *Renderer, scene: *const Scene, record: Record, index: u32, placement: Placement) void {
    const sampler = video.Sampler.init(scene, record, index) orelse return;
    const box: Box = .init(record.rect, placement.offset, scene.scale);
    const clip: Box = .init(placement.clip, .{}, scene.scale);
    const opacity = splat4(placement.opacity * sampler.alpha);
    const extent = box.max - box.min;
    var it = renderer.pixelsInside(box, clip);
    if (!std.mem.allEqual(u16, &record.a, 0)) {
        var shape = record;
        shape.rect = record.videoCut().box;
        shape.b = @splat(0);
        shape.padding = 0;
        const corners: Quad = .init(shape, .init(shape.rect, placement.offset, scene.scale), scene.scale);
        while (it.next()) |pixel| {
            const covered, _ = corners.coverageAt(pixel.center);
            const color = sampler.colorAt((pixel.center - box.min) / extent);
            renderer.blend(pixel, color * splat4(covered) * opacity);
        }
        return;
    }
    while (it.next()) |pixel| {
        renderer.blend(pixel, sampler.colorAt((pixel.center - box.min) / extent) * opacity);
    }
}

/// A place among the records the items name: item `item`, its record
/// `record`. The walk's step adds one to `record`, which wraps to 0 from
/// the largest value at the start of an item.
const Cursor = struct { item: usize = 0, record: u32 = 0 };

/// Where the record that closes the group opened at `open` is, past the
/// groups nested in it.
fn closeOf(scene: *const Scene, open: Cursor) Cursor {
    const items = scene.items.items;
    var depth: u32 = 0;
    var at = open;
    at.record += 1;
    while (at.item < items.len) : (at.record +%= 1) {
        const item = items[at.item];
        if (at.record >= item.len) {
            at = .{ .item = at.item + 1, .record = std.math.maxInt(u32) };
            continue;
        }
        const mark = scene.segments.items[item.segment].records.items[item.first + at.record].groupOf() orelse continue;
        switch (mark.part) {
            .open => depth += 1,
            .mask => {},
            .close => {
                if (depth == 0) return at;
                depth -= 1;
            },
        }
    }
    return at;
}

/// An effect group that a draw is drawing into its texture.
const OpenGroup = struct {
    /// The group's texture in `kept`, by its index.
    kept: u32,
    /// Whether its records draw its mask now, past its mask record.
    is_masking: bool = false,
    /// How the layer of the mask being drawn meets the layers before it.
    mask_look: Record.MaskLook = .{},
    /// Whether a layer of the mask folded into `Kept.total` yet.
    has_total: bool = false,
    /// What its texture is composited through: its open record's
    /// placement, cut to the draw's area as `isCut` says.
    placement: Placement,
    /// The curve of the rounded clip that cuts that placement, as an index
    /// into `Scene.curves`, or `Curve.none`.
    curve: u32,
    group: *const Group,
    /// Whether the texture was kept, so that nothing draws into it.
    was_kept: bool,
};

/// The texture of one effect group, which outlives a draw so that a group
/// whose records did not change is composited from it.
const Kept = struct {
    /// The group, by its segment and the index of its open record there.
    segment: u32,
    record: u32,
    /// A hash of everything that draws the group: its records where
    /// `is_exact`, and otherwise the version of each segment of its items, with
    /// their placements and the scale.
    stamp: u64,
    /// Whether the stamp says what its records are, and not only that some
    /// record of their segment changed: a change draws all of a group that
    /// does not `patches`, and of one inside such a group.
    is_exact: bool = false,
    /// `group_stamp.look` of the group. A paint may change it and no record,
    /// which the scene's damage does not hold then.
    look: u64 = 0,
    /// Whether `layer` holds what the records with `stamp` draw.
    is_drawn: bool = false,
    /// Whether it holds what they drew before, so that a draw has to draw
    /// only its areas of a group that `patches`.
    is_whole: bool = false,
    /// Whether the draw under way does, and how many pixels it drew so.
    is_patched: bool = false,
    patched: u64 = 0,
    /// Whether `layer` misses some of what they draw, since a draw found it
    /// under an opaque record, so that the next that reaches it draws it whole.
    is_behind: bool = false,
    /// Where what it draws in the part under way starts, or null for its open
    /// record.
    start: ?Cursor = null,
    /// Whether the draw under way reached it.
    is_seen: bool = false,
    /// Whether some of its records draw a mask, an element's or the one that
    /// clips a background to its text.
    is_masked: bool = false,
    /// Whether it shows a record elsewhere than where that draws, as a blur
    /// does.
    carries: bool = false,
    /// The item of its open record, and the segment and the open record of
    /// the group around it.
    item: u32 = 0,
    around: ?[2]u32 = null,
    /// What its backdrop filter drew.
    backdrop: Backdrop = .{},
    /// Where it shows in the window, in device pixels, and what its texture
    /// composites and holds.
    bounds: PixelRect,
    shown: filter_reach.Extent = .{},
    held: filter_reach.Extent = .{},
    layer: effects.Layer,
    mask: effects.Layer,
    pixels: std.ArrayList(effects.Color) = .empty,
    mask_pixels: std.ArrayList(effects.Color) = .empty,
    /// The mask value that the layers of a mask folded so far made, in
    /// each pixel's every channel, for a mask that folds its layers.
    total_pixels: std.ArrayList(f32) = .empty,

    fn deinit(kept: *Kept, gpa: Allocator) void {
        kept.pixels.deinit(gpa);
        kept.mask_pixels.deinit(gpa);
        kept.total_pixels.deinit(gpa);
        kept.backdrop.deinit(gpa);
        kept.* = undefined;
    }

    /// Whether what `group` draws in a pixel of its texture is up to its
    /// records there alone, so that its texture can be drawn in part.
    fn patches(kept: *const Kept, group: *const Group) bool {
        return !kept.is_masked and patchesUnmasked(group);
    }

    /// Whether its group opens before that of `other`.
    fn isBefore(kept: *const Kept, other: *const Kept) bool {
        return kept.item < other.item or (kept.item == other.item and kept.record < other.record);
    }

    fn find(list: []Kept, segment: u32, record: u32) ?u32 {
        for (list, 0..) |kept, i| {
            if (kept.segment == segment and kept.record == record) return @intCast(i);
        }
        return null;
    }
};

/// `Kept.patches` of a group that no mask of records cuts.
fn patchesUnmasked(group: *const Group) bool {
    return group.filter.len == 0 and group.clip_path == null and group.picture == null and !group.holdsBackdrop();
}

/// The backdrop filter of a group, and a copy of what it left inside the
/// group's border box: the pixels of the image, or of the texture of the group
/// around it, from before the group's own. While nothing behind the group
/// changes, a draw takes them from here and filters nothing.
const Backdrop = struct {
    /// Whether the group has a backdrop filter, and whether its picture goes
    /// into the group's own texture, which is drawn whole and keeps none.
    is_there: bool = false,
    is_held: bool = false,
    /// The pixels its filter reads and covers, and those of the window where
    /// it shows.
    reads: filter_reach.Extent = .{},
    shown: PixelRect = .{},
    /// What the copy was made of, or null for no copy.
    stamp: ?Stamp = null,
    /// The same of the draw under way, once something asked for it.
    now: ?Stamp = null,
    /// How far a pixel that the filter draws reads, in device pixels, or null
    /// for one that does not say.
    reach: ?u32 = null,
    /// The part of `reads` that the draw under way filters again where the copy
    /// has the rest.
    patch: ?PixelRect = null,
    /// The copy, in the one that `reads` is of: the image or a texture.
    bytes: std.ArrayList([4]u8) = .empty,
    colors: std.ArrayList(effects.Color) = .empty,

    /// A hash of what was behind the group, and one of how the filter drew it.
    const Stamp = struct { behind: u64, look: u64 };

    fn deinit(backdrop: *Backdrop, gpa: Allocator) void {
        backdrop.bytes.deinit(gpa);
        backdrop.colors.deinit(gpa);
        backdrop.* = undefined;
    }

    /// Whether the copy is what the draw under way would make again.
    fn isKept(backdrop: *const Backdrop) bool {
        const stamp = backdrop.stamp orelse return false;
        const now = backdrop.now orelse return false;
        return std.meta.eql(stamp, now);
    }

    /// The part of `reads`, in the window, that a change inside `changed`
    /// reaches, which is empty where none is in it, or null where the filter
    /// has to draw all of it.
    fn patchOf(backdrop: *const Backdrop, changed: *const Damage, reads: PixelRect) ?PixelRect {
        const reach = backdrop.reach orelse return null;
        if ((backdrop.stamp orelse return null).look != backdrop.now.?.look) return null;
        var reached: PixelRect = .{};
        for (changed.rects()) |rect| {
            const inside = rect.intersect(reads);
            if (inside.isEmpty()) continue;
            reached = if (reached.isEmpty()) inside else reached.join(inside);
        }
        return grownInside(reached, reach, reads);
    }

    /// What the filter reads to draw `patch`, a part of `reads`.
    fn readsFor(backdrop: *const Backdrop, patch: PixelRect, reads: PixelRect) PixelRect {
        return grownInside(patch, backdrop.reach.?, reads);
    }
};

/// `rect` grown by `reach` pixels on every side, inside `within`. Empty where
/// `rect` is.
fn grownInside(rect: PixelRect, reach: u32, within: PixelRect) PixelRect {
    if (rect.isEmpty()) return .{};
    const x = rect.x -| reach;
    const y = rect.y -| reach;
    return within.intersect(.{ .x = x, .y = y, .w = rect.x + rect.w + reach - x, .h = rect.y + rect.h + reach - y });
}

/// Works out the stamp of every effect group, keeps a texture for each, drops
/// those of groups that are gone, and adds to `areas` the whole of each group
/// whose records changed, unless a part of it is enough, and of each whose
/// backdrop filter reads something new, since a filter spreads a change past
/// the records that changed.
fn prepareGroups(renderer: *Renderer, scene: *const Scene, areas: *Damage) Allocator.Error!void {
    for (renderer.kept.items) |*kept| {
        kept.is_seen = false;
        kept.backdrop.now = null;
        kept.backdrop.patch = null;
        if (renderer.is_kept) continue;
        kept.is_whole = false;
        kept.backdrop.stamp = null;
    }
    renderer.backdrops.clearRetainingCapacity();
    const items = scene.items.items;
    // The groups open at each step of the walk, as indices into `kept`.
    var stack: [32]u32 = undefined;
    var hashers: [32]std.hash.Wyhash = undefined;
    // The first record of the item at hand that each draws.
    var starts: [32]u32 = undefined;
    var depth: usize = 0;
    const has_videos = scene.videos.entries.items.len != 0;
    for (items, 0..) |item, item_index| {
        const records = scene.segments.items[item.segment].records.items[item.first..][0..item.len];
        const version: [2]u32 = .{ scene.segments.items[item.segment].generation, scene.texelMovesOf(item.segment) };
        const placement = scene.placements.items[item.placement];
        for (stack[0..depth], hashers[0..depth], starts[0..depth]) |open, *hasher, *start| {
            hashItem(hasher, item, if (renderer.kept.items[open].is_exact) null else version, placement);
            start.* = item.first;
        }
        var stops: Stops = .init(scene, item, depth != 0);
        while (stops.next()) |index| {
            const record = records[index - item.first];
            if (record.contextIndex() != null) {
                if (depth == 0) continue;
                const stamp = try context_stamp.of(scene, renderer.gpa, &renderer.half_planes, item.segment, record);
                for (hashers[0..depth]) |*hasher| hasher.update(std.mem.asBytes(&stamp));
                continue;
            }
            if (has_videos and depth != 0) if (record.videoIndex()) |video_index| {
                for (hashers[0..depth]) |*hasher| group_stamp.hashVideo(hasher, scene, video_index);
                continue;
            };
            const mark = record.groupOf() orelse continue;
            switch (mark.part) {
                .open => {
                    if (depth == stack.len) continue;
                    const found = Kept.find(renderer.kept.items, item.segment, index) orelse found: {
                        try renderer.kept.append(renderer.gpa, .{
                            .segment = item.segment,
                            .record = index,
                            .stamp = 0,
                            .bounds = .{},
                            .layer = undefined,
                            .mask = undefined,
                        });
                        break :found @as(u32, @intCast(renderer.kept.items.len - 1));
                    };
                    const kept = &renderer.kept.items[found];
                    kept.is_seen = true;
                    kept.is_masked = false;
                    kept.patched = 0;
                    const group = &scene.effects.items[item.segment].groups.items[mark.index];
                    const outer: ?*const Kept = if (depth == 0) null else &renderer.kept.items[stack[depth - 1]];
                    const around: filter_reach.Extent = if (outer) |held| held.held else .ofWindow(renderer.size);
                    kept.item = @intCast(item_index);
                    kept.carries = group.filter.len != 0 or group.picture != null;
                    const outer_open: ?[2]u32 = if (outer) |held| .{ held.segment, held.record } else null;
                    if (!std.meta.eql(kept.around, outer_open)) kept.backdrop.stamp = null;
                    kept.around = outer_open;
                    const texture: filter_reach.Texture = .of(group, record.rect, placement, scene.scale, around);
                    const bounds = texture.shown.inWindow(renderer.size);
                    stack[depth] = found;
                    hashers[depth] = .init(0);
                    hashers[depth].update(std.mem.asBytes(&record.rect));
                    hashers[depth].update(std.mem.asBytes(&scene.scale));
                    kept.is_exact = group.has_mask or !patchesUnmasked(group) or (outer != null and outer.?.is_exact);
                    hashItem(&hashers[depth], item, if (kept.is_exact) null else version, placement);
                    if (kept.is_exact) hashers[depth].update(std.mem.asBytes(&group_stamp.lookOfTexture(group)));
                    starts[depth] = index + 1;
                    depth += 1;
                    kept.shown = texture.shown;
                    if (!std.meta.eql(kept.bounds, bounds) or !std.meta.eql(kept.held, texture.held)) {
                        if (renderer.is_kept) areas.add(kept.bounds);
                        kept.is_drawn = false;
                        kept.is_whole = false;
                        kept.bounds = bounds;
                        kept.held = texture.held;
                    }
                    const look = group_stamp.look(group);
                    if (kept.look != look and renderer.is_kept) areas.add(bounds);
                    kept.look = look;
                    const backdrop = &kept.backdrop;
                    backdrop.is_there = group.backdrop_filter.len != 0;
                    if (backdrop.is_there) {
                        try renderer.backdrops.append(renderer.gpa, .{ item.segment, index });
                        backdrop.reach = if (effects.RowFilter.of(group.backdrop_filter)) |blurring| @intCast(effects.reachOf(blurring.deviation * scene.scale)) else null;
                        const box: Rect = .{ .x = group.box.x + placement.offset.x, .y = group.box.y + placement.offset.y, .w = group.box.w, .h = group.box.h };
                        const reads = filter_reach.Extent.of(box, scene.scale).intersect(around);
                        if (!std.meta.eql(backdrop.reads, reads)) backdrop.stamp = null;
                        backdrop.reads = reads;
                        backdrop.shown = reads.inWindow(renderer.size);
                        if (group.clip_path != null) backdrop.shown = backdrop.shown.intersect(bounds);
                        backdrop.is_held = group.holdsBackdrop();
                    }
                    if (!backdrop.is_there or backdrop.is_held) {
                        backdrop.stamp = null;
                        backdrop.bytes.clearAndFree(renderer.gpa);
                        backdrop.colors.clearAndFree(renderer.gpa);
                    }
                    // A picture moves and a group fades with no record
                    // changed, so a group around either draws again.
                    for (hashers[0 .. depth - 1]) |*hasher| hasher.update(std.mem.asBytes(&group_stamp.lookOfTexture(group)));
                    if (group.picture) |shown| for (hashers[0 .. depth - 1]) |*hasher| group_stamp.hashPicture(hasher, shown);
                    if (group.alpha != 1) for (hashers[0 .. depth - 1]) |*hasher| hasher.update(std.mem.asBytes(&group.alpha));
                },
                .mask => if (depth != 0) {
                    renderer.kept.items[stack[depth - 1]].is_masked = true;
                },
                .close => {
                    if (depth == 0) continue;
                    depth -= 1;
                    const kept = &renderer.kept.items[stack[depth]];
                    if (kept.is_exact) group_stamp.hashRecords(&hashers[depth], scene, item.segment, starts[depth], index, item.placement);
                    const stamp = hashers[depth].final();
                    if (kept.stamp != stamp) {
                        kept.stamp = stamp;
                        kept.is_drawn = false;
                    }
                    const group = &scene.effects.items[item.segment].groups.items[mark.index];
                    if (!kept.is_drawn and renderer.is_kept and !((kept.is_whole or kept.is_behind) and kept.patches(group))) areas.add(kept.bounds);
                },
            }
        }
        for (stack[0..depth], hashers[0..depth], starts[0..depth]) |open, *hasher, start| {
            if (renderer.kept.items[open].is_exact) group_stamp.hashRecords(hasher, scene, item.segment, start, item.first + item.len, item.placement);
        }
    }
    var i: usize = 0;
    while (i < renderer.kept.items.len) {
        if (renderer.kept.items[i].is_seen) {
            i += 1;
            continue;
        }
        var gone = renderer.kept.swapRemove(i);
        gone.deinit(renderer.gpa);
    }
    if (renderer.is_kept) try renderer.widenToBackdrops(scene, areas);
}

/// Adds to `areas` what each backdrop filter reads again: all that it reads
/// where they reach it and something new is behind it, or enough to filter the
/// part that a change reaches where the copy has the rest. One of those may
/// reach another filter, so this goes on until none adds to them.
fn widenToBackdrops(renderer: *Renderer, scene: *const Scene, areas: *Damage) Allocator.Error!void {
    if (renderer.backdrops.items.len == 0) return;
    const first = areas.*;
    var is_widened = true;
    while (is_widened) {
        is_widened = false;
        // What looks otherwise than before, which is not all that draws again.
        var changed = first;
        for (renderer.backdrops.items) |opened| {
            const kept = &renderer.kept.items[Kept.find(renderer.kept.items, opened[0], opened[1]).?];
            const backdrop = &kept.backdrop;
            const reads = backdrop.reads.inWindow(renderer.size);
            // A texture that holds the picture is drawn whole.
            const bounds: PixelRect = if (backdrop.is_held) kept.bounds else .{};
            if (!touches(areas, reads) and !touches(areas, bounds)) continue;
            if (backdrop.stamp != null) {
                try renderer.stampBackdrop(scene, kept);
                if (backdrop.isKept()) continue;
                backdrop.patch = backdrop.patchOf(&changed, reads);
                if (backdrop.patch) |patch| if (patch.isEmpty()) {
                    // The stamp counts more than what it reads.
                    backdrop.patch = null;
                    backdrop.stamp = backdrop.now;
                    continue;
                };
            }
            changed.add((backdrop.patch orelse reads).intersect(backdrop.shown));
            changed.add(bounds);
            const again = [2]PixelRect{ if (backdrop.patch) |patch| backdrop.readsFor(patch, reads) else reads, bounds };
            if (areas.holds(again[0]) and areas.holds(again[1])) continue;
            for (again) |rect| areas.add(rect);
            is_widened = true;
        }
    }
    // Once a draw passes one over, its copy has no part that is right.
    for (renderer.kept.items) |*kept| {
        if (kept.backdrop.patch != null) kept.backdrop.stamp = null;
    }
}

/// Gives the backdrop of `kept` the hash of the draw under way: of what
/// `group_stamp.behind` finds, and of what an earlier group carries there from
/// farther away, which is what is behind each earlier backdrop filter and what
/// each earlier group draws that shows it elsewhere.
fn stampBackdrop(renderer: *Renderer, scene: *const Scene, kept: *Kept) Allocator.Error!void {
    if (kept.backdrop.now != null) return;
    const reads = kept.backdrop.reads.inWindow(renderer.size);
    var behind: std.hash.Wyhash = .init(try group_stamp.behind(scene, renderer.gpa, &renderer.half_planes, .{ .item = kept.item, .segment = kept.segment, .record = kept.record }, reads, renderer.size));
    for (renderer.kept.items) |*earlier| {
        if (!earlier.isBefore(kept) or !earlier.bounds.overlaps(reads) or renderer.isInside(kept, earlier)) continue;
        if (earlier.backdrop.is_there) {
            try renderer.stampBackdrop(scene, earlier);
            behind.update(std.mem.asBytes(&earlier.backdrop.now.?.behind));
        }
        if (earlier.carries) behind.update(std.mem.asBytes(&earlier.stamp));
    }
    const item = scene.items.items[kept.item];
    var look: std.hash.Wyhash = .init(kept.look);
    look.update(std.mem.asBytes(&scene.placements.items[item.placement]));
    look.update(std.mem.asBytes(&scene.scale));
    group_stamp.hashCurves(&look, scene, scene.curveOf(item.placement));
    kept.backdrop.now = .{ .behind = behind.final(), .look = look.final() };
}

/// Whether the group of `kept` is in that of `outer`.
fn isInside(renderer: *const Renderer, kept: *const Kept, outer: *const Kept) bool {
    var around = kept.around;
    while (around) |opened| {
        if (opened[0] == outer.segment and opened[1] == outer.record) return true;
        around = renderer.kept.items[Kept.find(renderer.kept.items, opened[0], opened[1]).?].around;
    }
    return false;
}

/// Adds to `hasher` where `item` draws in `placement`, and `version`, that of
/// its segment, or null for a stamp that hashes the records it takes.
fn hashItem(hasher: *std.hash.Wyhash, item: @import("../scene.zig").DrawItem, version: ?[2]u32, placement: Placement) void {
    hasher.update(std.mem.asBytes(&item.segment));
    if (version) |moves| {
        hasher.update(std.mem.asBytes(&moves));
        hasher.update(std.mem.asBytes(&item.first));
        hasher.update(std.mem.asBytes(&item.len));
    }
    hasher.update(std.mem.asBytes(&placement));
}

/// Whether any rectangle of `areas` overlaps `rect`.
fn touches(areas: *const Damage, rect: PixelRect) bool {
    for (areas.rects()) |area| {
        if (area.overlaps(rect)) return true;
    }
    return false;
}

/// Whether what draws now is cut to the area under way: outside every group,
/// and in a texture that is drawn in part.
fn isCut(renderer: *const Renderer) bool {
    const open = renderer.open_groups.getLastOrNull() orelse return true;
    return renderer.kept.items[open.kept].is_patched;
}

/// Where the walk goes on after a group's open record.
const Opened = union(enum) {
    /// After this place, with what the group draws.
    next: Cursor,
    /// At its close record, since its texture holds what it draws.
    close: Cursor,
};

/// Starts effect group `index` of the segment of `item` at its open record,
/// which is at `at` in the walk: draws its backdrop filter, or what it drew
/// before, and opens its texture, empty where the group draws into it.
fn openGroup(
    renderer: *Renderer,
    scene: *const Scene,
    item: @import("../scene.zig").DrawItem,
    placement: Placement,
    cut: Rect,
    index: u32,
    at: Cursor,
) Allocator.Error!Opened {
    const group = &scene.effects.items[item.segment].groups.items[index];
    const kept_index = Kept.find(renderer.kept.items, item.segment, item.first + at.record) orelse return .{ .next = closeOf(scene, at) };
    const kept = &renderer.kept.items[kept_index];
    const is_cut = renderer.isCut();
    const inside: filter_reach.Extent = if (is_cut) .scissored(cut, scene.scale) else renderer.canvasExtent();
    const holds_backdrop = group.holdsBackdrop();
    if (group.backdrop_filter.len != 0 and !holds_backdrop) try renderer.drawUnder(scene, kept, group, placement, inside);
    const was_kept = kept.is_drawn and !holds_backdrop;
    var next = at;
    if (!was_kept) {
        if (!kept.is_patched) renderer.groups_drawn += 1;
        if (is_cut and kept.is_whole and kept.patches(group)) {
            kept.is_patched = true;
            const area = inside.intersect(kept.held);
            for (0..area.h) |row| @memset(rowOf(&kept.layer, area, row), @splat(0));
            kept.patched += area.inWindow(renderer.size).pixels();
            if (kept.start) |start| {
                next = start;
                next.record -%= 1;
            }
        } else {
            const held = kept.held;
            try resizeExact(effects.Color, &kept.pixels, renderer.gpa, @as(usize, held.w) * held.h);
            @memset(kept.pixels.items, @splat(0));
            kept.layer = .{ .x = held.x, .y = held.y, .width = held.w, .height = held.h, .pixels = kept.pixels.items };
            if (holds_backdrop) try renderer.drawBackdrop(group, placement, scene.scale, scene.filters, &kept.layer, kept.backdrop.reads, kept.backdrop.reads);
        }
    }
    try renderer.open_groups.append(renderer.gpa, .{ .kept = kept_index, .placement = placement, .curve = scene.curveOf(item.placement), .group = group, .was_kept = was_kept });
    if (!was_kept) return .{ .next = next };
    renderer.groups_kept += 1;
    return .{ .close = closeOf(scene, at) };
}

/// Draws the backdrop filter of `group` over what is behind it `inside` a part
/// of what draws now, or puts the pixels there that it left before, or some of
/// both where the draw patches it.
fn drawUnder(renderer: *Renderer, scene: *const Scene, kept: *Kept, group: *const Group, placement: Placement, inside: filter_reach.Extent) Allocator.Error!void {
    const backdrop = &kept.backdrop;
    const reads = backdrop.reads;
    const area = reads.intersect(inside);
    if (area.isEmpty()) return;
    if (backdrop.isKept()) return renderer.copyUnder(backdrop, area, .back);
    if (backdrop.patch) |patch| {
        const inner = area.inWindow(renderer.size);
        const needed = backdrop.readsFor(patch, reads.inWindow(renderer.size));
        // Another part of the draw holds all that the patch reads.
        if (!inner.contains(needed)) return renderer.copyUnder(backdrop, area, .back);
        try renderer.drawBackdrop(group, placement, scene.scale, scene.filters, null, reads, .ofPixels(patch));
        for (restOf(inner, patch)) |rest| if (!rest.isEmpty()) renderer.copyUnder(backdrop, .ofPixels(rest), .back);
        renderer.copyUnder(backdrop, .ofPixels(patch), .out);
        backdrop.stamp = backdrop.now;
        backdrop.patch = null;
        return;
    }
    try renderer.drawBackdrop(group, placement, scene.scale, scene.filters, null, reads, reads);
    // Only a stamp of all it read says when to read it again, and only what
    // is in the window has one.
    if (!std.meta.eql(area, reads) or !std.meta.eql(reads, reads.intersect(.ofWindow(renderer.size)))) return;
    try renderer.stampBackdrop(scene, kept);
    const is_image = renderer.canvas() == null;
    const count = @as(usize, reads.w) * reads.h;
    backdrop.stamp = null;
    try resizeExact([4]u8, &backdrop.bytes, renderer.gpa, if (is_image) count else 0);
    try resizeExact(effects.Color, &backdrop.colors, renderer.gpa, if (is_image) 0 else count);
    renderer.copyUnder(backdrop, reads, .out);
    backdrop.stamp = backdrop.now;
}

/// Copies the pixels of `area`, a part of what `backdrop` reads, out of what
/// draws now into its copy, or back.
fn copyUnder(renderer: *Renderer, backdrop: *Backdrop, area: filter_reach.Extent, direction: enum { out, back }) void {
    const reads = backdrop.reads;
    const layer = renderer.canvas();
    for (0..area.h) |row| {
        const at = (@as(usize, @intCast(area.y - reads.y)) + row) * reads.w + @as(usize, @intCast(area.x - reads.x));
        if (layer) |texture| {
            const copy = backdrop.colors.items[at..][0..area.w];
            const drawn = rowOf(texture, area, row);
            if (direction == .out) @memcpy(copy, drawn) else @memcpy(drawn, copy);
        } else {
            const start = (@as(usize, @intCast(area.y)) + row) * renderer.size[0] + @as(usize, @intCast(area.x));
            const copy = std.mem.sliceAsBytes(backdrop.bytes.items[at..][0..area.w]);
            const drawn = renderer.image[start * 4 ..][0..copy.len];
            if (direction == .out) @memcpy(copy, drawn) else @memcpy(drawn, copy);
        }
    }
}

/// Row `row` of `area`, a part of `layer`.
fn rowOf(layer: *const effects.Layer, area: filter_reach.Extent, row: usize) []effects.Color {
    const start = (@as(usize, @intCast(area.y - layer.y)) + row) * layer.width + @as(usize, @intCast(area.x - layer.x));
    return layer.pixels[start..][0..area.w];
}

/// Ends the innermost open group: filters its texture, cuts it to its clip
/// path and multiplies it by its mask, unless the texture was kept, and
/// composites it with its blend mode over what is under it.
fn closeGroup(renderer: *Renderer, scene: *const Scene) Allocator.Error!void {
    var open = renderer.open_groups.pop() orelse return;
    const kept = &renderer.kept.items[open.kept];
    const group = open.group;
    if (!open.was_kept and !kept.is_patched) {
        try resizeExact(effects.Color, &renderer.scratch, renderer.gpa, effects.scratchLength(group.filter, scene.filters, scene.scale, kept.layer.width, kept.layer.height));
        try effects.filter(&kept.layer, group.filter, scene.filters, .transparent, scene.scale, renderer.scratch.items, &renderer.kernel, renderer.gpa);
        const has_mask = open.is_masking;
        if (has_mask and open.mask_look.is_folded) try renderer.foldMask(&open);
        if (group.clip_path != null or has_mask) {
            if (group.clip_path) |figure| try renderer.clip_cut.set(renderer.gpa, figure.placed(open.placement.offset, scene.scale), kept.layer.x, kept.layer.width);
            for (0..kept.layer.height) |row| {
                for (0..kept.layer.width) |column| {
                    const pixel = &kept.layer.pixels[row * kept.layer.width + column];
                    const center: Vec2 = .{ @as(f32, @floatFromInt(kept.layer.x + @as(i32, @intCast(column)))) + 0.5, @as(f32, @floatFromInt(kept.layer.y + @as(i32, @intCast(row)))) + 0.5 };
                    var factor: f32 = 1;
                    if (group.clip_path != null) factor *= renderer.clip_cut.coverage(center);
                    if (has_mask) factor *= if (open.has_total) kept.total_pixels.items[row * kept.layer.width + column] else kept.mask.pixels[row * kept.layer.width + column][3];
                    pixel.* *= @splat(factor);
                }
            }
        }
        kept.is_drawn = true;
        kept.is_whole = true;
        kept.is_behind = false;
    }
    // The texture is cut where its open record's placement is, and the walk
    // cuts its next record by that record's own.
    try renderer.cutBy(scene, open.curve);
    try renderer.setCutRows();
    if (group.picture) |shown| return renderer.compositePicture(&kept.layer, shown, open.placement.clip, scene.scale);
    renderer.compositeLayer(&kept.layer, kept.shown, group.blend, group.alpha, open.placement.clip, scene.scale);
}

/// Composites what `layer` holds of a picture's `from` over what the open
/// groups or the image hold under its `to`, as `scene.Picture` says, inside
/// `clip`.
fn compositePicture(renderer: *Renderer, layer: *const effects.Layer, shown: *const Picture, clip: Rect, scale: f32) void {
    if (!(shown.opacity > 0 and shown.to.w > 0 and shown.to.h > 0)) return;
    var it = renderer.pixelsInside(.init(shown.to, .{}, scale), .init(clip, .{}, scale));
    while (it.next()) |pixel| {
        const source = effects.samplePicture(layer, shown, pixel.center, scale);
        if (source[3] <= 0) continue;
        const below = renderer.pixelAtCanvas(pixel);
        renderer.storeAtCanvas(pixel, renderer.cutAt(pixel, below, effects.compositePicture(shown.blend, source, below)));
    }
}

/// Begins a layer of the innermost open group's mask, which meets the
/// layers before it as `look` says: the layer before it folds into the
/// group's mask first, when the mask folds its layers. The first layer
/// clears the mask, which only a group with a mask has.
fn beginMaskLayer(renderer: *Renderer, look: Record.MaskLook) Allocator.Error!void {
    const open = &renderer.open_groups.items[renderer.open_groups.items.len - 1];
    if (open.is_masking) {
        if (open.mask_look.is_folded) try renderer.foldMask(open);
    } else {
        const kept = &renderer.kept.items[open.kept];
        try resizeExact(effects.Color, &kept.mask_pixels, renderer.gpa, kept.pixels.items.len);
        @memset(kept.mask_pixels.items, @splat(0));
        kept.mask = kept.layer;
        kept.mask.pixels = kept.mask_pixels.items;
    }
    open.is_masking = true;
    open.mask_look = look;
}

/// Folds the layer of `open`'s mask that its records drew into the mask
/// that the layers before it made, by the layer's composite, and clears
/// the layer for the next, as css-masking-1 §the-mask-composite
/// composites them. The first layer's mask value is taken as it is.
fn foldMask(renderer: *Renderer, open: *OpenGroup) Allocator.Error!void {
    const kept = &renderer.kept.items[open.kept];
    const is_first = !open.has_total;
    if (is_first) try resizeExact(f32, &kept.total_pixels, renderer.gpa, kept.mask_pixels.items.len);
    open.has_total = true;
    const look = open.mask_look;
    for (kept.mask.pixels, kept.total_pixels.items) |*layer, *total| {
        const source = if (look.is_luminance) maskLuminance(layer.*) else layer.*[3];
        total.* = if (is_first) source else look.composite.apply(source, total.*);
        layer.* = @splat(0);
    }
}

/// The luminance mask value of a premultiplied color, from its color
/// channels with css-masking-1 §MaskValues' coefficients, which the
/// premultiplied channels already multiply by its alpha.
fn maskLuminance(color: effects.Color) f32 {
    return 0.2125 * color[0] + 0.7154 * color[1] + 0.0721 * color[2];
}

/// The element's border box of `box`, placed, in device pixels.
fn effectBox(box: Rect, placement: Placement, scale: f32) effects.Box {
    const min: Vec2 = .{ (box.x + placement.offset.x) * scale, (box.y + placement.offset.y) * scale };
    return .{ .min = min, .max = min + Vec2{ box.w * scale, box.h * scale } };
}

/// Composites `shown`, a part of `layer`, over what the open groups or the
/// image hold under it, with `mode` and faded by `alpha`, inside `clip`, a
/// rectangle in logical pixels that cuts as a scissor does.
fn compositeLayer(renderer: *Renderer, layer: *const effects.Layer, shown: filter_reach.Extent, mode: style.Blend, alpha: f32, clip: Rect, scale: f32) void {
    const cut: Box = .init(clip, .{}, scale);
    const box: Box = .{
        .min = .{ @floatFromInt(shown.x), @floatFromInt(shown.y) },
        .max = .{ @floatFromInt(shown.x + @as(i32, @intCast(shown.w))), @floatFromInt(shown.y + @as(i32, @intCast(shown.h))) },
    };
    const area = renderer.pixelsInside(box, cut);
    if (renderer.cuts.items.len == 0) return renderer.compositeArea(layer, mode, alpha, area);
    const len = renderer.cuts.items.len;
    var pieces: Pieces = .init(renderer, area);
    while (pieces.next()) |piece| {
        if (piece.share == 1) renderer.cuts.items.len = 0;
        defer renderer.cuts.items.len = len;
        renderer.compositeArea(layer, mode, alpha, piece.area);
    }
}

/// `compositeLayer` for the pixels of `area`.
fn compositeArea(renderer: *Renderer, layer: *const effects.Layer, mode: style.Blend, alpha: f32, area: PixelIterator) void {
    var it = area;
    while (it.next()) |pixel| {
        const source = layer.sample(pixel.x, pixel.y) * splat4(alpha);
        if (source[3] <= 0) continue;
        const below = renderer.pixelAtCanvas(pixel);
        renderer.storeAtCanvas(pixel, renderer.cutAt(pixel, below, effects.composite(mode, source, below)));
    }
}

/// Draws a group's backdrop filter: what is under its element's border
/// box, filtered, over it inside the box's rounded corners, or into
/// `target`, a layer that holds nothing yet. A filter that runs a row at a
/// time keeps no plane of what is under the box, as `drawBackdropRows` says.
/// Any other takes a plane of it. `area` is what the filter reads for all of
/// the box, and `shown` the part of it to draw.
fn drawBackdrop(renderer: *Renderer, group: *const Group, placement: Placement, scale: f32, filters: []const style.paint.FilterElement, target: ?*effects.Layer, area: filter_reach.Extent, shown: filter_reach.Extent) Allocator.Error!void {
    try renderer.setCutRows();
    // A texture that holds the backdrop fades with the group.
    const alpha = group.backdrop_alpha * placement.opacity * (if (target == null) group.alpha else 1);
    if (!(alpha > 0)) return;
    const box = effectBox(group.box, placement, scale);
    if (area.isEmpty()) return;
    const rounded: Record = .quad(.{ .rect = group.box, .corner_radii = group.radii });
    const quad: Quad = .init(rounded, .{ .min = box.min, .max = box.max }, scale);
    const cut: Box = .init(placement.clip, .{}, scale);
    if (group.backdrop_path == null and group.clip_path == null) if (effects.RowFilter.of(group.backdrop_filter)) |row_filter| {
        return renderer.drawBackdropRows(row_filter, area, shown, .{ .min = box.min, .max = box.max }, quad, cut, scale, alpha, target);
    };
    const count = @as(usize, area.w) * area.h;
    try resizeExact(effects.Color, &renderer.scratch, renderer.gpa, count + effects.scratchLength(group.backdrop_filter, filters, scale, area.w, area.h));
    const behind = renderer.scratch.items[0..count];
    var layer: effects.Layer = .{ .x = area.x, .y = area.y, .width = area.w, .height = area.h, .pixels = behind };
    for (0..area.h) |row| renderer.readRow(area, row, 0, behind[row * area.w ..][0..area.w]);
    try effects.filter(&layer, group.backdrop_filter, filters, .mirror, scale, renderer.scratch.items[count..], &renderer.kernel, renderer.gpa);
    // A path covers part of a pixel whose center its bounds leave out.
    const margin: f32 = if (group.backdrop_path != null) 0.5 else 0;
    // A clip path cuts the texture that a target is after its filters.
    const clip = if (target == null) group.clip_path else null;
    if (clip) |figure| try renderer.clip_cut.set(renderer.gpa, figure.placed(placement.offset, scale), 0, renderer.size[0]);
    if (group.backdrop_path) |figure| try renderer.backdrop_cut.set(renderer.gpa, figure.placed(placement.offset, scale), 0, renderer.size[0]);
    const inside_box = renderer.pixelsInside((Box{ .min = box.min, .max = box.max }).grown(margin), cut);
    // The path of a backdrop may cover a pixel past the area by the margin.
    var it: PixelIterator = if (std.meta.eql(area, shown)) inside_box else .init(inside_box.columns.intersect(.of(shown.x, shown.w)), inside_box.rows.intersect(.of(shown.y, shown.h)));
    while (it.next()) |pixel| {
        const inside = if (group.backdrop_path != null) renderer.backdrop_cut.coverage(pixel.center) else quad.coverageAt(pixel.center)[0];
        const clipped = if (clip != null) renderer.clip_cut.coverage(pixel.center) else 1;
        renderer.storeBackdrop(target, pixel, layer.sample(pixel.x, pixel.y), inside * clipped * alpha);
    }
}

/// Draws `filtered`, a pixel of the picture of a backdrop filter, over what
/// is behind it as far as `covered` says, inside the curves that cut now, or
/// into `target`, which those curves cut when it composites.
fn storeBackdrop(renderer: *Renderer, target: ?*effects.Layer, pixel: PixelIterator.Pixel, filtered: effects.Color, covered: f32) void {
    if (target) |layer| return storeAt(layer, pixel, filtered * splat4(covered));
    const shown = covered * renderer.cutCoverage(pixel);
    if (shown <= 0) return;
    renderer.storeAtCanvas(pixel, effects.over(filtered * splat4(shown), renderer.pixelAtCanvas(pixel)));
}

/// Draws a backdrop whose filter runs a row at a time (`effects.RowFilter`),
/// keeping no plane of what is behind it: the canvas still holds what was
/// behind where `effects.RowBlur` reads a row, since it reads none above the
/// one that it draws. Of `area`, what the filter reads for all of the box, it
/// draws `shown` and reads as far around that as the blur reaches, so a part
/// gets the colors that all of it gets.
fn drawBackdropRows(renderer: *Renderer, row_filter: effects.RowFilter, area: filter_reach.Extent, shown: filter_reach.Extent, box: Box, quad: Quad, cut: Box, scale: f32, alpha: f32, target: ?*effects.Layer) Allocator.Error!void {
    const width: usize = area.w;
    const height: usize = area.h;
    const deviation = row_filter.deviation * scale;
    const it = renderer.pixelsInside(box, cut);
    // The area holds every pixel the box covers.
    const columns = it.columns.intersect(.of(shown.x, shown.w));
    const rows = it.rows.intersect(.of(shown.y, shown.h));
    if (columns.start == columns.end) return;
    try resizeExact(effects.Color, &renderer.scratch, renderer.gpa, row_filter.scratchLength(scale, width, height));
    const line = renderer.scratch.items[0..width];
    const first: usize = @intCast(columns.start - area.x);
    const drawn = line[0..@intCast(columns.end - columns.start)];
    const behind: Behind = .{ .renderer = renderer, .area = area, .functions = row_filter.before, .line = line };
    var blurred: ?effects.RowBlur = if (deviation > 0) try .init(renderer.scratch.items[width..], &renderer.kernel, renderer.gpa, deviation, .mirror, width, height, first, drawn.len) else null;
    var y = rows.start;
    while (y < rows.end) : (y += 1) {
        const row: usize = @intCast(y - area.y);
        if (blurred) |*blur| blur.blurRow(behind, row, drawn) else _ = behind.rowOf(row, first, drawn.len);
        effects.applyColors(row_filter.after, drawn);
        // Where the box and every curve let a pixel through whole.
        const whole: PixelRange = if (target == null) renderer.uncutRun(y, quad.evenRun(y, columns)) else .of(columns.start, 0);
        var x = columns.start;
        while (x < columns.end) {
            const filtered = drawn[@intCast(x - columns.start)..];
            if (x >= whole.start and whole.end - x >= lanes_len) {
                renderer.blendColors(x, y, @as(Colors(lanes_len), @bitCast(filtered[0..lanes_len].*)) * @as(Colors(lanes_len), @splat(alpha)));
                x += lanes_len;
                continue;
            }
            const pixel: PixelIterator.Pixel = .{ .x = x, .y = y, .center = .{ @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5 } };
            renderer.storeBackdrop(target, pixel, filtered[0], quad.coverageAt(pixel.center)[0] * alpha);
            x += 1;
        }
    }
}

/// The rows of the canvas behind a backdrop, after the color functions before
/// its blur, each in `line` until the next.
const Behind = struct {
    renderer: *const Renderer,
    area: filter_reach.Extent,
    functions: []const style.Filter,
    line: []effects.Color,

    pub fn rowOf(behind: Behind, index: usize, start: usize, len: usize) []const effects.Color {
        const colors = behind.line[0..len];
        behind.renderer.readRow(behind.area, index, start, colors);
        effects.applyColors(behind.functions, colors);
        return colors;
    }
};

/// Reads into `colors` the premultiplied colors of the canvas along row
/// `row` of `area`, from its column `start`.
fn readRow(renderer: *const Renderer, area: filter_reach.Extent, row: usize, start: usize, colors: []effects.Color) void {
    for (colors, start..) |*color, column| {
        color.* = renderer.pixelAtCanvas(.{ .x = area.x + @as(i32, @intCast(column)), .y = area.y + @as(i32, @intCast(row)), .center = @splat(0) });
    }
}

/// Makes `list` hold `len` items whose values do not matter, with exactly that
/// room unless it had more. Unlike `ensureTotalCapacityPrecise`, a list that
/// must grow frees first, so the old room and the new are never held together.
fn resizeExact(comptime T: type, list: *std.ArrayList(T), gpa: Allocator, len: usize) Allocator.Error!void {
    if (list.capacity < len) {
        list.clearAndFree(gpa);
        try list.ensureTotalCapacityPrecise(gpa, len);
    }
    list.items.len = len;
}

/// The premultiplied color of a pixel of the window in the innermost open
/// group's texture, or in the image when no group is open.
fn pixelAtCanvas(renderer: *const Renderer, pixel: PixelIterator.Pixel) effects.Color {
    if (renderer.canvas()) |layer| return layer.sample(pixel.x, pixel.y);
    return unit(renderer.image[renderer.byteOf(pixel)..][0..4].*);
}

fn storeAtCanvas(renderer: *Renderer, pixel: PixelIterator.Pixel, color: effects.Color) void {
    if (renderer.canvas()) |layer| return storeAt(layer, pixel, color);
    renderer.image[renderer.byteOf(pixel)..][0..4].* = toBytes(color);
}

/// Where the bytes of a pixel of the image start.
fn byteOf(renderer: *const Renderer, pixel: PixelIterator.Pixel) usize {
    return (@as(usize, @intCast(pixel.y)) * renderer.size[0] + @as(usize, @intCast(pixel.x))) * 4;
}

/// Stores the premultiplied `color` of a pixel of the window in `layer`,
/// unless it is outside the layer.
fn storeAt(layer: *effects.Layer, pixel: PixelIterator.Pixel, color: effects.Color) void {
    const local_x = pixel.x - layer.x;
    const local_y = pixel.y - layer.y;
    if (local_x < 0 or local_y < 0 or local_x >= layer.width or local_y >= layer.height) return;
    layer.pixels[@as(usize, @intCast(local_y)) * layer.width + @as(usize, @intCast(local_x))] = color;
}

/// The texture records draw into now: the innermost open group's, or its
/// mask's past its mask record, or null for the image. A kept group's
/// texture takes nothing.
fn canvas(renderer: *const Renderer) ?*effects.Layer {
    const open = renderer.open_groups.getLastOrNull() orelse return null;
    const kept = &renderer.kept.items[open.kept];
    return if (open.is_masking) &kept.mask else &kept.layer;
}

/// The pixels that records draw into now: those of `canvas`, or the
/// image's.
fn canvasExtent(renderer: *const Renderer) filter_reach.Extent {
    const layer = renderer.canvas() orelse return .ofWindow(renderer.size);
    return .{ .x = layer.x, .y = layer.y, .w = layer.width, .h = layer.height };
}

/// Sets every pixel of `area` to `bytes`.
fn fill(renderer: *Renderer, area: PixelRect, bytes: [4]u8) void {
    for (area.y..area.y + area.h) |y| {
        const row = renderer.image[(y * renderer.size[0] + area.x) * 4 ..][0 .. area.w * 4];
        @memset(std.mem.bytesAsSlice([4]u8, row), bytes);
    }
}

/// Turns the premultiplied pixels of `area` into pixels with straight alpha.
fn unpremultiplyArea(renderer: *Renderer, area: PixelRect) void {
    for (area.y..area.y + area.h) |y| {
        const row = renderer.image[(y * renderer.size[0] + area.x) * 4 ..][0 .. area.w * 4];
        for (std.mem.bytesAsSlice([4]u8, row)) |*pixel| pixel.* = unpremultiply(pixel.*);
    }
}

/// The image of the last `draw`, row by row from the top, four bytes a
/// pixel: red, green, blue and alpha, with straight alpha.
pub fn pixels(renderer: *const Renderer) []const u8 {
    return renderer.image;
}

fn imageLength(size: [2]u32) usize {
    return @as(usize, size[0]) * size[1] * 4;
}

/// The number of bytes one texel takes.
fn texelLength(format: AtlasFormat) usize {
    return switch (format) {
        .a8 => 1,
        .rgba8 => 4,
    };
}

/// Copies the scene's uploads into the atlas pages, each grown once to the
/// lowest row an upload reaches; the atlas packs from the top down. A page
/// takes room for all its rows at its first upload and never grows: memory
/// never written costs nothing, while a page grown by `realloc` lands in
/// glibc's heap, which keeps it once freed.
fn copyUploads(renderer: *Renderer, scene: *const Scene) Allocator.Error!void {
    var reached: std.EnumArray(AtlasFormat, [atlas_max_pages]usize) = .initFill(@splat(0));
    for (scene.uploads.items) |upload| {
        const rect = upload.rect;
        assert(upload.page < atlas_max_pages);
        assert(@as(usize, rect.x) + rect.w <= atlas_page_size);
        assert(@as(usize, rect.y) + rect.h <= atlas_page_size);
        const rows = &reached.getPtr(upload.format)[upload.page];
        rows.* = @max(rows.*, @as(usize, rect.y) + rect.h);
    }
    var it = renderer.pages.iterator();
    while (it.next()) |entry| {
        for (entry.value, reached.get(entry.key)) |*page, rows| {
            const bytes = rows * atlas_page_size * texelLength(entry.key);
            if (bytes <= page.items.len) continue;
            try page.ensureTotalCapacityPrecise(renderer.gpa, atlas_page_size * atlas_page_size * texelLength(entry.key));
            @memset(page.addManyAsSliceAssumeCapacity(bytes - page.items.len), 0);
        }
    }

    for (scene.uploads.items) |upload| {
        const rect = upload.rect;
        const texel_len = texelLength(upload.format);
        const page = renderer.pages.get(upload.format)[upload.page].items;
        const row_len = rect.w * texel_len;
        for (0..rect.h) |row| {
            const source = scene.upload_bytes.items[upload.start + row * row_len ..][0..row_len];
            const target_start = ((rect.y + row) * atlas_page_size + rect.x) * texel_len;
            @memcpy(page[target_start..][0..row_len], source);
        }
    }
}

/// Samples an atlas page at a position in texels, as a linear GPU sampler
/// does: it mixes the four texels whose centers are nearest, each by how
/// near it is. A position on a texel's center gives that texel alone. Each
/// channel comes back from 0 to 1, and a color with its alpha multiplied in,
/// as the atlas holds it.
fn sample(renderer: *const Renderer, format: AtlasFormat, page: u16, position: Vec2) @Vector(4, f32) {
    // Texel `i` has its center at `i + 0.5`.
    const from_center = position - @as(Vec2, @splat(0.5));
    const first = @floor(from_center);
    const toward_next = from_center - first;
    var mixed: @Vector(4, f32) = @splat(0);
    for ([2]f32{ 0, 1 }) |down| {
        for ([2]f32{ 0, 1 }) |across| {
            const step: Vec2 = .{ across, down };
            const shares = @select(f32, step == zero2, @as(Vec2, @splat(1)) - toward_next, toward_next);
            mixed += unit(renderer.texel(format, page, first + step)) * splat4(shares[0] * shares[1]);
        }
    }
    return mixed;
}

/// Reads the texel at a column and a row of an atlas page. Past an edge of
/// the page it reads the texel at that edge, and a row that no upload
/// reached reads as zero.
fn texel(renderer: *const Renderer, format: AtlasFormat, page: u16, position: Vec2) [4]u8 {
    assert(page < atlas_max_pages);

    var bytes: [4]u8 = @splat(0);
    const texels = renderer.pages.get(format)[page].items;
    const inside = std.math.clamp(position, zero2, @as(Vec2, @splat(atlas_page_size - 1)));
    const column: usize = @trunc(inside[0]);
    const row: usize = @trunc(inside[1]);
    const texel_len = texelLength(format);
    const start = (row * atlas_page_size + column) * texel_len;
    if (start >= texels.len) return bytes;
    @memcpy(bytes[0..texel_len], texels[start..][0..texel_len]);
    return bytes;
}

fn drawRecord(renderer: *Renderer, record: Record, placement: Placement, scale: f32) void {
    const box: Box = .init(record.rect, placement.offset, scale);
    const clip: Box = .init(placement.clip, .{}, scale);
    const opacity = splat4(placement.opacity);
    switch (record.kind) {
        .quad => {
            if (record.groupOf() != null) return;
            const quad: Quad = .init(record, box, scale);
            // A quad's antialiasing reaches half a pixel past its rectangle.
            var it = renderer.pixelsInside(box.grown(0.5), clip);
            if (record.page != 0) {
                const styled: Styled = .init(record, quad, box);
                while (it.next()) |pixel| renderer.blend(pixel, styled.colorAt(pixel.center) * opacity);
                return;
            }
            renderer.drawQuad(&quad, opacity, it);
        },
        .gradient => {
            if (record.isRamp()) {
                const span: FilledSpan = .{ .shape = .init(record, box, scale), .gradient = .init(record, box, scale) };
                renderer.drawFilled(&span, opacity, renderer.pixelsInside(box.grown(0.5), clip));
                return;
            }
            const quad: FilledQuad = .{ .quad = .init(record, box, scale), .gradient = .init(record, box, scale) };
            renderer.drawFilled(&quad, opacity, renderer.pixelsInside(box.grown(0.5), clip));
        },
        .shadow => {
            if (record.isInset()) {
                const inset: InsetShadow = .init(record, placement.offset, scale);
                const area = renderer.pixelsInside(box.grown(0.5), clip);
                if (inset.blurred) |*blurred| return renderer.drawShade(&inset, blurred, opacity, area);
                var it: Ring = .init(area, inset.empty());
                while (it.next()) |pixel| {
                    renderer.blend(pixel, inset.colorAt(pixel.center) * opacity);
                }
                return;
            }
            if (record.casterOf()) |caster| {
                const cast: CutShadow = .init(record, caster, placement.offset, scale);
                const area = renderer.pixelsInside(box.grown(cast.reach() + 0.5), clip);
                if (cast.blurred) |*blurred| return renderer.drawShade(&cast, blurred, opacity, area);
                var it: Ring = .init(area, cast.caster.hole());
                while (it.next()) |pixel| {
                    renderer.blend(pixel, cast.colorAt(pixel.center) * opacity);
                }
                return;
            }
            const shadow = Shadow.init(record, box, scale) orelse {
                // With no blur, or with no area, the shape is drawn as it is.
                const quad: Quad = .init(record, box, scale);
                var it = renderer.pixelsInside(box.grown(0.5), clip);
                while (it.next()) |pixel| {
                    renderer.blend(pixel, quad.colorAt(pixel.center) * opacity);
                }
                return;
            };
            renderer.drawShade(&shadow, &shadow, opacity, renderer.pixelsInside(box.grown(shadow.reach + 0.5), clip));
        },
        .glyph => {
            const source = Source.init(record, box) orelse return;
            const color = premultiply(record.color);
            const correction: ?Correction = .of(record);
            var it = renderer.pixelsInside(box, clip);
            while (it.next()) |pixel| {
                const coverage = Correction.apply(correction, renderer.sample(.a8, record.page, source.positionUnder(pixel.center))[0]);
                renderer.blend(pixel, color * splat4(coverage) * opacity);
            }
        },
        .image => {
            const source = Source.init(record, box) orelse return;
            const tint = premultiply(record.color);
            var it = renderer.pixelsInside(box, clip);
            if (!std.mem.allEqual(u16, &record.b, 0)) {
                // Cut by the rounded corners that `b` holds, as a quad of
                // those radii over the box that `Record.cutBy` puts around
                // it covers its pixels.
                var shape = record;
                shape.a = record.b;
                shape.b = @splat(0);
                const corners: Quad = .init(shape, .init(record.cutOf(), placement.offset, scale), scale);
                while (it.next()) |pixel| {
                    const covered, _ = corners.coverageAt(pixel.center);
                    const texel_color = renderer.sample(.rgba8, record.page, source.positionUnder(pixel.center));
                    renderer.blend(pixel, texel_color * tint * splat4(covered) * opacity);
                }
                return;
            }
            while (it.next()) |pixel| {
                const texel_color = renderer.sample(.rgba8, record.page, source.positionUnder(pixel.center));
                renderer.blend(pixel, texel_color * tint * opacity);
            }
        },
    }
}

/// `drawRecord` where curves cut: it draws each piece of the record that they
/// let through, and asks no pixel of one that has one share.
fn drawPieces(renderer: *Renderer, record: Record, placement: Placement, scale: f32) Allocator.Error!void {
    const reached: Box = .init(drawnRect(record), placement.offset, scale);
    const area = renderer.pixelsInside(reached.grown(1), .init(placement.clip, .{}, scale));
    if (area.isEmpty()) return;
    try renderer.setCutRows();
    const len = renderer.cuts.items.len;
    var pieces: Pieces = .init(renderer, area);
    while (pieces.next()) |piece| {
        if (piece.share != null) renderer.cuts.items.len = 0;
        defer renderer.cuts.items.len = len;
        var part = placement;
        part.opacity *= piece.share orelse 1;
        part.clip = piece.area.rect(scale);
        renderer.drawRecord(record, part, scale);
    }
}

/// The pieces of an area that the curves of `cuts` let something through,
/// row by row, with rows that they cut alike taken together. The curves have
/// their rows from `setCutRows`.
const Pieces = struct {
    renderer: *Renderer,
    /// The area, whose `y` is the first row of those that are taken now.
    area: PixelIterator,
    /// The first row past them.
    until: i32,

    const Piece = struct {
        area: PixelIterator,
        /// The share that the curves let through of each of its pixels, or
        /// null where it is not one for all.
        share: ?f32,
    };

    fn init(renderer: *Renderer, area: PixelIterator) Pieces {
        var pieces: Pieces = .{ .renderer = renderer, .area = area, .until = area.rows.start };
        pieces.takeRows();
        return pieces;
    }

    fn takeRows(pieces: *Pieces) void {
        const area = &pieces.area;
        area.x = area.columns.start;
        area.y = pieces.until;
        if (area.y >= area.rows.end) return;
        pieces.until = area.rows.end;
        for (pieces.renderer.cut_rows.items[0..pieces.renderer.cut_rows_len]) |*rows| pieces.until = @min(pieces.until, rows.untilOf(area.y));
        for (pieces.renderer.cuts.items) |*shape| {
            if (shape.traced == null) pieces.until = shape.untilOf(area.y, pieces.until);
        }
    }

    fn next(pieces: *Pieces) ?Piece {
        const area = &pieces.area;
        while (area.y < area.rows.end) {
            while (area.x < area.columns.end) {
                const start = area.x;
                const share, const end = pieces.stretchAt(start);
                area.x = @min(end, area.columns.end);
                if (share == 0) continue;
                return .{ .area = .init(.{ .start = start, .end = area.x }, .{ .start = area.y, .end = pieces.until }), .share = share };
            }
            pieces.takeRows();
        }
        return null;
    }

    /// The share that every curve together lets through of the pixels from
    /// `column` on, or null where it is not one for all, and where they end.
    fn stretchAt(pieces: *const Pieces, column: i32) struct { ?f32, i32 } {
        const renderer = pieces.renderer;
        var end: i32 = std.math.maxInt(i32);
        var share: ?f32 = 1;
        for (renderer.cuts.items) |*shape| {
            const rows = renderer.rowsOf(shape) orelse {
                const whole = shape.wholeRun(pieces.area.y, pieces.area.columns);
                if (column < whole.start or column >= whole.end) share = null;
                if (column < whole.end) end = @min(end, if (column < whole.start) whole.start else whole.end);
                continue;
            };
            const stretch = rows.at(column, pieces.area.y);
            const covered = stretch.share orelse {
                end = @min(end, stretch.end);
                share = null;
                continue;
            };
            const through = if (shape.traced.?.is_outside) 1 - covered else covered;
            if (through == 0) return .{ 0, stretch.end };
            end = @min(end, stretch.end);
            if (share) |before| share = before * through;
        }
        return .{ share, end };
    }
};

/// Draws 3D context `context` of segment `segment`, whose record the
/// placement `placement` placed.
fn drawContext(renderer: *Renderer, scene: *const Scene, segment: u32, context: u32, placement: Placement) Allocator.Error!void {
    const drawer: ContextDrawer = .{ .renderer = renderer, .scene = scene, .placement = placement };
    try emitContext(scene, renderer.gpa, &renderer.half_planes, segment, context, placement.offset, &drawer);
}

/// What `emitContext` hands the runs of a context to.
const ContextDrawer = struct {
    renderer: *Renderer,
    scene: *const Scene,
    placement: Placement,

    pub fn drawItem(drawer: *const ContextDrawer, item: PlaneItem) void {
        drawer.renderer.drawPlaneItem(drawer.scene, item, drawer.placement);
    }
};

/// Draws the video that `record` of `item` stands for, entry `index` of the
/// scene's videos, over `area`, where `back` takes a pixel to the plane. Out
/// of line, so that it takes no register of the loops around it.
noinline fn drawPlaneVideo(renderer: *Renderer, scene: *const Scene, record: Record, index: u32, item: PlaneItem, back: space.Homography, area: PixelIterator, placed_opacity: f32) void {
    const Painter = struct {
        sampler: video.Sampler,
        opacity: Premultiplied,
        box: Box,
        shape: PictureShape,

        inline fn even(_: *const @This()) ?Premultiplied {
            return null;
        }

        inline fn colorAt(painter: *const @This(), local: Local) ?Premultiplied {
            const covered = painter.shape.coverageAt(local);
            if (covered <= 0) return null;
            return painter.pictureAt(local.point, covered);
        }

        inline fn wholeAt(painter: *const @This(), point: Vec2) ?Premultiplied {
            return painter.pictureAt(point, 1);
        }

        inline fn pictureAt(painter: *const @This(), point: Vec2, covered: f32) Premultiplied {
            const box = painter.box;
            return painter.sampler.colorAt((point - box.min) / (box.max - box.min)) * splat4(covered) * painter.opacity;
        }
    };
    const sampler = video.Sampler.init(scene, record, index) orelse return;
    const box: Box = .init(record.rect, .{}, 1);
    const painter: Painter = .{
        .sampler = sampler,
        .opacity = splat4(placed_opacity * item.opacity * sampler.alpha),
        .box = box,
        .shape = .init(record.rect, record.videoCut().box, record.a),
    };
    renderer.drawInPlane(painter.shape.rows(back, area), item.half_planes, back, area, &painter);
}

/// Blends what `painter` paints over the part of `area` inside `half_planes`,
/// where `back` takes a pixel to the plane. `rows` tells which pixels it need
/// not measure.
///
/// `painter` must have three methods. `colorAt` takes a `Local` and gives the
/// color of the pixel there times the share of it that is covered, or null
/// where nothing shows. `wholeAt` takes a point and gives the same for a pixel
/// there that is covered whole. `even` gives its color where every point has the
/// same, or null.
inline fn drawInPlane(renderer: *Renderer, rows: PlaneRows, half_planes: []const space.HalfPlane, back: space.Homography, area: PixelIterator, painter: anytype) void {
    var y = area.rows.start;
    while (y < area.rows.end) : (y += 1) {
        const row: PixelRange = .of(y, 1);
        const shown, const whole = rows.at(y, area.columns);
        for ([_]PixelRange{ .{ .start = shown.start, .end = whole.start }, .{ .start = whole.end, .end = shown.end } }) |edge| {
            var it: PixelIterator = .init(edge, row);
            while (it.next()) |pixel| {
                const local = planeAt(back, pixel.center) orelse continue;
                const color = painter.colorAt(local) orelse continue;
                if (holds(half_planes, local.point)) renderer.blend(pixel, color);
            }
        }
        var it: PixelIterator = .init(whole, row);
        if (painter.even()) |color| {
            if (!(color[3] > 0)) continue;
            if (half_planes.len == 0) {
                renderer.blendRun(y, whole, color);
                continue;
            }
        }
        while (it.next()) |pixel| {
            const point = pointAt(back, pixel.center);
            const color = painter.wholeAt(point) orelse continue;
            if (holds(half_planes, point)) renderer.blend(pixel, color);
        }
    }
}

/// Whether the record `above` of a plane is a video that hides all of
/// `record` under it, as `Record.hides` says, and has an opaque picture.
fn isUnderVideo(scene: *const Scene, record: Record, above: Record) bool {
    const index = above.videoIndex() orelse return false;
    if (!above.hides(record)) return false;
    const sampler = video.Sampler.init(scene, above, index) orelse return false;
    return !sampler.picture.has_alpha;
}

/// Draws `record` of `item`, an image that is a picture, as `drawPlaneVideo`
/// draws a video.
noinline fn drawPlanePicture(renderer: *Renderer, record: Record, item: PlaneItem, back: space.Homography, area: PixelIterator, placed_opacity: f32) void {
    const Painter = struct {
        renderer: *const Renderer,
        source: Source,
        color: Premultiplied,
        page: u16,
        shape: PictureShape,

        inline fn even(_: *const @This()) ?Premultiplied {
            return null;
        }

        inline fn colorAt(painter: *const @This(), local: Local) ?Premultiplied {
            const covered = painter.shape.coverageAt(local);
            if (covered <= 0) return null;
            return painter.pictureAt(local.point, covered);
        }

        inline fn wholeAt(painter: *const @This(), point: Vec2) ?Premultiplied {
            return painter.pictureAt(point, 1);
        }

        inline fn pictureAt(painter: *const @This(), point: Vec2, covered: f32) Premultiplied {
            return painter.color * splat4(covered) * painter.renderer.sample(.rgba8, painter.page, painter.source.positionUnder(point));
        }
    };
    const box: Box = .init(record.rect, .{}, 1);
    const source = Source.init(record, box) orelse return;
    const ends = record.endsOf();
    var shape: PictureShape = .init(ends, record.cutOf(), record.b);
    if (ends.x < record.rect.x) shape.piece.min[0] = box.min[0];
    if (ends.y < record.rect.y) shape.piece.min[1] = box.min[1];
    if (ends.x + ends.w > box.max[0]) shape.piece.max[0] = box.max[0];
    if (ends.y + ends.h > box.max[1]) shape.piece.max[1] = box.max[1];
    const painter: Painter = .{ .renderer = renderer, .source = source, .color = premultiply(record.color) * splat4(placed_opacity * item.opacity), .page = record.page, .shape = shape };
    renderer.drawInPlane(shape.rows(back, area), item.half_planes, back, area, &painter);
}

/// What a picture in a plane covers, in the plane's lengths: it fades over a
/// pixel where it ends, as a quad does, and where the box that cuts it is
/// round.
const PictureShape = struct {
    center: Vec2,
    half: Vec2,
    cut_center: Vec2,
    cut_half: Vec2,
    radii: [4]f32,
    is_round: bool,
    /// Where the pieces beside this one start, or infinity where the picture
    /// ends. Such a side is hard: each pixel is of the piece that its center
    /// is in.
    piece: Box,

    /// The shape of a picture that ends where `ends` does and that `cut` cuts,
    /// rounded by `radii` in fixed point.
    fn init(ends: Rect, cut: Rect, radii: [4]u16) PictureShape {
        var corners: [4]f32 = undefined;
        for (&corners, radii) |*corner, radius| corner.* = @as(f32, @floatFromInt(radius)) / Record.fixed_steps;
        return .{
            .center = .{ ends.x + ends.w / 2, ends.y + ends.h / 2 },
            .half = .{ ends.w / 2, ends.h / 2 },
            .cut_center = .{ cut.x + cut.w / 2, cut.y + cut.h / 2 },
            .cut_half = .{ cut.w / 2, cut.h / 2 },
            .radii = fitRadii(corners, cut.w, cut.h),
            .is_round = !std.mem.allEqual(u16, &radii, 0),
            .piece = .{ .min = @splat(-std.math.inf(f32)), .max = @splat(std.math.inf(f32)) },
        };
    }

    /// The share of a pixel over `local` that the picture covers.
    fn coverageAt(shape: *const PictureShape, local: Local) f32 {
        if (@reduce(.Or, local.point < shape.piece.min) or @reduce(.Or, local.point >= shape.piece.max)) return 0;
        const covered = Projected.coverage(local, shape.center, shape.half, @splat(0));
        if (!shape.is_round) return covered;
        return @min(covered, Projected.coverage(local, shape.cut_center, shape.cut_half, shape.radii));
    }

    /// The rows of the picture in `area`, where `back` takes a pixel to the
    /// plane.
    fn rows(shape: *const PictureShape, back: space.Homography, area: PixelIterator) PlaneRows {
        const ends: Box = .around(shape.center, shape.half);
        var whole = ends.intersect(shape.piece);
        if (shape.is_round) whole = whole.intersect(.inArcs(shape.cut_center, shape.cut_half, shape.radii));
        return .init(ends, whole, back, area);
    }
};

/// Which pixels of a row something in a plane may show in, and which of them
/// it covers whole, so that only those between the two are measured.
const PlaneRows = struct {
    /// The box outside which nothing shows, or null where that is not known.
    shown: ?BoxLines,
    /// The box inside which every pixel is covered whole, or null where that
    /// is not known.
    whole: ?BoxLines,

    const all: PlaneRows = .{ .shown = null, .whole = null };

    /// The rows in `area` of something that shows nothing half a pixel outside
    /// `shown` and covers all that is half a pixel inside `whole`, where `back`
    /// takes a pixel to the plane.
    fn init(shown: Box, whole: Box, back: space.Homography, area: PixelIterator) PlaneRows {
        const h = back.h;
        // A plane that is seen from its edge has no map back.
        for (h) |row| for (row) |entry| if (!std.math.isFinite(entry)) return .all;
        // The depth is linear over the screen, so a corner has the least.
        var depth = std.math.inf(f32);
        for ([_]i32{ area.columns.start, area.columns.end }) |x| {
            for ([_]i32{ area.rows.start, area.rows.end }) |y| depth = @min(depth, back.apply(@floatFromInt(x), @floatFromInt(y))[2]);
        }
        if (!(depth > 0)) return .all;
        // The most that a step of one pixel moves a point of the box along
        // each axis. Each row of the Jacobian is linear in the point, so it is
        // longest at an end of the box.
        var step: Vec2 = @splat(0);
        for ([_]Vec2{ shown.min, shown.max }) |end| {
            const across = @as(Vec2, .{ h[0][0], h[1][0] }) - end * @as(Vec2, @splat(h[2][0]));
            const down = @as(Vec2, .{ h[0][1], h[1][1] }) - end * @as(Vec2, @splat(h[2][1]));
            step = @max(step, @sqrt(across * across + down * down));
        }
        step /= @splat(depth);

        // A pixel half a step inside every side is covered whole, and the other
        // half of the step is more than the roundings.
        const held = whole.intersect(shown);
        const inside: Box = .{ .min = held.min + step, .max = held.max - step };
        // Outside the box a step grows with the distance, by the share of the
        // depth that it changes. Where that is little, a step beside the box
        // is as good as one in it.
        const is_even = @sqrt(h[2][0] * h[2][0] + h[2][1] * h[2][1]) <= depth / 10;
        const around = shown.grown(@reduce(.Max, step));
        const is_open = @reduce(.And, inside.min < inside.max);
        return .{ .shown = if (is_even) .init(around, back) else null, .whole = if (is_open) .init(inside, back) else null };
    }

    /// The pixels of row `y` among `columns` that something may show in, and the
    /// run of them that are covered whole.
    fn at(rows: *const PlaneRows, y: i32, columns: PixelRange) [2]PixelRange {
        const shown = if (rows.shown) |lines| lines.pixelsOf(y, columns) else columns;
        const whole = if (rows.whole) |lines| lines.pixelsOf(y, shown) else PixelRange{ .start = shown.end, .end = shown.end };
        return .{ shown, whole };
    }
};

/// The sides of a box in a plane, as lines on the screen: left, top, right and
/// bottom. A pixel is on the box's side of one where the sum of its place
/// times `across` and `down` and of `start` is not negative.
const BoxLines = struct {
    across: @Vector(4, f32),
    down: @Vector(4, f32),
    start: @Vector(4, f32),

    /// `back` takes a pixel to the plane.
    fn init(box: Box, back: space.Homography) BoxLines {
        const edges: @Vector(4, f32) = .{ box.min[0], box.min[1], box.max[0], box.max[1] };
        const sides: @Vector(4, f32) = .{ 1, 1, -1, -1 };
        // Times its depth, which is positive, a point's distance from an edge
        // is linear over the screen.
        const h = back.h;
        var lines: [3]@Vector(4, f32) = undefined;
        for (&lines, 0..) |*line, axis| {
            line.* = sides * (@Vector(4, f32){ h[0][axis], h[1][axis], h[0][axis], h[1][axis] } - edges * splat4(h[2][axis]));
        }
        return .{ .across = lines[0], .down = lines[1], .start = lines[2] };
    }

    /// The pixels of row `y` among `within` whose centers are in the box.
    fn pixelsOf(lines: *const BoxLines, y: i32, within: PixelRange) PixelRange {
        const none: @Vector(4, f32) = @splat(0);
        const far: @Vector(4, f32) = @splat(std.math.inf(f32));
        const from = lines.start + lines.down * splat4(@as(f32, @floatFromInt(y)) + 0.5);
        // A side that runs along the row has all of it on one side.
        const crossings = @select(f32, lines.across == none, @select(f32, from < none, far, -far), -from / lines.across);
        const low = @reduce(.Max, @select(f32, lines.across >= none, crossings, -far));
        const high = @reduce(.Min, @select(f32, lines.across < none, crossings, far));
        return .covered(low, high, within);
    }
};

/// Draws the records of `item` through its matrix, inside its half-planes
/// and the placement's clip.
fn drawPlaneItem(renderer: *Renderer, scene: *const Scene, item: PlaneItem, placement: Placement) void {
    const map: space.Homography = .of(item.matrix);
    const back = map.inverse();
    const clip: Box = .init(placement.clip, .{}, scene.scale);
    const opacity = splat4(placement.opacity * item.opacity);
    const has_videos = scene.videos.entries.items.len != 0;
    const is_shifted = item.letter_shift.x != 0 or item.letter_shift.y != 0;
    const records = scene.segments.items[item.segment].records.items[item.first..][0..item.len];
    for (records, 1..) |given, next| {
        if (has_videos and next < records.len and isUnderVideo(scene, given, records[next])) continue;
        var record = given;
        if (is_shifted and given.isLetter()) {
            record.rect.x += item.letter_shift.x;
            record.rect.y += item.letter_shift.y;
        }
        const drawn = drawnRect(record);
        const reach = reachOf(map, drawn) orelse continue;
        const box: Box = .{ .min = .{ record.rect.x, record.rect.y }, .max = .{ record.rect.x + record.rect.w, record.rect.y + record.rect.h } };
        var it = renderer.pixelsInside(reach, clip);
        if (has_videos) if (record.videoIndex()) |index| {
            renderer.drawPlaneVideo(scene, record, index, item, back, it, placement.opacity);
            continue;
        };
        switch (record.kind) {
            .quad, .gradient, .shadow => renderer.drawPlaneBox(record, item, back, it, scene.scale, opacity),
            .glyph, .image => {
                if (!record.isLetter()) {
                    renderer.drawPlanePicture(record, item, back, it, placement.opacity);
                    continue;
                }
                const source = Source.init(record, box) orelse continue;
                const color = premultiply(record.color);
                const correction: ?Correction = if (record.kind == .glyph) .of(record) else null;
                while (it.next()) |pixel| {
                    const local = planeAt(back, pixel.center) orelse continue;
                    const p = local.point;
                    if (p[0] < box.min[0] or p[1] < box.min[1] or p[0] >= box.max[0] or p[1] >= box.max[1]) continue;
                    if (!holds(item.half_planes, p)) continue;
                    const under = source.positionUnder(p);
                    const shade = if (record.kind == .glyph)
                        color * splat4(Correction.apply(correction, renderer.sample(.a8, record.page, under)[0]))
                    else
                        color * renderer.sample(.rgba8, record.page, under);
                    renderer.blend(pixel, shade * opacity);
                }
            },
        }
    }
}

/// Draws `record` of `item`, a quad, a gradient or a shadow, over `area`, where
/// `back` takes a pixel to the plane.
fn drawPlaneBox(renderer: *Renderer, record: Record, item: PlaneItem, back: space.Homography, area: PixelIterator, scale: f32, opacity: Premultiplied) void {
    if (area.isEmpty()) return;
    const quad: Projected = .init(record);
    const box: Box = .init(record.rect, .{}, 1);
    switch (record.kind) {
        .quad => {
            if (record.page != 0) {
                // Its styles are measured in the device pixels of the plane, as
                // `styledBorder` in `record.frag` does.
                const placed: Box = .init(record.rect, .{}, scale);
                const painter: StyledPainter = .{ .quad = &quad, .styled = .init(record, .init(record, placed, scale), placed), .scale = scale, .opacity = opacity };
                renderer.drawInPlane(quad.rows(back, area), item.half_planes, back, area, &painter);
                return;
            }
            const painter: QuadPainter = .{ .quad = &quad, .opacity = opacity };
            renderer.drawInPlane(quad.rows(back, area), item.half_planes, back, area, &painter);
        },
        .gradient => {
            if (record.isRamp()) {
                // The span's `t` and its shape are measured in the plane, as a
                // quad's edge is.
                const painter: RampPainter = .{ .shape = .init(record, box, 1), .span = .init(record, box, 1), .opacity = opacity };
                renderer.drawInPlane(painter.shape.rows(back, area), item.half_planes, back, area, &painter);
                return;
            }
            const painter: GradientPainter = .{ .quad = &quad, .gradient = .init(record, box, 1), .opacity = opacity };
            renderer.drawInPlane(quad.rows(back, area), item.half_planes, back, area, &painter);
        },
        .shadow => {
            if (record.isInset()) {
                const painter: InsetPainter = .init(record, opacity);
                renderer.drawInPlane(painter.rows(back, area), item.half_planes, back, area, &painter);
                return;
            }
            // A blur measured in the plane is smooth already, and goes through
            // the matrix with the plane.
            const blurred: ?Shadow = .init(record, box, 1);
            if (record.casterOf()) |caster| {
                const painter: CastPainter = .{
                    .caster = .init(.quad(.{ .rect = caster.rect, .corner_radii = caster.corner_radii })),
                    .blurred = blurred,
                    .sharp = &quad,
                    .opacity = opacity,
                };
                renderer.drawInPlane(painter.rows(back, area), item.half_planes, back, area, &painter);
                return;
            }
            if (blurred) |*shadow| {
                const painter: BlurPainter = .{ .shadow = shadow, .opacity = opacity };
                renderer.drawInPlane(.all, item.half_planes, back, area, &painter);
                return;
            }
            const painter: QuadPainter = .{ .quad = &quad, .opacity = opacity };
            renderer.drawInPlane(quad.rows(back, area), item.half_planes, back, area, &painter);
        },
        .glyph, .image => unreachable,
    }
}

/// Paints a quad in a plane for `drawInPlane`, over its own background.
const QuadPainter = struct {
    quad: *const Projected,
    opacity: Premultiplied,

    inline fn even(painter: *const QuadPainter) ?Premultiplied {
        return painter.quad.background * painter.opacity;
    }

    inline fn colorAt(painter: *const QuadPainter, local: Local) ?Premultiplied {
        const color = painter.quad.colorAt(local, painter.quad.background);
        return if (color[3] > 0) color * painter.opacity else null;
    }

    inline fn wholeAt(painter: *const QuadPainter, _: Vec2) ?Premultiplied {
        return painter.even();
    }
};

/// Paints a quad whose border has a style for `drawInPlane`.
const StyledPainter = struct {
    quad: *const Projected,
    styled: Styled,
    scale: f32,
    opacity: Premultiplied,

    inline fn even(painter: *const StyledPainter) ?Premultiplied {
        return painter.quad.background * painter.opacity;
    }

    inline fn colorAt(painter: *const StyledPainter, local: Local) ?Premultiplied {
        const color = painter.quad.styledColorAt(local, painter.styled, local.point * @as(Vec2, @splat(painter.scale)));
        return if (color[3] > 0) color * painter.opacity else null;
    }

    inline fn wholeAt(painter: *const StyledPainter, _: Vec2) ?Premultiplied {
        return painter.even();
    }
};

/// Paints a quad with a gradient of two colors for `drawInPlane`.
const GradientPainter = struct {
    quad: *const Projected,
    gradient: Gradient,
    opacity: Premultiplied,

    inline fn even(_: *const GradientPainter) ?Premultiplied {
        return null;
    }

    inline fn colorAt(painter: *const GradientPainter, local: Local) ?Premultiplied {
        const color = painter.quad.colorAt(local, painter.gradient.colorAt(local.point));
        return if (color[3] > 0) color * painter.opacity else null;
    }

    inline fn wholeAt(painter: *const GradientPainter, point: Vec2) ?Premultiplied {
        return painter.gradient.colorAt(point) * painter.opacity;
    }
};

/// Paints a span of a gradient of many stops for `drawInPlane`.
const RampPainter = struct {
    shape: RampShape,
    span: RampFill,
    opacity: Premultiplied,

    inline fn even(_: *const RampPainter) ?Premultiplied {
        return null;
    }

    inline fn colorAt(painter: *const RampPainter, local: Local) ?Premultiplied {
        const color = painter.span.colorAt(local.point) * splat4(painter.shape.coverageInPlane(local));
        return if (color[3] > 0) color * painter.opacity else null;
    }

    inline fn wholeAt(painter: *const RampPainter, point: Vec2) ?Premultiplied {
        const color = painter.span.colorAt(point);
        return if (color[3] > 0) color * painter.opacity else null;
    }
};

/// Paints an inset shadow for `drawInPlane`. Its pixels covered whole are those
/// in the hole, where nothing of it shows.
const InsetPainter = struct {
    /// The border box, whose border surrounds the padding box.
    padding: Projected,
    /// The hole, blurred, or null when it has no blur or no area.
    blurred: ?Shadow,
    sharp: Projected,
    /// Whether the hole has no area, so that the shadow fills the padding box.
    is_closed: bool,
    color: Premultiplied,
    opacity: Premultiplied,

    /// The padding box cuts the shadow as a quad's border surrounds it, and the
    /// hole is measured in the plane, as a blur is.
    fn init(record: Record, opacity: Premultiplied) InsetPainter {
        var cut = record;
        cut.kind = .quad;
        const cast = record.insetOf();
        const hole = holeOf(cast);
        const shape: Record = .shadow(.{ .rect = hole.rect, .corner_radii = hole.radii, .blur = cast.blur, .color = cast.color });
        return .{
            .padding = .init(cut),
            .blurred = .init(shape, .init(hole.rect, .{}, 1), 1),
            .sharp = .init(shape),
            .is_closed = !(hole.rect.w > 0 and hole.rect.h > 0),
            .color = premultiply(record.color),
            .opacity = opacity,
        };
    }

    inline fn even(_: *const InsetPainter) ?Premultiplied {
        return @splat(0);
    }

    fn rows(painter: *const InsetPainter, back: space.Homography, area: PixelIterator) PlaneRows {
        const padding = &painter.padding;
        const hole: Box = if (painter.is_closed)
            .{ .min = zero2, .max = zero2 }
        else if (painter.blurred) |*blurred|
            blurred.hole()
        else
            painter.sharp.inside();
        return .init(.around(padding.center, padding.half), hole, back, area);
    }

    inline fn colorAt(painter: *const InsetPainter, local: Local) ?Premultiplied {
        const inside = painter.padding.coverageAt(local)[1];
        if (inside <= 0) return null;
        const covered: f32 = if (painter.is_closed)
            0
        else if (painter.blurred) |*blurred|
            blurred.alphaAt(local.point)
        else
            painter.sharp.outerCoverageAt(local);
        return painter.color * splat4(inside * (1 - covered)) * painter.opacity;
    }

    inline fn wholeAt(_: *const InsetPainter, _: Vec2) ?Premultiplied {
        return null;
    }
};

/// Paints a shadow that shows only outside the box that casts it, for
/// `drawInPlane`. Its pixels covered whole are those in that box.
const CastPainter = struct {
    caster: Projected,
    /// The shadow blurred, or null when it has no blur or no area.
    blurred: ?Shadow,
    sharp: *const Projected,
    opacity: Premultiplied,

    /// All of `area` may show it but the box that casts it.
    fn rows(painter: *const CastPainter, back: space.Homography, area: PixelIterator) PlaneRows {
        var found = painter.caster.rows(back, area);
        found.shown = null;
        return found;
    }

    inline fn even(_: *const CastPainter) ?Premultiplied {
        return @splat(0);
    }

    inline fn colorAt(painter: *const CastPainter, local: Local) ?Premultiplied {
        const outside = 1 - painter.caster.outerCoverageAt(local);
        if (outside <= 0) return null;
        const covered = if (painter.blurred) |*blurred| blurred.alphaAt(local.point) else painter.sharp.outerCoverageAt(local);
        return painter.sharp.background * splat4(outside * covered) * painter.opacity;
    }

    inline fn wholeAt(_: *const CastPainter, _: Vec2) ?Premultiplied {
        return null;
    }
};

/// Paints a blurred shadow for `drawInPlane`.
const BlurPainter = struct {
    shadow: *const Shadow,
    opacity: Premultiplied,

    inline fn even(_: *const BlurPainter) ?Premultiplied {
        return null;
    }

    inline fn colorAt(painter: *const BlurPainter, local: Local) ?Premultiplied {
        return painter.wholeAt(local.point);
    }

    inline fn wholeAt(painter: *const BlurPainter, point: Vec2) ?Premultiplied {
        return painter.shadow.colorAt(point) * painter.opacity;
    }
};

/// The device pixels, as a box, that `rect` of a plane can reach through `map`,
/// grown by one for the smoothing, or null when it is wholly behind the viewer.
/// The rectangle is cut where w is small first, as `space.Bsp.addPlane` does.
fn reachOf(map: space.Homography, rect: Rect) ?Box {
    const corners = [4][3]f32{
        map.apply(rect.x, rect.y),
        map.apply(rect.x + rect.w, rect.y),
        map.apply(rect.x + rect.w, rect.y + rect.h),
        map.apply(rect.x, rect.y + rect.h),
    };
    const near = space.Bsp.near_w;
    var low: Vec2 = @splat(std.math.inf(f32));
    var high: Vec2 = @splat(-std.math.inf(f32));
    for (corners, 0..) |a, i| {
        const b = corners[(i + 1) % corners.len];
        if (a[2] > near) {
            const point: Vec2 = .{ a[0] / a[2], a[1] / a[2] };
            low = @min(low, point);
            high = @max(high, point);
        }
        if ((a[2] > near) != (b[2] > near)) {
            const t = (near - a[2]) / (b[2] - a[2]);
            const point: Vec2 = .{ (a[0] + (b[0] - a[0]) * t) / near, (a[1] + (b[1] - a[1]) * t) / near };
            low = @min(low, point);
            high = @max(high, point);
        }
    }
    if (!(high[0] >= low[0] and high[1] >= low[1])) return null;
    const box: Box = .{ .min = low, .max = high };
    return box.grown(1);
}

/// A point of a plane, and the Jacobian of the map from the screen to the
/// plane there: `jacobian[r][c]` is how far coordinate `r` of the plane
/// moves for a step of one device pixel along screen axis `c`.
const Local = struct {
    point: Vec2,
    jacobian: [2][2]f32,

    /// The length on screen, in device pixels, of a step of one along the
    /// plane's direction `direction`, inverted: a distance in the plane
    /// along it divided by this is a distance in device pixels.
    fn perPixel(local: Local, direction: Vec2) f32 {
        const j = local.jacobian;
        const x = j[0][0] * direction[0] + j[1][0] * direction[1];
        const y = j[0][1] * direction[0] + j[1][1] * direction[1];
        return @max(@sqrt(x * x + y * y), 1e-9);
    }
};

/// The point of a plane under the pixel center `center`, by `back`, the map
/// from the screen to the plane, or null where the plane runs behind the
/// viewer.
fn planeAt(back: space.Homography, center: Vec2) ?Local {
    const q = back.apply(center[0], center[1]);
    if (!(q[2] > 0)) return null;
    const i = back.h;
    const x = q[0] / q[2];
    const y = q[1] / q[2];
    return .{ .point = .{ x, y }, .jacobian = .{
        .{ (i[0][0] - x * i[2][0]) / q[2], (i[0][1] - x * i[2][1]) / q[2] },
        .{ (i[1][0] - y * i[2][0]) / q[2], (i[1][1] - y * i[2][1]) / q[2] },
    } };
}

/// The point that `planeAt` gives, where the plane is before the viewer.
fn pointAt(back: space.Homography, center: Vec2) Vec2 {
    const q = back.apply(center[0], center[1]);
    return .{ q[0] / q[2], q[1] / q[2] };
}

/// Whether `point` is inside every half-plane.
fn holds(half_planes: []const space.HalfPlane, point: Vec2) bool {
    for (half_planes) |half| {
        if (!half.holds(point[0], point[1])) return false;
    }
    return true;
}

/// A quad in the coordinates of its plane, which `colorAt` measures in the
/// plane and smooths over one device pixel on screen, as `coverage` in
/// `record.frag` does.
const Projected = struct {
    center: Vec2,
    half: Vec2,
    /// Top-left, top-right, bottom-right, bottom-left.
    radii: [4]f32,
    inner_center: Vec2,
    inner_half: Vec2,
    /// The radius of each corner of what the border surrounds.
    inner_radii: [4]f32,
    background: Premultiplied,
    /// The border's color.
    edge: Premultiplied,

    fn init(record: Record) Projected {
        const r = record.rect;
        const half: Vec2 = .{ r.w / 2, r.h / 2 };
        var radii: [4]f32 = undefined;
        var widths: [4]f32 = undefined;
        for (&radii, &widths, record.a, record.b) |*radius, *width, a, b| {
            radius.* = @as(f32, @floatFromInt(a)) / Record.fixed_steps;
            width.* = if (record.kind == .shadow) 0 else @as(f32, @floatFromInt(b)) / Record.fixed_steps;
        }
        radii = fitRadii(radii, r.w, r.h);
        const top, const right, const bottom, const left = widths;
        const center: Vec2 = .{ r.x + half[0], r.y + half[1] };
        var inner_radii: [4]f32 = undefined;
        // Each corner of what the border surrounds is rounded less by the
        // wider of the two borders that meet there.
        const meeting = [4][2]f32{ .{ left, top }, .{ right, top }, .{ right, bottom }, .{ left, bottom } };
        for (&inner_radii, radii, meeting) |*inner, radius, pair| inner.* = @max(radius - @max(pair[0], pair[1]), 0);
        return .{
            .center = center,
            .half = half,
            .radii = radii,
            .inner_center = .{ center[0] + (left - right) / 2, center[1] + (top - bottom) / 2 },
            .inner_half = .{ @max(half[0] - (left + right) / 2, 0), @max(half[1] - (top + bottom) / 2, 0) },
            .inner_radii = inner_radii,
            .background = premultiply(record.color),
            .edge = premultiply(record.border_color),
        };
    }

    /// The color the quad gives a pixel whose center is at `local`, with
    /// `background` in place of its own, the border over it, and the share
    /// of the pixel it covers in its alpha.
    fn colorAt(quad: Projected, local: Local, background: Premultiplied) Premultiplied {
        const outer, const inner = quad.coverageAt(local);
        return background * splat4(inner) + over(quad.edge, background) * splat4(outer - inner);
    }

    /// As `colorAt` over the quad's own background, with the border that
    /// `styled` gives `point`, which is `local` in its device pixels.
    fn styledColorAt(quad: Projected, local: Local, styled: Styled, point: Vec2) Premultiplied {
        const outer, const inner = quad.coverageAt(local);
        const band = outer - inner;
        if (band <= 0) return quad.background * splat4(outer);
        return quad.background * splat4(inner) + styled.borderAt(point) * splat4(band);
    }

    /// The share of the pixel over `local` that the quad covers, and the
    /// share that what its border surrounds covers.
    fn coverageAt(quad: Projected, local: Local) [2]f32 {
        const outer = quad.outerCoverageAt(local);
        return .{ outer, @min(outer, coverage(local, quad.inner_center, quad.inner_half, quad.inner_radii)) };
    }

    /// The share of the pixel over `local` that the quad covers.
    fn outerCoverageAt(quad: *const Projected, local: Local) f32 {
        return coverage(local, quad.center, quad.half, quad.radii);
    }

    /// The rows of the quad in `area`, where `back` takes a pixel to the plane.
    /// Those that it covers whole show its background alone.
    fn rows(quad: *const Projected, back: space.Homography, area: PixelIterator) PlaneRows {
        return .init(.around(quad.center, quad.half), quad.inside(), back, area);
    }

    /// A box inside what its border surrounds.
    fn inside(quad: *const Projected) Box {
        return Box.inArcs(quad.center, quad.half, quad.radii).intersect(.inArcs(quad.inner_center, quad.inner_half, quad.inner_radii));
    }

    /// The share of a pixel that a rectangle with rounded corners covers:
    /// the distance in device pixels over a band one pixel wide, and no more
    /// than a rectangle that thin on screen can cover, as `coverageLimit`
    /// in `record.vert` caps it.
    fn coverage(local: Local, center: Vec2, half: Vec2, radii: [4]f32) f32 {
        if (half[0] <= 0 or half[1] <= 0) return 0;
        const from = local.point - center;
        const sign: Vec2 = .{ if (from[0] < 0) -1 else 1, if (from[1] < 0) -1 else 1 };
        const radius = radii[if (from[1] < 0) (if (from[0] < 0) @as(usize, 0) else 1) else (if (from[0] < 0) @as(usize, 3) else 2)];
        const q = @abs(from) - half + @as(Vec2, @splat(radius));
        var distance: f32 = undefined;
        var direction: Vec2 = undefined;
        if (q[0] > 0 and q[1] > 0) {
            const len = length(q);
            distance = len - radius;
            direction = sign * q / @as(Vec2, @splat(len));
        } else if (q[0] > q[1]) {
            distance = q[0] - radius;
            direction = .{ sign[0], 0 };
        } else {
            distance = q[1] - radius;
            direction = .{ 0, sign[1] };
        }
        const on_screen = distance / local.perPixel(direction);
        const limit_x = std.math.clamp(2 * half[0] / local.perPixel(.{ 1, 0 }), 0, 1);
        const limit_y = std.math.clamp(2 * half[1] / local.perPixel(.{ 0, 1 }), 0, 1);
        return @min(std.math.clamp(0.5 - on_screen, 0, 1), limit_x * limit_y);
    }
};

/// Blends `quad` times `opacity` over `area`, the ends of each row apart from
/// the run between them that has one color.
fn drawQuad(renderer: *Renderer, quad: *const Quad, opacity: Premultiplied, area: PixelIterator) void {
    const columns = area.columns;
    var y = area.rows.start;
    while (y < area.rows.end) : (y += 1) {
        const row: PixelRange = .of(y, 1);
        const even = quad.evenRun(y, columns);
        for ([_]PixelRange{ .{ .start = columns.start, .end = even.start }, .{ .start = even.end, .end = columns.end } }) |uneven| {
            var it: PixelIterator = .init(uneven, row);
            while (it.next()) |pixel| renderer.blend(pixel, quad.colorAt(pixel.center) * opacity);
        }
        var it: PixelIterator = .init(even, row);
        const first = it.next() orelse continue;
        renderer.blendRun(y, even, quad.colorAt(first.center) * opacity);
    }
}

/// Blends `color` over the pixels `columns` of row `y`.
inline fn blendRun(renderer: *Renderer, y: i32, columns: PixelRange, color: Premultiplied) void {
    if (color[3] == 1 and renderer.cuts.items.len == 0 and renderer.open_groups.items.len == 0) return renderer.setRun(y, columns, color);
    renderer.blendSeveral(y, columns, color);
}

/// Gives the pixels `columns` of row `y` of the image the opaque `color`.
inline fn setRun(renderer: *Renderer, y: i32, columns: PixelRange, color: Premultiplied) void {
    const row = std.mem.bytesAsSlice([4]u8, renderer.image)[@as(usize, @intCast(y)) * renderer.size[0] ..];
    @memset(row[@intCast(columns.start)..@intCast(columns.end)], toBytes(color));
}

/// `blendRun` for a color that something shows through or a curve cuts, as many
/// pixels at once as a vector holds where no curve does.
noinline fn blendSeveral(renderer: *Renderer, y: i32, columns: PixelRange, color: Premultiplied) void {
    // The middle of a box that is all border has no color.
    if (@reduce(.And, color == splat4(0))) return;
    const uncut = renderer.uncutRun(y, columns);
    var x = uncut.start;
    if (color[3] == 1 and renderer.open_groups.items.len == 0) {
        renderer.setRun(y, uncut, color);
        x = uncut.end;
    }
    const colors = std.simd.repeat(4 * lanes_len, color);
    while (uncut.end - x >= lanes_len) : (x += lanes_len) renderer.blendColors(x, y, colors);
    for ([_]PixelRange{ .{ .start = columns.start, .end = uncut.start }, .{ .start = x, .end = columns.end } }) |rest| {
        var it: PixelIterator = .init(rest, .of(y, 1));
        while (it.next()) |pixel| renderer.blend(pixel, color);
    }
}

/// Draws the pixels of `area` that are inside `shape`, a `FilledQuad` or a
/// `FilledSpan`. Where no curve cuts, it measures only those near its edges.
inline fn drawFilled(renderer: *Renderer, shape: anytype, opacity: Premultiplied, area: PixelIterator) void {
    const columns = area.columns;
    if (columns.end - columns.start < lanes_len or renderer.cuts.items.len != 0) {
        // No row has room for a vector, or each pixel has a share of its own.
        var it = area;
        while (it.next()) |pixel| renderer.blend(pixel, shape.colorAt(pixel.center) * opacity);
        return;
    }
    var y = area.rows.start;
    while (y < area.rows.end) : (y += 1) {
        const whole = shape.wholeRun(y, columns);
        for ([_]PixelRange{ .{ .start = columns.start, .end = whole.start }, .{ .start = whole.end, .end = columns.end } }) |edge| {
            var it: PixelIterator = .init(edge, .of(y, 1));
            while (it.next()) |pixel| renderer.blend(pixel, shape.colorAt(pixel.center) * opacity);
        }
        renderer.blendGradient(&shape.gradient, opacity, whole, y);
    }
}

/// Draws the pixels of `area` that `shade`, a `Shadow`, a `CutShadow` or an
/// `InsetShadow`, colors by the alphas of its blur, `blurred`.
inline fn drawShade(renderer: *Renderer, shade: anytype, blurred: *const Shadow, opacity: Premultiplied, area: PixelIterator) void {
    var rows: ShadowRows = .{ .shadow = blurred, .columns = .of(area.columns.start, 0) };
    var buffer: [ShadowRows.most]f32 = undefined;
    while (rows.columns.end < area.columns.end) {
        const start = rows.columns.end;
        rows.setColumns(.{ .start = start, .end = @min(start + ShadowRows.most, area.columns.end) });
        var y = area.rows.start;
        while (y < area.rows.end) : (y += 1) {
            const clear = shade.clearRun(y, rows.columns);
            for ([_]PixelRange{ .{ .start = start, .end = clear.start }, .{ .start = clear.end, .end = rows.columns.end } }) |side| {
                if (side.start == side.end) continue;
                const alphas = buffer[0..@intCast(side.end - side.start)];
                rows.fill(y, side, alphas);
                shade.cutRow(y, side, alphas);
                renderer.blendAlphas(side.start, y, shade.color, alphas, opacity);
            }
        }
    }
}

/// Blends `color` scaled by each of `alphas` over the pixels of row `y` from
/// `x` on, as many at once as a vector holds where no curve cuts.
inline fn blendAlphas(renderer: *Renderer, x: i32, y: i32, color: Premultiplied, alphas: []const f32, opacity: Premultiplied) void {
    var start: usize = 0;
    if (renderer.cuts.items.len == 0) while (alphas.len - start >= lanes_len) : (start += lanes_len) {
        const colors = std.simd.repeat(4 * lanes_len, color) * perChannel(lanes_len, alphas[start..][0..lanes_len].*);
        renderer.blendColors(x + @as(i32, @intCast(start)), y, colors * std.simd.repeat(4 * lanes_len, opacity));
    };
    var it: PixelIterator = .init(.of(x + @as(i32, @intCast(start)), @intCast(alphas.len - start)), .of(y, 1));
    for (alphas[start..]) |alpha| renderer.blend(it.next().?, color * splat4(alpha) * opacity);
}

/// Blends the colors that `gradient`, a `Gradient` or a `RampFill`, gives the
/// pixels `columns` of row `y`, which no curve cuts, as many at once as a
/// vector holds.
inline fn blendGradient(renderer: *Renderer, gradient: anytype, opacity: Premultiplied, columns: PixelRange, y: i32) void {
    const down: Lanes = @splat(@as(f32, @floatFromInt(y)) + 0.5);
    var x = columns.start;
    while (columns.end - x >= lanes_len) : (x += lanes_len) {
        const across: Lanes = @floatFromInt(@as(@Vector(lanes_len, i32), @splat(x)) + std.simd.iota(i32, lanes_len));
        const colors = gradient.colorsAt(lanes_len, across + @as(Lanes, @splat(0.5)), down) orelse continue;
        renderer.blendColors(x, y, colors * std.simd.repeat(4 * lanes_len, opacity));
    }
    var it: PixelIterator = .init(.{ .start = x, .end = columns.end }, .of(y, 1));
    while (it.next()) |pixel| renderer.blend(pixel, gradient.colorAt(pixel.center) * opacity);
}

/// `blend` for `lanes_len` pixels of row `y` from `x` on, which no curve cuts.
inline fn blendColors(renderer: *Renderer, x: i32, y: i32, colors: Colors(lanes_len)) void {
    const uncovered = @as(Colors(lanes_len), @splat(1)) - alphasOf(lanes_len, colors);
    if (renderer.canvas()) |layer| {
        const at = @as(usize, @intCast(y - layer.y)) * layer.width + @as(usize, @intCast(x - layer.x));
        const shown = layer.pixels[at..][0..lanes_len];
        const below: Colors(lanes_len) = @bitCast(shown.*);
        shown.* = @bitCast(colors + below * uncovered);
        return;
    }
    const at = (@as(usize, @intCast(y)) * renderer.size[0] + @as(usize, @intCast(x))) * 4;
    const bytes = renderer.image[at..][0 .. 4 * lanes_len];
    // Nothing shows through opaque colors, whatever is under them.
    const over_below = if (@reduce(.And, uncovered == @as(Colors(lanes_len), @splat(0)))) colors else colors + bytesToUnits(4 * lanes_len, bytes.*) * uncovered;
    bytes.* = unitsToBytes(4 * lanes_len, over_below);
}

/// Blends a color over one pixel of the image, source over destination.
/// Where a rounded clip cuts, the color is first scaled by the share of the
/// pixel its curves let through.
fn blend(renderer: *Renderer, pixel: PixelIterator.Pixel, color: Premultiplied) void {
    const cut = if (renderer.cuts.items.len != 0) color * splat4(renderer.cutCoverage(pixel)) else color;
    if (renderer.open_groups.items.len != 0) {
        @branchHint(.unlikely);
        renderer.storeAtCanvas(pixel, over(cut, renderer.pixelAtCanvas(pixel)));
        return;
    }
    const bytes = renderer.image[renderer.byteOf(pixel)..][0..4];
    bytes.* = toBytes(over(cut, unit(bytes.*)));
}

/// Makes `cuts` hold the chain of curves that ends in `curve`, an index
/// into the scene's curves or `Curve.none`, unless it holds it already.
/// Within an open group the chain stops at the curve that cuts the group's
/// texture when it closes, so that no curve cuts what the group draws twice.
fn cutBy(renderer: *Renderer, scene: *const Scene, curve: u32) Allocator.Error!void {
    const groups = renderer.open_groups.items;
    const stop = if (groups.len != 0) groups[groups.len - 1].curve else Curve.none;
    if (curve == renderer.cut_curve and stop == renderer.cut_stop) return;
    renderer.cut_curve = curve;
    renderer.cut_stop = stop;
    renderer.cuts.clearRetainingCapacity();
    renderer.cut_rows_len = 0;
    var at = curve;
    while (at != stop and at != Curve.none) : (at = scene.curves.items[at].parent) {
        var shape: ClipCurve = .init(scene, scene.curves.items[at]);
        if (shape.traced) |*traced| if (traced.shape.outline != null) {
            traced.rows = renderer.cut_rows_len;
            renderer.cut_rows_len += 1;
        };
        try renderer.cuts.append(renderer.gpa, shape);
    }
}

/// Gives each outline of `cuts` its rows, unless it has them. A pixel asks an
/// outline by its rows alone.
fn setCutRows(renderer: *Renderer) Allocator.Error!void {
    if (renderer.cut_rows_len == 0) return;
    const missing = renderer.cut_rows_len -| renderer.cut_rows.items.len;
    try renderer.cut_rows.appendNTimes(renderer.gpa, .{}, missing);
    for (renderer.cuts.items) |*shape| {
        const traced = if (shape.traced) |*traced| traced else continue;
        const index = traced.rows orelse continue;
        if (traced.has_rows) continue;
        const edge = &traced.shape;
        try renderer.cut_rows.items[index].set(renderer.gpa, &edge.outline.?, traced.points, .{ edge.rect.x, edge.rect.y }, traced.scale);
        traced.has_rows = true;
    }
}

/// The share of `pixel` that every curve of `cuts` lets through, which is
/// all of it where none cuts.
fn cutCoverage(renderer: *const Renderer, pixel: PixelIterator.Pixel) f32 {
    var share: f32 = 1;
    for (renderer.cuts.items) |*shape| share *= renderer.coverageBy(shape, pixel);
    return share;
}

/// The pixels of row `y` among `columns` that every curve of `cuts` surely lets
/// through whole.
fn uncutRun(renderer: *const Renderer, y: i32, columns: PixelRange) PixelRange {
    var run = columns;
    for (renderer.cuts.items) |*shape| run = shape.wholeRun(y, run);
    return run;
}

/// The share of `pixel` that `shape`, one of `cuts`, lets through.
fn coverageBy(renderer: *const Renderer, shape: *const ClipCurve, pixel: PixelIterator.Pixel) f32 {
    const rows = renderer.rowsOf(shape) orelse return shape.coverage(pixel.center);
    const share = rows.coverage(pixel.x, pixel.y);
    return if (shape.traced.?.is_outside) 1 - share else share;
}

/// The rows of `shape`, one of `cuts`, or null for one that is no outline.
fn rowsOf(renderer: *const Renderer, shape: *const ClipCurve) ?*Outline.Rows {
    const traced = if (shape.traced) |*traced| traced else return null;
    const index = traced.rows orelse return null;
    assert(traced.has_rows);
    return &renderer.cut_rows.items[index];
}

/// What a pixel that held `below` holds once `color` replaced it, where
/// the curves of `cuts` let only a share of `color` through.
fn cutAt(renderer: *const Renderer, pixel: PixelIterator.Pixel, below: effects.Color, color: effects.Color) effects.Color {
    if (renderer.cuts.items.len == 0) return color;
    return below + (color - below) * splat4(renderer.cutCoverage(pixel));
}

/// The curve of a rounded clip in device pixels: the padding edge of its
/// element, which is what the border of the element's quad surrounds, so
/// the clip cuts by the curve the quad's inner edge is drawn with.
const ClipCurve = struct {
    /// The padding box.
    inner: Quad.Rectangle,
    /// The radii across and down of each corner of the padding box.
    corners: [4]Vec2,
    /// The traced edge that cuts in place of the padding edge, or null.
    traced: ?Traced = null,

    const Traced = struct {
        shape: contour.Shape,
        points: []const [2]f32,
        scale: f32,
        is_outside: bool,
        /// Which of `cut_rows` are the outline's, and whether they are set.
        rows: ?u32 = null,
        has_rows: bool = false,

        /// As `ClipCurve.coverage`: what is inside the edge, whose straight
        /// sides the records of the run end at, or all that is outside it.
        fn coverage(edge: Traced, point: Vec2) f32 {
            const share = edge.shape.coverage(edge.points, point / @as(Vec2, @splat(edge.scale)), edge.scale, edge.is_outside);
            return if (edge.is_outside) 1 - share else share;
        }
    };

    fn init(scene: *const Scene, curve: Curve) ClipCurve {
        const scale = scene.scale;
        if (curve.traced != Curve.none) {
            const traces = &scene.contours.items[curve.traced];
            var shape = traces.shapes.items[curve.edge];
            shape.rect = curve.rect;
            return .{ .inner = undefined, .corners = undefined, .traced = .{ .shape = shape, .points = traces.points.items, .scale = scale, .is_outside = curve.is_outside != 0 } };
        }
        const quad: Quad = .init(curve.quad(), .init(curve.rect, .{}, scale), scale);
        return .{ .inner = quad.inner, .corners = quad.inner_corners.radii };
    }

    /// The share of the pixel centered on `point` that the curve lets
    /// through. Near a corner it is the share the quad's inner edge covers
    /// there. Elsewhere it is all of the pixel, since the clip's rectangle
    /// cuts there as a scissor does, and a share would cut it twice.
    fn coverage(shape: ClipCurve, point: Vec2) f32 {
        if (shape.traced) |edge| return edge.coverage(point);
        const from_center = point - shape.inner.center;
        var distance = -std.math.inf(f32);
        for (nearCorners(from_center)) |corner| {
            const radii = shape.corners[corner];
            const from_arc_center = cornerSign(corner) * from_center - shape.inner.half_size + radii;
            if (!(@reduce(.Min, radii) > 0 and @reduce(.Min, from_arc_center) > 0)) continue;
            distance = @max(distance, ellipseDistance(from_arc_center, radii));
        }
        return std.math.clamp(0.5 - distance, 0, 1);
    }

    /// The pixels of row `y` among `columns` that are beside the box of every
    /// corner's curve, so that `coverage` is one. None where an edge is traced.
    fn wholeRun(shape: *const ClipCurve, y: i32, columns: PixelRange) PixelRange {
        if (shape.traced != null) return .of(columns.start, 0);
        const down = @as(f32, @floatFromInt(y)) + 0.5;
        var run = columns;
        for (shape.corners, 0..) |radii, corner| {
            if (!(@reduce(.Min, radii) > 0 and shape.pastArcCenter(1, corner, down) > 0)) continue;
            const across = cornerSign(corner)[0];
            const arc_center = shape.inner.center[0] + across * (shape.inner.half_size[0] - radii[0]);
            run = if (across < 0) .covered(arc_center, std.math.inf(f32), run) else .covered(-std.math.inf(f32), arc_center, run);
            // The curve's box is at one end, so that end tells of all of it.
            while (run.start < run.end and shape.pastArcCenter(0, corner, @as(f32, @floatFromInt(run.start)) + 0.5) > 0) run.start += 1;
            while (run.start < run.end and shape.pastArcCenter(0, corner, @as(f32, @floatFromInt(run.end)) - 0.5) > 0) run.end -= 1;
        }
        return run;
    }

    /// The first row past `y`, or `end`, that may be beside the curves of other
    /// corners than `y` is. Not for a traced edge.
    fn untilOf(shape: *const ClipCurve, y: i32, end: i32) i32 {
        var until = end;
        for (shape.corners, 0..) |radii, corner| {
            if (!(@reduce(.Min, radii) > 0)) continue;
            const is_past = shape.pastArcCenter(1, corner, @as(f32, @floatFromInt(y)) + 0.5) > 0;
            const down = cornerSign(corner)[1];
            // Every row further down is on the same side of the arc's center.
            if (is_past == (down > 0)) continue;
            const arc_center = shape.inner.center[1] + down * (shape.inner.half_size[1] - radii[1]);
            until = @max(y + 1, PixelRange.covered(-std.math.inf(f32), arc_center, .{ .start = y, .end = until }).end);
            while (until > y + 1 and (shape.pastArcCenter(1, corner, @as(f32, @floatFromInt(until)) - 0.5) > 0) != is_past) until -= 1;
        }
        return until;
    }

    /// How far `at` is past the center of the arc of `corner`, toward the
    /// corner along `axis`.
    fn pastArcCenter(shape: *const ClipCurve, comptime axis: usize, corner: usize, at: f32) f32 {
        return cornerSign(corner)[axis] * (at - shape.inner.center[axis]) - shape.inner.half_size[axis] + shape.corners[corner][axis];
    }
};

/// The pixels of the image whose centers are inside `box`, and that `clip`
/// lets through. Inside an open group, only those of its texture.
fn pixelsInside(renderer: *const Renderer, box: Box, clip: Box) PixelIterator {
    const within = renderer.canvasExtent();
    const across: PixelRange = .of(within.x, within.w);
    const down: PixelRange = .of(within.y, within.h);
    const columns = PixelRange.covered(box.min[0], box.max[0], across).intersect(.scissored(clip.min[0], clip.max[0], across));
    const rows = PixelRange.covered(box.min[1], box.max[1], down).intersect(.scissored(clip.min[1], clip.max[1], down));
    return .init(columns, rows);
}

const Vec2 = @Vector(2, f32);
const zero2: Vec2 = @splat(0);

/// A rectangle in device pixels, as the positions of its edges.
const Box = struct {
    min: Vec2,
    max: Vec2,

    /// `rect` and `offset` are in logical pixels.
    fn init(rect: Rect, offset: Point, scale: f32) Box {
        const min: Vec2 = .{ (rect.x + offset.x) * scale, (rect.y + offset.y) * scale };
        const extent: Vec2 = .{ rect.w * scale, rect.h * scale };
        return .{ .min = min, .max = min + extent };
    }

    /// The box with every edge moved outward by `distance`.
    fn grown(box: Box, distance: f32) Box {
        const outward: Vec2 = @splat(distance);
        return .{ .min = box.min - outward, .max = box.max + outward };
    }

    /// The box that reaches `half` from `center` to each side.
    fn around(center: Vec2, half: Vec2) Box {
        return .{ .min = center - half, .max = center + half };
    }

    /// A box inside the one that reaches `half` from `center` and is rounded by
    /// `radii`: far enough in that its corners lie on the widest of the arcs.
    fn inArcs(center: Vec2, half: Vec2, radii: [4]f32) Box {
        // The middle of an arc is this share of the radius from each of the two
        // sides that meet there.
        const share = 1 - std.math.sqrt1_2;
        return Box.around(center, half).grown(-share * @max(radii[0], radii[1], radii[2], radii[3]));
    }

    fn intersect(a: Box, b: Box) Box {
        return .{ .min = @max(a.min, b.min), .max = @min(a.max, b.max) };
    }
};

/// A run of pixels along one axis.
const PixelRange = struct {
    start: i32,
    end: i32,

    /// The `len` pixels from `start` on.
    fn of(start: i32, len: u32) PixelRange {
        return .{ .start = start, .end = start + @as(i32, @intCast(len)) };
    }

    /// The pixels of `within` whose centers are at or past `low` and before
    /// `high`. A GPU fills a rectangle by this rule.
    fn covered(low: f32, high: f32, within: PixelRange) PixelRange {
        // Pixel `i` has its center at `i + 0.5`.
        return .between(@ceil(low - 0.5), @ceil(high - 0.5), within);
    }

    /// The pixels of `within` between `low` and `high`, once each has moved
    /// to the nearest boundary between two pixels. A scissor rectangle holds
    /// whole pixels, so a clip becomes one this way.
    fn scissored(low: f32, high: f32, within: PixelRange) PixelRange {
        return .between(@round(low), @round(high), within);
    }

    /// The pixels of `within` from `start` up to `end`.
    fn between(start: f32, end: f32, within: PixelRange) PixelRange {
        const least: f32 = @floatFromInt(within.start);
        const last: f32 = @floatFromInt(within.end);
        const first_pixel: i32 = @trunc(std.math.clamp(start, least, last));
        const end_pixel: i32 = @trunc(std.math.clamp(end, least, last));
        return .{ .start = first_pixel, .end = @max(first_pixel, end_pixel) };
    }

    /// The pixels that are in both ranges.
    fn intersect(a: PixelRange, b: PixelRange) PixelRange {
        const start = @max(a.start, b.start);
        return .{ .start = start, .end = @max(start, @min(a.end, b.end)) };
    }
};

/// Walks the pixels of a block, row by row.
const PixelIterator = struct {
    columns: PixelRange,
    rows: PixelRange,
    x: i32,
    y: i32,

    const Pixel = struct {
        x: i32,
        y: i32,
        /// The middle of the pixel, in device pixels.
        center: Vec2,
    };

    fn init(columns: PixelRange, rows: PixelRange) PixelIterator {
        return .{ .columns = columns, .rows = rows, .x = columns.start, .y = rows.start };
    }

    fn isEmpty(it: *const PixelIterator) bool {
        return it.columns.start == it.columns.end or it.rows.start == it.rows.end;
    }

    /// The block in logical pixels, whose edges land on the boundaries of its
    /// pixels again.
    fn rect(it: *const PixelIterator, scale: f32) Rect {
        const x: f32 = @floatFromInt(it.columns.start);
        const y: f32 = @floatFromInt(it.rows.start);
        const across: f32 = @floatFromInt(it.columns.end - it.columns.start);
        const down: f32 = @floatFromInt(it.rows.end - it.rows.start);
        return .{ .x = x / scale, .y = y / scale, .w = across / scale, .h = down / scale };
    }

    fn next(it: *PixelIterator) ?Pixel {
        if (it.columns.start == it.columns.end) return null;
        if (it.y >= it.rows.end) return null;
        const pixel: Pixel = .{
            .x = it.x,
            .y = it.y,
            .center = .{ @as(f32, @floatFromInt(it.x)) + 0.5, @as(f32, @floatFromInt(it.y)) + 0.5 },
        };
        it.x += 1;
        if (it.x == it.columns.end) {
            it.x = it.columns.start;
            it.y += 1;
        }
        return pixel;
    }
};

/// Walks the pixels of a block but for those whose centers are in a hole in
/// it: the rows above the hole and under it, then what is beside it.
const Ring = struct {
    sides: [4]PixelIterator,
    side: usize = 0,

    fn init(area: PixelIterator, hole: Box) Ring {
        const columns: PixelRange = .covered(hole.min[0], hole.max[0], area.columns);
        const rows: PixelRange = .covered(hole.min[1], hole.max[1], area.rows);
        return .{ .sides = .{
            .init(area.columns, .{ .start = area.rows.start, .end = rows.start }),
            .init(area.columns, .{ .start = rows.end, .end = area.rows.end }),
            .init(.{ .start = area.columns.start, .end = columns.start }, rows),
            .init(.{ .start = columns.end, .end = area.columns.end }, rows),
        } };
    }

    fn next(ring: *Ring) ?PixelIterator.Pixel {
        while (ring.side < ring.sides.len) : (ring.side += 1) {
            if (ring.sides[ring.side].next()) |pixel| return pixel;
        }
        return null;
    }
};

/// What the coverage of a glyph becomes by the luminance of its color: Skia's
/// correcting table (`SkTMaskGamma_build_correcting_lut`) with its defaults,
/// the sRGB curve and a contrast of one half. Blended in sRGB over the ground
/// the table guesses, the text's luminance turned over, it gives the pixel
/// linear light would, so text is as heavy dark on light as light on dark.
/// Every other record blends in sRGB. `record.frag` corrects the same way.
const Correction = struct {
    /// The luminance of the text and of the ground the table guesses, as
    /// sRGB encodes them and in linear light.
    text: f32,
    ground: f32,
    linear_text: f32,
    linear_ground: f32,

    /// Skia's `SK_GAMMA_CONTRAST`, which falls to nothing for white text.
    const contrast = 0.5;

    /// The correction a glyph record asks for with
    /// `Record.corrected_flag`, or null for one that asks for none.
    fn of(record: Record) ?Correction {
        if (record.padding & Record.corrected_flag == 0) return null;
        const linear_text = relativeLuminance(record.color);
        const text = encodeSrgb(linear_text);
        const ground = 1 - text;
        return .{ .text = text, .ground = ground, .linear_text = linear_text, .linear_ground = decodeSrgb(ground) };
    }

    fn apply(correction: ?Correction, coverage: f32) f32 {
        const by = correction orelse return coverage;
        const boosted = coverage + (1 - coverage) * contrast * by.linear_ground * coverage;
        // Text nearly as bright as its ground has nothing more to correct,
        // and the division would lose its precision.
        if (@abs(by.text - by.ground) < 1.0 / 256.0) return boosted;
        const linear = by.linear_text * boosted + by.linear_ground * (1 - boosted);
        return (encodeSrgb(linear) - by.ground) / (by.text - by.ground);
    }
};

/// The sRGB transfer function, from an encoded channel to linear light.
fn decodeSrgb(encoded: f32) f32 {
    if (encoded <= 0.04045) return encoded / 12.92;
    return std.math.pow(f32, (encoded + 0.055) / 1.055, 2.4);
}

/// The sRGB transfer function, from linear light to an encoded channel.
fn encodeSrgb(linear: f32) f32 {
    if (linear <= 0.0031308) return linear * 12.92;
    return 1.055 * std.math.pow(f32, linear, 1.0 / 2.4) - 0.055;
}

/// Where a glyph or an image takes its texels from.
const Source = struct {
    /// The record's rectangle in device pixels.
    box: Box,
    /// The top-left corner of the source in its atlas page, in texels.
    origin: Vec2,
    /// The number of texels across and down.
    size: Vec2,
    /// The centers of the source's first and last texels, where a lookup
    /// stops so that it mixes in none of the texels around the source.
    first: Vec2,
    last: Vec2,
    /// Whether a lookup takes the texel it falls in alone, as
    /// `Record.nearest_flag` asks.
    is_nearest: bool,

    /// Null when the record names no texels.
    fn init(record: Record, box: Box) ?Source {
        if (record.a[2] == 0 or record.a[3] == 0) return null;
        const origin: Vec2 = .{ record.a[0], record.a[1] };
        const size: Vec2 = .{ record.a[2], record.a[3] };
        const inset = @min(size / @as(Vec2, @splat(2)), @as(Vec2, @splat(0.5)));
        return .{
            .box = box,
            .origin = origin,
            .size = size,
            .first = origin + inset,
            .last = origin + size - inset,
            .is_nearest = record.isNearest(),
        };
    }

    /// The position in the atlas page that lies under `point`, in texels.
    /// The rectangle maps onto its source evenly, and a position past the
    /// center of an outermost texel stays on that center. A nearest source
    /// moves it to the center of the texel it falls in, the earlier one of two
    /// it falls between, where a mix of the four nearest is that texel alone.
    fn positionUnder(source: Source, point: Vec2) Vec2 {
        const along = (point - source.box.min) / (source.box.max - source.box.min);
        const under = std.math.clamp(source.origin + along * source.size, source.first, source.last);
        if (!source.is_nearest) return under;
        return @floor(under - @as(Vec2, @splat(Record.nearest_bias))) + @as(Vec2, @splat(0.5));
    }
};

/// A quad in device pixels.
const Quad = struct {
    outer: Rectangle,
    /// What the border surrounds: the quad moved in by the width of each
    /// side.
    inner: Rectangle,
    /// Top-left, top-right, bottom-right, bottom-left.
    radii: [4]f32,
    /// The corners of `outer`, which `radii` rounds, and those of `inner`.
    outer_corners: Corners,
    inner_corners: Corners,
    /// Top, right, bottom, left.
    border_widths: [4]f32,
    background: Premultiplied,
    /// The border's color.
    edge: Premultiplied,
    /// The border over the background.
    band: Premultiplied,

    /// A rectangle as its center and half its size.
    const Rectangle = struct {
        center: Vec2,
        half_size: Vec2,
        /// The most of one pixel the rectangle can cover. Under one when
        /// the rectangle is thinner than a pixel.
        limit: f32,

        fn init(center: Vec2, half_size: Vec2) Rectangle {
            const span = spanOf(half_size);
            return .{ .center = center, .half_size = half_size, .limit = span[0] * span[1] };
        }

        /// The share of a pixel that the rectangle, with rounded corners,
        /// covers near one of its corners. `from_corner` is the vector from
        /// that corner to the pixel's center, positive on each axis where
        /// the center is past the edge, and `corner_radii` are the two radii
        /// of the ellipse that rounds the corner.
        fn coverage(rectangle: Rectangle, from_corner: Vec2, corner_radii: Vec2) f32 {
            const from_arc_center = from_corner + corner_radii;
            if (@reduce(.Min, corner_radii) > 0 and @reduce(.Min, from_arc_center) > 0) {
                const distance = @max(ellipseDistance(from_arc_center, corner_radii), @reduce(.Max, from_corner));
                return std.math.clamp(0.5 - distance, 0, rectangle.limit);
            }
            // Away from an arc the shape is a rectangle, and the share of a
            // pixel it covers is its share along one axis times its share
            // along the other. That holds where two edges cross the pixel as
            // well as where one does, and where both edges of one axis do.
            const along = std.math.clamp(@as(Vec2, @splat(0.5)) - from_corner, zero2, spanOf(rectangle.half_size));
            return along[0] * along[1];
        }

        /// The share of the pixel `from_center` from the rectangle's center that it
        /// covers. Each corner of `nearCorners` whose curve's box holds the pixel
        /// cuts it, the deepest cut counting, so a corner rounder than half a side
        /// keeps its curve.
        fn coverageNear(rectangle: Rectangle, from_center: Vec2, corners: *const Corners) f32 {
            if (rectangle.isWithin(from_center, corners)) return rectangle.limit;
            const edges = @abs(from_center) - rectangle.half_size;
            var distance = @reduce(.Max, edges);
            var is_curved = false;
            for (nearCorners(from_center)) |corner| {
                const radii = corners.radii[corner];
                const from_arc_center = cornerSign(corner) * from_center - rectangle.half_size + radii;
                if (!(@reduce(.Min, radii) > 0 and @reduce(.Min, from_arc_center) > 0)) continue;
                distance = @max(distance, ellipseDistance(from_arc_center, radii));
                is_curved = true;
            }
            if (is_curved) return std.math.clamp(0.5 - distance, 0, rectangle.limit);
            const along = std.math.clamp(@as(Vec2, @splat(0.5)) - edges, zero2, spanOf(rectangle.half_size));
            return along[0] * along[1];
        }

        /// Whether the pixel is so far from every side, and from the box of
        /// every curve along one axis, that the rectangle covers as much of it as
        /// of any.
        fn isWithin(rectangle: Rectangle, from_center: Vec2, corners: *const Corners) bool {
            const edges = @abs(from_center) - rectangle.half_size;
            return @reduce(.Max, edges) <= -1 and @reduce(.Min, edges + corners.longest) <= -1;
        }

        /// The least and the greatest `x` of a pixel's center that `isWithin`
        /// holds for with its center at `y`, but for the rounding.
        fn within(rectangle: Rectangle, y: f32, corners: *const Corners) [2]f32 {
            const past = @abs(y - rectangle.center[1]) - rectangle.half_size[1];
            if (past > -1) return .{ std.math.inf(f32), -std.math.inf(f32) };
            const inset = if (past + corners.longest[1] <= -1) 1 else 1 + corners.longest[0];
            return .{ rectangle.center[0] - rectangle.half_size[0] + inset, rectangle.center[0] + rectangle.half_size[0] - inset };
        }

        /// The signed distance from the pixel's center to the edge of the
        /// rectangle with rounded corners, negative inside, from the same
        /// terms as `coverage`.
        fn signedDistance(rectangle: Rectangle, from_corner: Vec2, corner_radii: Vec2) f32 {
            _ = rectangle;
            const from_arc_center = from_corner + corner_radii;
            if (@reduce(.Min, corner_radii) > 0 and @reduce(.Min, from_arc_center) > 0) {
                return @max(ellipseDistance(from_arc_center, corner_radii), @reduce(.Max, from_corner));
            }
            return @reduce(.Max, from_corner);
        }
    };

    /// The radii of a rectangle's corners across and down: top-left,
    /// top-right, bottom-right, bottom-left.
    const Corners = struct {
        radii: [4]Vec2,
        /// The longest of `radii` across, and the longest down.
        longest: Vec2,

        fn init(radii: [4]Vec2) Corners {
            return .{ .radii = radii, .longest = @max(radii[0], radii[1], radii[2], radii[3]) };
        }

        /// Corners as wide as they are tall.
        fn even(radii: [4]f32) Corners {
            return .init(.{ @splat(radii[0]), @splat(radii[1]), @splat(radii[2]), @splat(radii[3]) });
        }
    };

    fn init(record: Record, box: Box, scale: f32) Quad {
        const half_size = (box.max - box.min) / @as(Vec2, @splat(2));
        const center = box.min + half_size;
        var radii: [4]f32 = undefined;
        var border_widths: [4]f32 = undefined;
        for (&radii, &border_widths, record.a, record.b) |*radius, *border_width, a, b| {
            radius.* = @as(f32, a) / Record.fixed_steps * scale;
            border_width.* = @as(f32, b) / Record.fixed_steps * scale;
        }
        // Radii that overlap along a side shrink together.
        radii = fitRadii(radii, 2 * half_size[0], 2 * half_size[1]);
        const top, const right, const bottom, const left = border_widths;
        const inner_center = center + @as(Vec2, .{ left - right, top - bottom }) / @as(Vec2, @splat(2));
        const inner_half_size = half_size - @as(Vec2, .{ left + right, top + bottom }) / @as(Vec2, @splat(2));
        const background = premultiply(record.color);
        return .{
            .outer = .init(center, half_size),
            .inner = .init(inner_center, inner_half_size),
            .radii = radii,
            .outer_corners = .even(radii),
            .inner_corners = innerCorners(radii, border_widths, inner_half_size),
            .border_widths = border_widths,
            .background = background,
            .edge = premultiply(record.border_color),
            .band = over(premultiply(record.border_color), background),
        };
    }

    /// The color the quad gives the pixel centered on `point`, with the
    /// share of the pixel that the quad covers in its alpha.
    fn colorAt(quad: Quad, point: Vec2) Premultiplied {
        const outer, const inner = quad.coverageAt(point);
        return quad.background * splat4(inner) + quad.band * splat4(outer - inner);
    }

    /// As `colorAt`, with `background` in place of the quad's own, and the
    /// border drawn over it.
    fn colorOver(quad: Quad, point: Vec2, background: Premultiplied) Premultiplied {
        const outer, const inner = quad.coverageAt(point);
        const band = over(quad.edge, background);
        return background * splat4(inner) + band * splat4(outer - inner);
    }

    /// A box whose pixels the quad covers whole, clear of its edges and of its
    /// corners' curves.
    fn hole(quad: *const Quad) Box {
        const inset: Vec2 = quad.outer_corners.longest + @as(Vec2, @splat(1));
        return .{ .min = quad.outer.center - quad.outer.half_size + inset, .max = quad.outer.center + quad.outer.half_size - inset };
    }

    /// The share of the pixel centered on `point` that the quad covers, and
    /// the share that what its border surrounds covers.
    fn coverageAt(quad: Quad, point: Vec2) [2]f32 {
        const outer = quad.outer.coverageNear(point - quad.outer.center, &quad.outer_corners);
        const inner = @min(outer, quad.inner.coverageNear(point - quad.inner.center, &quad.inner_corners));
        return .{ outer, inner };
    }

    /// The pixels of row `y` among `columns` that `colorAt` gives one color,
    /// since they are within both rectangles.
    fn evenRun(quad: *const Quad, y: i32, columns: PixelRange) PixelRange {
        const down = @as(f32, @floatFromInt(y)) + 0.5;
        const outer = quad.outer.within(down, &quad.outer_corners);
        const inner = quad.inner.within(down, &quad.inner_corners);
        var run: PixelRange = .covered(@max(outer[0], inner[0]), @min(outer[1], inner[1]), columns);
        // The pixels that both hold are a run, so its ends tell of all of it.
        while (run.start < run.end and !quad.isEven(run.start, down)) run.start += 1;
        while (run.start < run.end and !quad.isEven(run.end - 1, down)) run.end -= 1;
        return run;
    }

    fn isEven(quad: *const Quad, x: i32, down: f32) bool {
        const point: Vec2 = .{ @as(f32, @floatFromInt(x)) + 0.5, down };
        return quad.outer.isWithin(point - quad.outer.center, &quad.outer_corners) and
            quad.inner.isWithin(point - quad.inner.center, &quad.inner_corners);
    }

    /// The corners of what the border surrounds, `half_size` in half: the
    /// outer radius less the two widths that meet there, which scale together
    /// where they overlap along a side of it, as WebKit's
    /// `RoundedRect::adjustRadii` scales them.
    fn innerCorners(radii: [4]f32, border_widths: [4]f32, half_size: Vec2) Corners {
        const top, const right, const bottom, const left = border_widths;
        const meeting = [4]Vec2{ .{ left, top }, .{ right, top }, .{ right, bottom }, .{ left, bottom } };
        var inner_radii: [4]Vec2 = undefined;
        for (&inner_radii, radii, meeting) |*corner, radius, widths| corner.* = @max(@as(Vec2, @splat(radius)) - widths, zero2);
        return .init(fitEllipses(inner_radii, half_size * @as(Vec2, @splat(2))));
    }

    /// The radius of the corner in the quarter that `from_center` points
    /// into.
    fn cornerRadius(quad: Quad, from_center: Vec2) f32 {
        const is_left = from_center[0] < 0;
        return quad.radii[if (from_center[1] < 0) (if (is_left) 0 else 1) else (if (is_left) 3 else 2)];
    }
};

/// The background of a gradient: its two colors, mixed along its line,
/// which goes across what the border surrounds and starts again past it at
/// each multiple of its size, as `scene.Record.Kind.gradient` says.
const Gradient = struct {
    /// The center of what the border surrounds, in the units of the box.
    center: Vec2,
    /// The direction of the line divided by its length, so that the dot
    /// product with a vector from `center` is how far along the line the
    /// vector reaches, as a share of the line.
    step: Vec2,
    /// The top-left corner and the size of what the border surrounds, the
    /// tile that repeats.
    origin: Vec2,
    tile: Vec2,
    /// The first and the last tile, from the one at `origin`, that reach
    /// into the record's rectangle along each axis.
    first: Vec2,
    last: Vec2,
    from: Premultiplied,
    to: Premultiplied,

    fn init(record: Record, box: Box, scale: f32) Gradient {
        const turn: f32 = @as(f32, @floatFromInt(record.page)) / Record.angle_steps;
        const angle = turn * std.math.tau;
        const direction: Vec2 = .{ @sin(angle), -@cos(angle) };
        var widths: [4]f32 = undefined;
        for (&widths, record.b) |*width, b| width.* = @as(f32, @floatFromInt(b)) / Record.fixed_steps * scale;
        const top, const right, const bottom, const left = widths;
        const origin = box.min + @as(Vec2, .{ left, top });
        // What the border surrounds, which a border wider than the box
        // turns inside out, as the GPU renderers measure it.
        const inside = box.max - box.min - @as(Vec2, .{ left + right, top + bottom });
        const tile = @max(inside, zero2);
        // The line reaches the corners farthest along it.
        const line = @max(@abs(tile[0] * direction[0]) + @abs(tile[1] * direction[1]), 1e-6);
        const safe = @max(tile, @as(Vec2, @splat(1e-6)));
        return .{
            .center = origin + inside / @as(Vec2, @splat(2)),
            .step = direction / @as(Vec2, @splat(line)),
            .origin = origin,
            .tile = tile,
            .first = -@ceil(@as(Vec2, .{ left, top }) / safe),
            .last = @ceil(@as(Vec2, .{ right, bottom }) / safe),
            .from = premultiply(record.color),
            .to = premultiply(record.end_color),
        };
    }

    fn colorAt(gradient: *const Gradient, point: Vec2) Premultiplied {
        return gradient.colorsAt(1, @splat(point[0]), @splat(point[1])).?;
    }

    /// The colors at `len` points. Never null, as every point has one.
    inline fn colorsAt(gradient: *const Gradient, comptime len: usize, x: @Vector(len, f32), y: @Vector(len, f32)) ?Colors(len) {
        const V = @Vector(len, f32);
        const point = [2]V{ x, y };
        var reach: [2]V = undefined;
        // How far along the line the tile under a point starts, from the one
        // at `origin`.
        var shift: [2]V = undefined;
        inline for (0..2) |axis| {
            const step: V = @splat(gradient.step[axis]);
            const tile: V = @splat(gradient.tile[axis]);
            reach[axis] = (point[axis] - @as(V, @splat(gradient.center[axis]))) * step;
            const tiles: V = if (gradient.tile[axis] > 0)
                std.math.clamp(@floor((point[axis] - @as(V, @splat(gradient.origin[axis]))) / tile), @as(V, @splat(gradient.first[axis])), @as(V, @splat(gradient.last[axis])))
            else
                @splat(0);
            shift[axis] = tiles * tile * step;
        }
        const along = std.math.clamp(reach[0] + reach[1] + @as(V, @splat(0.5)) - (shift[0] + shift[1]), @as(V, @splat(0)), @as(V, @splat(1)));
        return std.simd.repeat(4 * len, gradient.from) + std.simd.repeat(4 * len, gradient.to - gradient.from) * perChannel(len, along);
    }
};

/// A quad whose background is a gradient, for `drawFilled`.
const FilledQuad = struct {
    quad: Quad,
    gradient: Gradient,

    inline fn colorAt(filled: *const FilledQuad, point: Vec2) Premultiplied {
        return filled.quad.colorOver(point, filled.gradient.colorAt(point));
    }

    /// The pixels of row `y` among `columns` that `colorAt` gives the color of
    /// the gradient.
    fn wholeRun(filled: *const FilledQuad, y: i32, columns: PixelRange) PixelRange {
        return filled.quad.evenRun(y, columns);
    }
};

/// A quad whose border draws each side in its style (css-backgrounds-3
/// §border-style), with the rules and shades of WebKit's `BorderPainter`: a
/// border pixel belongs to the side whose edge is nearest as a share of that
/// side's width. The background reaches under the border.
const Styled = struct {
    quad: Quad,
    box: Box,
    /// Top, right, bottom, left.
    styles: [4]style.BorderStyle,
    /// The corners whose two sides blend, as `Record.corner_blend` marks
    /// them in the record's `padding`.
    corners: u8,
    /// The border's color as each style shades it, over the background:
    /// as it is, darker and lighter.
    plain: Premultiplied,
    dark: Premultiplied,
    light: Premultiplied,

    fn init(record: Record, quad: Quad, box: Box) Styled {
        const sides = record.stylesOf();
        return .{
            .quad = quad,
            .box = box,
            .styles = .{ sides.top, sides.right, sides.bottom, sides.left },
            .corners = record.padding,
            .plain = quad.band,
            .dark = over(premultiply(style.paint.Shade.darken.of(record.border_color)), quad.background),
            .light = over(premultiply(style.paint.Shade.lighten.of(record.border_color)), quad.background),
        };
    }

    fn colorAt(styled: Styled, point: Vec2) Premultiplied {
        const quad = styled.quad;
        const outer, const inner = quad.coverageAt(point);
        const band = outer - inner;
        if (band <= 0) return quad.background * splat4(outer);
        return quad.background * splat4(inner) + styled.borderAt(point) * splat4(band);
    }

    /// The border at `point`, over the background. A pixel belongs to the side
    /// `sideAt` gives it, but at a corner the record marks, the line between the
    /// sides is antialiased and the sides drawn top or bottom first, as WebKit's
    /// `paintBorderSides` does. The record's bit for the corner orders it.
    fn borderAt(styled: Styled, point: Vec2) Premultiplied {
        const background = styled.quad.background;
        // The line of a corner ends at the inner box, however far the sides'
        // widths put that from the middle of the outer one.
        const from_center = point - styled.quad.inner.center;
        const corner: u3 = if (from_center[0] < 0) (if (from_center[1] < 0) 0 else 3) else (if (from_center[1] < 0) 1 else 2);
        if (styled.corners & (@as(u8, 1) << corner) != 0) {
            const h: usize = if (corner < 2) 0 else 2;
            const v: usize = if (corner == 0 or corner == 3) 3 else 1;
            const s = mitreShare(styled.box, styled.quad.border_widths, h, v, point);
            const look_h = styled.lookOf(h, point);
            const look_v = styled.lookOf(v, point);
            const has_h = !styled.styles[h].isNone();
            const has_v = !styled.styles[v].isNone();
            const is_after = styled.corners & (@as(u8, 0x10) << corner) != 0;
            if (has_h and has_v) return mixOver(mixOver(background, look_h.color, s * look_h.coverage), look_v.color, (1 - s) * look_v.coverage);
            if (has_h) return mixOver(background, look_h.color, (if (is_after) s * s else s) * look_h.coverage);
            if (has_v) {
                const y = (1 - s) * look_v.coverage;
                return mixOver(background, look_v.color, if (is_after) y else y / @max(1 - s * (1 - y), 1e-6));
            }
            return background;
        }
        const shown = styled.lookOf(sideAt(styled.box, styled.quad.border_widths, point), point);
        return mixOver(background, shown.color, shown.coverage);
    }

    /// What side `side` shows at `point`, as `sideColor` says.
    fn lookOf(styled: Styled, side: usize, point: Vec2) Shown {
        const width = styled.quad.border_widths[side];
        const across = acrossBorder(styled.quad, styled.box, side, point, width);
        const along, const side_length = alongSide(styled.box, side, point);
        return sideColor(styled.styles[side], side, width, across, along, side_length, .{ styled.plain, styled.dark, styled.light });
    }
};

/// `from` with `to` over it by `share`, as GLSL's `mix` mixes them.
fn mixOver(from: Premultiplied, to: Premultiplied, share: f32) Premultiplied {
    return from + (to - from) * splat4(share);
}

/// How far a point in `box` is from its top, right, bottom and left edge.
fn edgeDistances(box: Box, point: Vec2) [4]f32 {
    return .{ point[1] - box.min[1], box.max[0] - point[0], box.max[1] - point[1], point[0] - box.min[0] };
}

/// The share of the pixel centered on `point` on the side of `h`, the top or
/// the bottom, of the line from the outer corner to the inner one at its
/// corner with `v`. A side with no width has none of the corner.
fn mitreShare(box: Box, widths: [4]f32, h: usize, v: usize, point: Vec2) f32 {
    const distances = edgeDistances(box, point);
    const width_h = widths[h];
    const width_v = widths[v];
    if (width_v <= 0) return 1;
    if (width_h <= 0) return 0;
    const distance = (distances[v] / width_v - distances[h] / width_h) / @sqrt(1 / (width_h * width_h) + 1 / (width_v * width_v));
    return std.math.clamp(0.5 + distance, 0, 1);
}

/// The side, 0 to 3 for top, right, bottom and left, that a point of the
/// border belongs to: the nearest edge as a share of its side's width. A side
/// with no width is never nearest. Ties go to the left over the top and the
/// bottom, and to those over the right, as WebKit's aliased mitres give it.
fn sideAt(box: Box, widths: [4]f32, point: Vec2) usize {
    const distances = edgeDistances(box, point);
    var best: usize = 0;
    var best_share = std.math.inf(f32);
    for ([4]usize{ 3, 0, 2, 1 }) |side| {
        const width = widths[side];
        if (width <= 0) continue;
        const share = distances[side] / width;
        if (share < best_share) {
            best_share = share;
            best = side;
        }
    }
    return best;
}

/// How far into side `side`, `width` wide, a point is from its outer edge, in
/// device pixels: near a rounded corner, the share of the way from the outer
/// shape to the inner one, which follows the corner.
fn acrossBorder(quad: Quad, box: Box, side: usize, point: Vec2, width: f32) f32 {
    const from_outer = point - quad.outer.center;
    const radius = quad.cornerRadius(from_outer);
    if (radius <= 0) return std.math.clamp(edgeDistances(box, point)[side], 0, width);
    const into = -quad.outer.signedDistance(@abs(from_outer) - quad.outer.half_size, @splat(radius));
    const from_inner = point - quad.inner.center;
    const border_width: Vec2 = .{
        quad.border_widths[if (from_inner[0] < 0) 3 else 1],
        quad.border_widths[if (from_inner[1] < 0) 0 else 2],
    };
    const out = quad.inner.signedDistance(@abs(from_inner) - quad.inner.half_size, @max(@as(Vec2, @splat(quad.cornerRadius(from_inner))) - border_width, zero2));
    const total = into + out;
    if (total <= 0) return 0;
    return width * std.math.clamp(into / total, 0, 1);
}

/// Where along side `side` of `box` a point is, and the side's length, in
/// device pixels: left to right for the top and the bottom, top to bottom
/// for the right and the left.
fn alongSide(box: Box, side: usize, point: Vec2) [2]f32 {
    const size = box.max - box.min;
    return if (side % 2 == 0) .{ point[0] - box.min[0], size[0] } else .{ point[1] - box.min[1], size[1] };
}

/// What a side shows at a point: a color and how much of it covers the
/// background there.
const Shown = struct { color: Premultiplied, coverage: f32 };

/// What side `side`, of style `border_style` and `width` device pixels,
/// shows at a point `across` into it and `along` it, a side of
/// `side_length`, when `shades` are its color as it is, darker and
/// lighter, each over the background.
fn sideColor(border_style: style.BorderStyle, side: usize, width: f32, across: f32, along: f32, side_length: f32, shades: [3]Premultiplied) Shown {
    const plain, const dark, const light = shades;
    // Top and left sink in an inset box: WebKit's `calculateBorderStyleColor`.
    const is_top_left = side == 0 or side == 3;
    switch (border_style) {
        .none, .hidden => return .{ .color = plain, .coverage = 0 },
        .solid => return .{ .color = plain, .coverage = 1 },
        // A double border thinner than three pixels is solid.
        .double => {
            if (width < 3) return .{ .color = plain, .coverage = 1 };
            const outer_stripe = @floor(width / 3);
            const inner_start = @ceil(width * 2 / 3);
            const coverage = @max(std.math.clamp(outer_stripe - across + 0.5, 0, 1), std.math.clamp(across - inner_start + 0.5, 0, 1));
            return .{ .color = plain, .coverage = coverage };
        },
        .dashed, .dotted => return .{ .color = plain, .coverage = dashCoverage(along, side_length, width, border_style == .dotted) },
        .inset, .outset => {
            const darker = is_top_left == (border_style == .inset);
            return .{ .color = if (darker) dark else light, .coverage = 1 };
        },
        .groove, .ridge => {
            // The outer half as `inset` or `outset`, the inner half as the
            // other.
            const outer_inset = border_style == .groove;
            const outer_darker = is_top_left == outer_inset;
            const outer_color = if (outer_darker) dark else light;
            const inner_color = if (outer_darker) light else dark;
            const outer_share = std.math.clamp(width / 2 - across + 0.5, 0, 1);
            return .{ .color = inner_color + (outer_color - inner_color) * splat4(outer_share), .coverage = 1 };
        },
    }
}

/// How much of a pixel `along` a dashed or dotted side of `side_length` and
/// `width` device pixels covers, as WebKit's `GraphicsContextSkia::drawLine`
/// lays the dashes out: a whole piece at each corner, then dashes and gaps
/// of one length between them, balanced between the corners.
fn dashCoverage(along: f32, side_length: f32, width: f32, dotted: bool) f32 {
    const corner = if (dotted) width else @min(2 * width, @max(width, side_length / 3));
    const ends = @max(std.math.clamp(corner - along + 0.5, 0, 1), std.math.clamp(along - (side_length - corner) + 0.5, 0, 1));
    const between = side_length - 2 * corner;
    const pattern = if (dotted) width else @min(3 * width, @max(width, between / 3));
    if (between <= pattern + 1) return ends;
    if (along < corner or along > side_length - corner) return ends;
    const position = along - corner + patternOffset(pattern, between);
    const phase = @mod(position, 2 * pattern);
    const inside = if (phase < pattern) @min(phase, pattern - phase) else -@min(phase - pattern, 2 * pattern - phase);
    return @max(ends, std.math.clamp(inside + 0.5, 0, 1));
}

/// Where the dashes of a line `line` long start within their pattern of
/// a dash and a gap each `pattern` long, so that they are balanced between
/// its ends: WebKit's `dashedLinePatternOffsetForPatternAndStrokeWidth`.
fn patternOffset(pattern: f32, line: f32) f32 {
    var offset = pattern;
    const segments: i32 = @trunc(@floor(line / pattern));
    const remainder = line - @as(f32, @floatFromInt(segments)) * pattern;
    if (@mod(segments, 2) == 1 and remainder != 0) {
        offset -= remainder / 2;
    } else if (@mod(segments, 2) == 0) {
        offset += if (remainder != 0) offset - (pattern + remainder) / 2 else pattern / 2;
    }
    return offset;
}

/// The relative luminance of WCAG 2: the linear light of each channel,
/// weighted as the eye sees it.
fn relativeLuminance(color: Color) f32 {
    var linear: [3]f32 = undefined;
    for (&linear, [3]u8{ color.r, color.g, color.b }) |*out, byte| {
        const c = @as(f32, @floatFromInt(byte)) / 255;
        out.* = if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
    }
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2];
}

/// The shape one span of a gradient covers: its rectangle with its own
/// corners, or square with hard seams where a corner of the box it paints in
/// cuts it (`scene.Record.Ramp.Cut`), in the units of the box it is made from.
const RampShape = struct {
    center: Vec2,
    half_size: Vec2,
    /// The radius of each corner of the rectangle, top-left, top-right,
    /// bottom-right, bottom-left, or of the box that cuts it.
    radii: [4]f32,
    /// `radii`, as `Quad.Rectangle.coverageNear` takes them.
    corners: Quad.Corners,
    cut: ?Cut,

    const Cut = struct {
        seams: Record.Ramp.Cut.Sides,
        /// Where the seam across and the seam down are, to a step of
        /// `seam_steps`. The two spans that meet at a seam work it out from
        /// rectangles of their own.
        seam: Vec2,
        /// The box that cuts the span: from the corner of the box it
        /// paints in, far enough past the span's other sides that only
        /// the corner's curve and its two sides cut it.
        center: Vec2,
        half_size: Vec2,
        radius: f32,

        const seam_steps: Vec2 = @splat(256);

        /// Whether `point`, a pixel's center, is past no seam. One on a left
        /// or a top seam is the span's, and one on a right or a bottom seam
        /// is not.
        fn holds(cut: Cut, point: Vec2) bool {
            const seams = cut.seams;
            if ((seams.left and !(point[0] >= cut.seam[0])) or (seams.right and point[0] >= cut.seam[0])) return false;
            return !((seams.top and !(point[1] >= cut.seam[1])) or (seams.bottom and point[1] >= cut.seam[1]));
        }

        /// Whether the side of the span that `from`, a vector from its
        /// center along `axis`, points to is a seam.
        fn isSeam(cut: Cut, comptime axis: usize, from: f32) bool {
            return if (axis == 0)
                (if (from < 0) cut.seams.left else cut.seams.right)
            else
                (if (from < 0) cut.seams.top else cut.seams.bottom);
        }
    };

    fn init(record: Record, box: Box, scale: f32) RampShape {
        const half_size = (box.max - box.min) / @as(Vec2, @splat(2));
        const center = box.min + half_size;
        const cut = record.rampOf().cut orelse {
            var radii: [4]f32 = undefined;
            for (&radii, record.a) |*radius, a| radius.* = @as(f32, @floatFromInt(a)) / Record.fixed_steps * scale;
            radii = fitRadii(radii, 2 * half_size[0], 2 * half_size[1]);
            return .{ .center = center, .half_size = half_size, .radii = radii, .corners = .even(radii), .cut = null };
        };
        const corner = @backingInt(cut.corner);
        const outward: Vec2 = .{ if (corner == 1 or corner == 2) 1 else -1, if (corner >= 2) 1 else -1 };
        const radius = cut.radius * scale;
        const near = center + outward * half_size + outward * @as(Vec2, .{ cut.reach[0], cut.reach[1] }) * @as(Vec2, @splat(scale));
        const extent = @abs(center - outward * half_size - near);
        const half = @as(Vec2, @splat(2)) * @max(extent, @as(Vec2, @splat(radius))) + @as(Vec2, @splat(1));
        var radii: [4]f32 = @splat(0);
        radii[corner] = radius;
        const seam = center + half_size * @as(Vec2, .{ if (cut.seams.left) -1 else 1, if (cut.seams.top) -1 else 1 });
        return .{ .center = center, .half_size = half_size, .radii = radii, .corners = .even(radii), .cut = .{
            .seams = cut.seams,
            .seam = @floor(seam * Cut.seam_steps + @as(Vec2, @splat(0.5))) / Cut.seam_steps,
            .center = near - outward * half,
            .half_size = half,
            .radius = radius,
        } };
    }

    /// The share of the pixel centered on `point` that the span covers,
    /// drawn flat.
    fn coverageAt(shape: RampShape, point: Vec2) f32 {
        const from = point - shape.center;
        const cut = shape.cut orelse {
            const own: Quad.Rectangle = .init(shape.center, shape.half_size);
            return own.coverageNear(from, &shape.corners);
        };
        if (!cut.holds(point)) return 0;
        var along = std.math.clamp(@as(Vec2, @splat(0.5)) - @abs(from) + shape.half_size, zero2, spanOf(shape.half_size));
        inline for (0..2) |axis| {
            if (cut.isSeam(axis, from[axis])) along[axis] = 1;
        }
        const covered = along[0] * along[1];
        if (!(cut.radius > 0)) return covered;
        const from_cut = point - cut.center;
        const corners: Quad.Rectangle = .init(cut.center, cut.half_size);
        return @min(covered, corners.coverage(@abs(from_cut) - cut.half_size, @splat(cornerOf(shape.radii, from_cut))));
    }

    /// The pixels of row `y` among `columns` that the span covers whole.
    fn wholeRun(shape: *const RampShape, y: i32, columns: PixelRange) PixelRange {
        const down = @as(f32, @floatFromInt(y)) + 0.5;
        const low, const high = shape.within(down);
        var run: PixelRange = .covered(low, high, columns);
        // They are a run, so its ends tell of all of it.
        while (run.start < run.end and !shape.isWithin(run.start, down)) run.start += 1;
        while (run.start < run.end and !shape.isWithin(run.end - 1, down)) run.end -= 1;
        return run;
    }

    /// The least and the greatest `x` of a pixel's center that `isWithin`
    /// holds for with its center at `y`, but for the rounding.
    fn within(shape: *const RampShape, y: f32) [2]f32 {
        const none = [2]f32{ std.math.inf(f32), -std.math.inf(f32) };
        const own: Quad.Rectangle = .init(shape.center, shape.half_size);
        const cut = shape.cut orelse return own.within(y, &shape.corners);
        const from = y - shape.center[1];
        if (!cut.isSeam(1, from) and @abs(from) - shape.half_size[1] > -1) return none;
        if ((cut.seams.top and !(y >= cut.seam[1])) or (cut.seams.bottom and y >= cut.seam[1])) return none;
        const low = if (cut.seams.left) cut.seam[0] else shape.center[0] - shape.half_size[0] + 1;
        const high = if (cut.seams.right) cut.seam[0] else shape.center[0] + shape.half_size[0] - 1;
        if (!(cut.radius > 0)) return .{ low, high };
        const corner = Quad.Rectangle.init(cut.center, cut.half_size).within(y, &shape.corners);
        return .{ @max(low, corner[0]), @min(high, corner[1]) };
    }

    /// Whether the pixel at `x`, whose center is at `down`, is so far from
    /// every side but a seam, and from every curve, that the span covers it
    /// whole.
    fn isWithin(shape: *const RampShape, x: i32, down: f32) bool {
        const point: Vec2 = .{ @as(f32, @floatFromInt(x)) + 0.5, down };
        const from = point - shape.center;
        const cut = shape.cut orelse return Quad.Rectangle.init(shape.center, shape.half_size).isWithin(from, &shape.corners);
        if (!cut.holds(point)) return false;
        inline for (0..2) |axis| {
            if (!cut.isSeam(axis, from[axis]) and @abs(from[axis]) - shape.half_size[axis] > -1) return false;
        }
        return !(cut.radius > 0) or Quad.Rectangle.init(cut.center, cut.half_size).isWithin(point - cut.center, &shape.corners);
    }

    /// The share of the pixel whose center is at `local` in a plane that
    /// the span covers, measured in the plane as a quad's is.
    fn coverageInPlane(shape: RampShape, local: Local) f32 {
        const cut = shape.cut orelse return Projected.coverage(local, shape.center, shape.half_size, shape.radii);
        if (!cut.holds(local.point)) return 0;
        // A seam cuts hard, and the edge past it is too far to smooth.
        var low = shape.center - shape.half_size;
        var high = shape.center + shape.half_size;
        const far: f32 = 1e6;
        inline for (0..2) |axis| {
            if (if (axis == 0) cut.seams.left else cut.seams.top) low[axis] -= far;
            if (if (axis == 0) cut.seams.right else cut.seams.bottom) high[axis] += far;
        }
        const half = (high - low) / @as(Vec2, @splat(2));
        const covered = Projected.coverage(local, low + half, half, @splat(0));
        if (!(cut.radius > 0)) return covered;
        return @min(covered, Projected.coverage(local, cut.center, cut.half_size, shape.radii));
    }

    /// The rows of the span in `area`, where `back` takes a pixel to the plane.
    fn rows(shape: *const RampShape, back: space.Homography, area: PixelIterator) PlaneRows {
        const own: Box = .around(shape.center, shape.half_size);
        const cut = shape.cut orelse return .init(own, .inArcs(shape.center, shape.half_size, shape.radii), back, area);
        return .init(own, .inArcs(cut.center, cut.half_size, shape.radii), back, area);
    }
};

/// The radii across and down of each corner of a rectangle of `size`, each
/// scaled by the factor of `scene.fitRadii`: the least of each side over
/// the sum of the radii along it at its two ends, where that sum is
/// longer.
fn fitEllipses(corners: [4]Vec2, size: Vec2) [4]Vec2 {
    const factor = @min(
        sideFactor(size[0], corners[0][0] + corners[1][0]),
        sideFactor(size[1], corners[1][1] + corners[2][1]),
        sideFactor(size[0], corners[2][0] + corners[3][0]),
        sideFactor(size[1], corners[3][1] + corners[0][1]),
    );
    if (factor >= 1) return corners;
    var fitted = corners;
    for (&fitted) |*corner| corner.* *= @splat(factor);
    return fitted;
}

fn sideFactor(side: f32, sum: f32) f32 {
    return if (sum > side) @max(side, 0) / sum else 1;
}

/// The corners, 0 to 3 from the top-left, whose curves can cut the point
/// `from_center` from a rectangle's center: its quarter's corner and the two
/// beside it, which a corner rounder than half a side reaches. The corner
/// across the diagonal never does (css-backgrounds-3 §corner-overlap).
fn nearCorners(from_center: Vec2) [3]usize {
    const is_left = from_center[0] < 0;
    const is_top = from_center[1] < 0;
    return .{ cornerIndex(is_left, is_top), cornerIndex(is_left, !is_top), cornerIndex(!is_left, is_top) };
}

fn cornerIndex(is_left: bool, is_top: bool) usize {
    return if (is_top) (if (is_left) 0 else 1) else (if (is_left) 3 else 2);
}

/// The direction of corner `corner` from a rectangle's center.
fn cornerSign(corner: usize) Vec2 {
    return .{ if (corner == 1 or corner == 2) 1 else -1, if (corner >= 2) 1 else -1 };
}

/// The value of `corners`, top-left, top-right, bottom-right, bottom-left,
/// for the corner of the quarter that `from_center` points into.
fn cornerOf(corners: [4]f32, from_center: Vec2) f32 {
    const is_left = from_center[0] < 0;
    return corners[if (from_center[1] < 0) (if (is_left) 0 else 1) else (if (is_left) 3 else 2)];
}

/// The background of one span of a gradient of many stops, as
/// `scene.Record.Span` describes it: how far along the gradient a pixel's
/// center is, `t`, and the span's two colors mixed by where `t` is between
/// its stops, or nothing where `t` is outside them.
const RampFill = struct {
    /// Where `t` is measured from, in device pixels.
    origin: Vec2,
    line: Line,
    repeating: bool,
    extends_before: bool,
    extends_after: bool,
    range: [2]f32,
    from: Premultiplied,
    to: Premultiplied,

    /// How each shape measures `t`.
    const Line = union(Record.Ramp.Shape) {
        /// Along `direction` from `middle`, a vector from the origin, by
        /// `length`, past `start`.
        linear: struct { middle: Vec2, direction: Vec2, length: f32, start: f32 },
        /// By the ending shape's radii, less `start`.
        radial: struct { radii: Vec2, start: f32 },
        /// Clockwise from up in the gradient's own box, which `stretch` takes
        /// a vector to, less `start` of a turn, by `share` of a turn.
        conic: struct { stretch: Vec2, start: f32, share: f32 },
    };

    fn init(record: Record, box: Box, scale: f32) RampFill {
        const span = record.rampOf();
        const size = @as(Vec2, .{ span.size[0], span.size[1] }) * @as(Vec2, @splat(scale));
        return .{
            .origin = box.min + @as(Vec2, .{ span.origin.x, span.origin.y }) * @as(Vec2, @splat(scale)),
            .line = switch (span.shape) {
                .linear => linear: {
                    const angle = span.angle * (std.math.tau / 360.0);
                    const direction: Vec2 = .{ @sin(angle), -@cos(angle) };
                    if (span.repeating) break :linear .{ .linear = .{ .middle = zero2, .direction = direction, .length = @max(size[0], 1e-6), .start = 0 } };
                    // css-images-3: the line goes through the box's center,
                    // and its ends are where lines across it through the
                    // corners farthest along it cross it.
                    const length_along = @abs(size[0] * direction[0]) + @abs(size[1] * direction[1]);
                    break :linear .{ .linear = .{ .middle = size * @as(Vec2, @splat(0.5)), .direction = direction, .length = @max(length_along, 1e-6), .start = 0.5 } };
                },
                .radial => .{ .radial = .{ .radii = @max(size, @as(Vec2, @splat(1e-6))), .start = span.angle } },
                .conic => conic: {
                    const stretch = record.stretchOf();
                    break :conic .{ .conic = .{
                        .stretch = if (stretch <= 1) .{ stretch, 1 } else .{ 1, 1 / stretch },
                        .start = span.angle / 360.0,
                        .share = @max(span.size[0], 1e-6),
                    } };
                },
            },
            .repeating = span.repeating,
            .extends_before = span.extends_before,
            .extends_after = span.extends_after,
            .range = span.range,
            .from = premultiply(span.from),
            .to = premultiply(span.to),
        };
    }

    fn colorAt(ramp: *const RampFill, point: Vec2) Premultiplied {
        return ramp.colorsAt(1, @splat(point[0]), @splat(point[1])) orelse splat4(0);
    }

    /// The colors at `len` points, or null where all of them are clear.
    inline fn colorsAt(ramp: *const RampFill, comptime len: usize, x: @Vector(len, f32), y: @Vector(len, f32)) ?Colors(len) {
        const V = @Vector(len, f32);
        const t = ramp.along(len, x, y);
        const t0, const t1 = ramp.range;
        const start: V = @splat(t0);
        const end: V = @splat(t1);
        const zeros: V = @splat(0);
        const ones: V = @splat(1);
        const mix = if (t1 > t0) std.math.clamp((t - start) / @as(V, @splat(t1 - t0)), zeros, ones) else @select(f32, t >= end, ones, zeros);
        const colors = std.simd.repeat(4 * len, ramp.from) + std.simd.repeat(4 * len, ramp.to - ramp.from) * perChannel(len, mix);
        var shown = ones;
        if (!ramp.extends_before) shown = @select(f32, t >= start, shown, zeros);
        if (!ramp.extends_after) shown = @select(f32, t < end, shown, zeros);
        const seen = colors * perChannel(len, shown);
        return if (@reduce(.Or, seen != @as(Colors(len), @splat(0)))) seen else null;
    }

    /// How far along the gradient each point is: 0 at its start and 1 at its
    /// end, taken from 0 to 1 again for a repeating one.
    inline fn along(ramp: *const RampFill, comptime len: usize, x: @Vector(len, f32), y: @Vector(len, f32)) @Vector(len, f32) {
        const V = @Vector(len, f32);
        const from_x = x - @as(V, @splat(ramp.origin[0]));
        const from_y = y - @as(V, @splat(ramp.origin[1]));
        const t: V = switch (ramp.line) {
            .linear => |line| linear: {
                const across = (from_x - @as(V, @splat(line.middle[0]))) * @as(V, @splat(line.direction[0]));
                const down = (from_y - @as(V, @splat(line.middle[1]))) * @as(V, @splat(line.direction[1]));
                break :linear (across + down) / @as(V, @splat(line.length)) + @as(V, @splat(line.start));
            },
            .radial => |line| radial: {
                const across = from_x / @as(V, @splat(line.radii[0]));
                const down = from_y / @as(V, @splat(line.radii[1]));
                break :radial @sqrt(across * across + down * down) - @as(V, @splat(line.start));
            },
            .conic => |line| conic: {
                const own_x = from_x * @as(V, @splat(line.stretch[0]));
                const own_y = from_y * @as(V, @splat(line.stretch[1]));
                var angle: [len]f32 = undefined;
                for (&angle, @as([len]f32, own_x), @as([len]f32, own_y)) |*out, own_across, own_down| out.* = std.math.atan2(own_across, -own_down);
                const turn = @as(V, angle) / @as(V, @splat(std.math.tau));
                break :conic @mod(turn - @as(V, @splat(line.start)), @as(V, @splat(1))) / @as(V, @splat(line.share));
            },
        };
        return if (ramp.repeating) t - @floor(t) else t;
    }
};

/// A span of a gradient of many stops, for `drawFilled`.
const FilledSpan = struct {
    shape: RampShape,
    gradient: RampFill,

    inline fn colorAt(filled: *const FilledSpan, point: Vec2) Premultiplied {
        return filled.gradient.colorAt(point) * splat4(filled.shape.coverageAt(point));
    }

    fn wholeRun(filled: *const FilledSpan, y: i32, columns: PixelRange) PixelRange {
        return filled.shape.wholeRun(y, columns);
    }
};

/// A shadow with a blur, in device pixels: Raph Levien's closed form for a
/// rounded rectangle convolved with a Gaussian, as gpui's shader has it. Close
/// for any radius, and exact for square corners away from the corners.
const Shadow = struct {
    center: Vec2,
    /// Half the size, with the longer side pulled in to make the shape less
    /// eccentric.
    half_size: Vec2,
    /// For each corner, top-left, top-right, bottom-right, bottom-left: the
    /// radius of the superellipse, its exponent, and the scale of its
    /// alpha.
    radii: [4]f32,
    exponents: [4]f32,
    scales: [4]f32,
    /// One over the standard deviation times the square root of two.
    s_inv: f32,
    /// The shorter side.
    min_edge: f32,
    /// How far the shadow draws past its rectangle: three standard
    /// deviations.
    reach: f32,
    color: Premultiplied,

    /// Null when the shadow has no blur or no area, and draws as a quad.
    fn init(record: Record, box: Box, scale: f32) ?Shadow {
        const size = box.max - box.min;
        const min_edge = @min(size[0], size[1]);
        if (record.b[0] == 0 or min_edge <= 0) return null;
        const sigma = @as(f32, @floatFromInt(record.b[0])) / Record.fixed_steps * scale / 2;
        const s = @max(sigma * std.math.sqrt2, 1e-6);
        const s_inv = 1 / s;
        const largest_radius = 0.5 * min_edge;
        const half_extent = size * @as(Vec2, @splat(0.5 * s_inv));
        const delta = 1.25 * s * (@exp(-half_extent[0] * half_extent[0]) - @exp(-half_extent[1] * half_extent[1]));
        const adjusted: Vec2 = .{ size[0] + @min(delta, 0), size[1] - @max(delta, 0) };
        var corners: [4]f32 = undefined;
        for (&corners, record.a) |*corner, a| corner.* = @as(f32, @floatFromInt(a)) / Record.fixed_steps * scale;
        // The closed form holds for a corner no rounder than half the
        // shorter side, and radii that overlap along a side shrink first.
        corners = fitRadii(corners, size[0], size[1]);
        var radii: [4]f32 = undefined;
        var exponents: [4]f32 = undefined;
        var scales: [4]f32 = undefined;
        for (&radii, &exponents, &scales, corners) |*radius, *exponent, *alpha_scale, fitted| {
            const corner = @min(fitted, largest_radius);
            const r0 = @min(@sqrt(corner * corner + 1.15 * 1.15 * s * s), largest_radius);
            const r1 = @min(@sqrt(corner * corner + 4 * s * s), largest_radius);
            radius.* = r1;
            exponent.* = 2 * r1 / r0;
            alpha_scale.* = 0.5 * erf7(s_inv * 0.5 * (@max(adjusted[0], adjusted[1]) - 0.5 * corner));
        }
        return .{
            .center = box.min + size / @as(Vec2, @splat(2)),
            .half_size = adjusted / @as(Vec2, @splat(2)),
            .radii = radii,
            .exponents = exponents,
            .scales = scales,
            .s_inv = s_inv,
            .min_edge = min_edge,
            .reach = 3 * sigma,
            .color = premultiply(record.color),
        };
    }

    fn colorAt(shadow: Shadow, point: Vec2) Premultiplied {
        return shadow.color * splat4(shadow.alphaAt(point));
    }

    /// A box inside the shape that the shadow fills: all but one part in ten
    /// thousand of the blur lies nearer to the shape's edges.
    fn hole(shadow: *const Shadow) Box {
        const past = @max(shadow.reach * 4 / 3, @reduce(.Max, @as(@Vector(4, f32), shadow.radii)));
        return Box.around(shadow.center, shadow.half_size).grown(-past);
    }

    /// The share of the shadow's color that the pixel centered on `point`
    /// takes.
    fn alphaAt(shadow: Shadow, point: Vec2) f32 {
        const from_center = point - shadow.center;
        const corner = cornerIndex(from_center[0] < 0, from_center[1] < 0);
        const exponent = shadow.exponents[corner];
        const across = shadow.pastArcCenter(0, corner, from_center[0]);
        const down = shadow.pastArcCenter(1, corner, from_center[1]);
        if (!(across > 0 and down > 0)) return shadow.alphaPast(corner, @max(across, down));
        return shadow.alphaPast(corner, std.math.pow(f32, std.math.pow(f32, across, exponent) + std.math.pow(f32, down, exponent), 1 / exponent));
    }

    /// How far a pixel that is `from_center` along `axis` is past the center of
    /// the arc of `corner`, toward the corner.
    fn pastArcCenter(shadow: *const Shadow, comptime axis: usize, corner: usize, from_center: f32) f32 {
        return @abs(from_center) - (shadow.half_size[axis] - shadow.radii[corner]);
    }

    /// The alpha at `past` from the center of the arc of `corner`.
    fn alphaPast(shadow: *const Shadow, corner: usize, past: f32) f32 {
        const distance = past - shadow.radii[corner];
        return shadow.scales[corner] * (erf7(shadow.s_inv * (shadow.min_edge + distance)) - erf7(shadow.s_inv * distance));
    }

    /// The pixels of row `y` among `columns` that need no color: none.
    fn clearRun(_: *const Shadow, _: i32, columns: PixelRange) PixelRange {
        return .of(columns.start, 0);
    }

    fn cutRow(_: *const Shadow, _: i32, _: PixelRange, _: []f32) void {}
};

/// The alphas of a `Shadow` for the pixels of rows, a row at a time. Outside
/// the boxes of its corners' curves a pixel's alpha is that of the farther of
/// its two distances from the center, so a column keeps its own from row to
/// row, and one number does for the rest of a row.
const ShadowRows = struct {
    shadow: *const Shadow,
    columns: PixelRange,
    /// Whether the arrays hold what the corners above the center make of each
    /// column, or null where they hold nothing.
    is_upper: ?bool = null,
    /// How far the column is past the center of its corner's arc.
    past: [most]f32 = undefined,
    /// The power of that which the corner's curve takes, where it is positive.
    powers: [most]f32 = undefined,
    /// The alpha of a pixel that is no farther past the center down.
    alphas: [most]f32 = undefined,

    /// The most columns at once.
    const most = 256;

    fn setColumns(rows: *ShadowRows, columns: PixelRange) void {
        rows.columns = columns;
        rows.is_upper = null;
    }

    /// Sets `alphas` to what `Shadow.alphaAt` gives the pixels `columns` of row
    /// `y`.
    fn fill(rows: *ShadowRows, y: i32, columns: PixelRange, alphas: []f32) void {
        const shadow = rows.shadow;
        const from_center = @as(f32, @floatFromInt(y)) + 0.5 - shadow.center[1];
        const is_upper = from_center < 0;
        if (rows.is_upper != is_upper) rows.setCorners(is_upper);
        const middle = PixelRange.covered(-std.math.inf(f32), shadow.center[0], columns).end;
        for ([_]PixelRange{ .{ .start = columns.start, .end = middle }, .{ .start = middle, .end = columns.end } }, [_]bool{ true, false }) |side, is_left| {
            if (side.start == side.end) continue;
            const corner = cornerIndex(is_left, is_upper);
            const down = shadow.pastArcCenter(1, corner, from_center);
            const even = shadow.alphaPast(corner, down);
            const first: usize = @intCast(side.start - rows.columns.start);
            const shown = alphas[@intCast(side.start - columns.start)..][0..@intCast(side.end - side.start)];
            const past = rows.past[first..][0..shown.len];
            if (!(down > 0)) {
                for (shown, past, rows.alphas[first..][0..shown.len]) |*alpha, across, beside| alpha.* = if (across > down) beside else even;
                continue;
            }
            const exponent = shadow.exponents[corner];
            const power = std.math.pow(f32, down, exponent);
            for (shown, past, rows.powers[first..][0..shown.len]) |*outside, across, across_power| {
                outside.* = if (across > 0) rootOf(across_power + power, 1 / exponent) else down;
            }
            for (shown) |*alpha| alpha.* = shadow.alphaPast(corner, alpha.*);
        }
    }

    /// `std.math.pow` of a positive `x` and a `y` of at most one half, bit for
    /// bit, without its steps for the whole part of a power.
    fn rootOf(x: f32, y: f32) f32 {
        return if (y == 0.5) @sqrt(x) else @exp(y * @log(x));
    }

    fn setCorners(rows: *ShadowRows, is_upper: bool) void {
        const shadow = rows.shadow;
        rows.is_upper = is_upper;
        const len: usize = @intCast(rows.columns.end - rows.columns.start);
        for (rows.past[0..len], rows.powers[0..len], rows.alphas[0..len], 0..) |*past, *power, *alpha, column| {
            const from_center = @as(f32, @floatFromInt(rows.columns.start + @as(i32, @intCast(column)))) + 0.5 - shadow.center[0];
            const corner = cornerIndex(from_center < 0, is_upper);
            past.* = shadow.pastArcCenter(0, corner, from_center);
            if (past.* > 0) power.* = std.math.pow(f32, past.*, shadow.exponents[corner]);
            alpha.* = shadow.alphaPast(corner, past.*);
        }
    }
};

/// An outer shadow that shows only outside the box that casts it
/// (css-backgrounds-3 §shadow-shape), in device pixels.
const CutShadow = struct {
    caster: Quad,
    /// The shadow blurred, or null when it has no blur or no area.
    blurred: ?Shadow,
    /// The shadow as a quad, with no blur.
    sharp: Quad,
    color: Premultiplied,

    fn init(record: Record, caster: Record.Caster, offset: Point, scale: f32) CutShadow {
        const box: Box = .init(record.rect, offset, scale);
        const quad: Record = .quad(.{ .rect = caster.rect, .corner_radii = caster.corner_radii });
        return .{
            .caster = .init(quad, .init(caster.rect, offset, scale), scale),
            .blurred = Shadow.init(record, box, scale),
            .sharp = .init(record, box, scale),
            .color = premultiply(record.color),
        };
    }

    /// How far the shadow draws past its rectangle.
    fn reach(cast: CutShadow) f32 {
        return if (cast.blurred) |blurred| blurred.reach else 0;
    }

    fn colorAt(cast: CutShadow, point: Vec2) Premultiplied {
        const outside = 1 - cast.caster.coverageAt(point)[0];
        if (outside <= 0) return @splat(0);
        const covered = if (cast.blurred) |blurred| blurred.alphaAt(point) else cast.sharp.coverageAt(point)[0];
        return cast.color * splat4(outside * covered);
    }

    /// The pixels of row `y` among `columns` that the caster covers whole.
    fn clearRun(cast: *const CutShadow, y: i32, columns: PixelRange) PixelRange {
        return cast.caster.evenRun(y, columns);
    }

    /// Takes from `alphas`, those of the pixels `columns` of row `y`, the share
    /// of each pixel that the caster covers.
    fn cutRow(cast: *const CutShadow, y: i32, columns: PixelRange, alphas: []f32) void {
        const near = Box.around(cast.caster.outer.center, cast.caster.outer.half_size).grown(1);
        const row: PixelRange = .covered(near.min[1], near.max[1], .of(y, 1));
        var it: PixelIterator = .init(.covered(near.min[0], near.max[0], columns), row);
        while (it.next()) |pixel| alphas[@intCast(pixel.x - columns.start)] *= 1 - cast.caster.coverageAt(pixel.center)[0];
    }
};

/// An inset shadow, as `Record.insetShadow` holds one: the padding box outside
/// the hole, blurred (css-backgrounds-3 §shadow-shape), drawn as one less the
/// blurred hole, since a Gaussian's weights sum to one. A hole's corner takes
/// the mean of the two radii there, moved in by the spread.
const InsetShadow = struct {
    /// The border box, whose border surrounds the padding box.
    box: Quad,
    /// The hole, blurred, or null when it has no blur or no area.
    blurred: ?Shadow,
    /// The hole as a quad, with no blur.
    sharp: Quad,
    /// Whether the hole has no area, so that the shadow fills the padding
    /// box.
    is_closed: bool,
    color: Premultiplied,

    fn init(record: Record, offset: Point, scale: f32) InsetShadow {
        var cast = record.insetOf();
        // The hole's corners shrink from those the border box is drawn
        // with.
        cast.corner_radii = fitCorners(cast.corner_radii, .{ .w = cast.rect.w, .h = cast.rect.h });
        const hole = holeOf(cast);
        const shape: Record = .shadow(.{ .rect = hole.rect, .corner_radii = hole.radii, .blur = cast.blur, .color = cast.color });
        const hole_box: Box = .init(hole.rect, offset, scale);
        return .{
            .box = .init(record, .init(record.rect, offset, scale), scale),
            .blurred = Shadow.init(shape, hole_box, scale),
            .sharp = .init(shape, hole_box, scale),
            .is_closed = !(hole.rect.w > 0 and hole.rect.h > 0),
            .color = premultiply(record.color),
        };
    }

    /// A box inside the hole where the shadow draws nothing.
    fn empty(inset: *const InsetShadow) Box {
        if (inset.is_closed) return .{ .min = zero2, .max = zero2 };
        return if (inset.blurred) |*blurred| blurred.hole() else inset.sharp.hole();
    }

    fn colorAt(inset: InsetShadow, point: Vec2) Premultiplied {
        _, const inside = inset.box.coverageAt(point);
        if (inside <= 0) return @splat(0);
        const hole: f32 = if (inset.is_closed)
            0
        else if (inset.blurred) |blurred|
            blurred.alphaAt(point)
        else
            inset.sharp.coverageAt(point)[0];
        return inset.color * splat4(inside * (1 - hole));
    }

    /// The pixels of row `y` among `columns` that are in `empty`.
    fn clearRun(inset: *const InsetShadow, y: i32, columns: PixelRange) PixelRange {
        const clear = inset.empty();
        const row: PixelRange = .covered(clear.min[1], clear.max[1], .of(y, 1));
        return if (row.start == row.end) .of(columns.start, 0) else .covered(clear.min[0], clear.max[0], columns);
    }

    /// Turns `alphas`, those that the hole's blur gives the pixels `columns` of
    /// row `y`, into the shadow's.
    fn cutRow(inset: *const InsetShadow, y: i32, columns: PixelRange, alphas: []f32) void {
        const whole = inset.box.evenRun(y, columns);
        for (alphas) |*alpha| alpha.* = 1 - alpha.*;
        for ([_]PixelRange{ .{ .start = columns.start, .end = whole.start }, .{ .start = whole.end, .end = columns.end } }) |edge| {
            var it: PixelIterator = .init(edge, .of(y, 1));
            while (it.next()) |pixel| alphas[@intCast(pixel.x - columns.start)] *= inset.box.coverageAt(pixel.center)[1];
        }
    }
};

/// The hole of an inset shadow, in logical pixels: its padding box moved by
/// the offset and shrunk by the spread, with each corner's radius.
fn holeOf(cast: Record.InsetShadow) struct { rect: Rect, radii: geometry.Corners } {
    const rect = cast.rect;
    const w = cast.border_widths;
    const spread = cast.spread;
    const hole: Rect = .{
        .x = rect.x + w.left + cast.offset.x + spread,
        .y = rect.y + w.top + cast.offset.y + spread,
        .w = rect.w - w.left - w.right - 2 * spread,
        .h = rect.h - w.top - w.bottom - 2 * spread,
    };
    const r = cast.corner_radii;
    const edge = @min(rect.w - w.left - w.right, rect.h - w.top - w.bottom);
    return .{ .rect = hole, .radii = .{
        .top_left = holeRadius(r.top_left, w.left, w.top, edge, spread),
        .top_right = holeRadius(r.top_right, w.right, w.top, edge, spread),
        .bottom_right = holeRadius(r.bottom_right, w.right, w.bottom, edge, spread),
        .bottom_left = holeRadius(r.bottom_left, w.left, w.bottom, edge, spread),
    } };
}

/// The radius of a hole's corner whose border box has `radius` there, with
/// borders `across` and `down` wide and a padding box whose shorter side is
/// `edge`.
fn holeRadius(radius: f32, across: f32, down: f32, edge: f32, spread: f32) f32 {
    if (!(radius > 0)) return 0;
    return grownRadius(radius - (across + down) / 2, edge, -spread);
}

/// An approximation of the error function, gpui's `erf7`, good to about
/// one part in ten thousand.
fn erf7(value: f32) f32 {
    const x = std.math.clamp(value, -10, 10) * (2.0 / @sqrt(std.math.pi));
    const xx = x * x;
    const y = x + (0.24295 + (0.03395 + 0.0104 * xx) * xx) * (x * xx);
    return y / @sqrt(1 + y * y);
}

/// Along each axis, the most of a pixel that a rectangle of `half_size`
/// spans.
fn spanOf(half_size: Vec2) Vec2 {
    return std.math.clamp(half_size * @as(Vec2, @splat(2)), zero2, @as(Vec2, @splat(1)));
}

/// An estimate of the signed distance from a point to an ellipse, negative
/// inside: its implicit function over the length of its gradient, exact for a
/// circle and of slope one at any ellipse's edge, so the edge antialiases evenly.
fn ellipseDistance(from_center: Vec2, radii: Vec2) f32 {
    const k0 = length(from_center / radii);
    const k1 = length(from_center / (radii * radii));
    return k0 * (k0 - 1) / k1;
}

fn length(vector: Vec2) f32 {
    return @sqrt(@reduce(.Add, vector * vector));
}

/// A color as red, green, blue and alpha from 0 to 1, with the first three
/// already multiplied by the alpha.
const Premultiplied = @Vector(4, f32);

fn splat4(value: f32) Premultiplied {
    return @splat(value);
}

/// How many numbers a vector of the processor holds, and one where it holds
/// none.
const lanes_len = std.simd.suggestVectorLength(f32) orelse 1;
const Lanes = @Vector(lanes_len, f32);

/// `len` colors, one after another.
fn Colors(comptime len: usize) type {
    return @Vector(4 * len, f32);
}

/// Each of `numbers` once for each channel of a color.
inline fn perChannel(comptime len: usize, numbers: @Vector(len, f32)) Colors(len) {
    return @shuffle(f32, numbers, undefined, std.simd.iota(i32, 4 * len) / @as(@Vector(4 * len, i32), @splat(4)));
}

/// The alpha of each of `colors` in the place of its four channels.
inline fn alphasOf(comptime len: usize, colors: Colors(len)) Colors(len) {
    return @shuffle(f32, colors, undefined, std.simd.iota(i32, 4 * len) | @as(@Vector(4 * len, i32), @splat(3)));
}

/// Four bytes as four numbers from 0 to 1.
fn unit(bytes: [4]u8) @Vector(4, f32) {
    return bytesToUnits(4, bytes);
}

/// Bytes as numbers from 0 to 1.
inline fn bytesToUnits(comptime len: usize, bytes: [len]u8) @Vector(len, f32) {
    const channels: @Vector(len, f32) = @floatFromInt(@as(@Vector(len, u8), bytes));
    return channels / @as(@Vector(len, f32), @splat(255));
}

fn premultiply(color: Color) Premultiplied {
    return premultiplyUnit(unit(.{ color.r, color.g, color.b, color.a }));
}

/// Multiplies red, green and blue, from 0 to 1 with straight alpha, by the
/// alpha.
fn premultiplyUnit(straight: @Vector(4, f32)) Premultiplied {
    const alpha = straight[3];
    return .{ straight[0] * alpha, straight[1] * alpha, straight[2] * alpha, alpha };
}

/// One color over another: source over destination.
fn over(above: Premultiplied, below: Premultiplied) Premultiplied {
    return above + below * splat4(1 - above[3]);
}

/// Rounds each channel to the nearest of its 256 steps.
fn toBytes(color: Premultiplied) [4]u8 {
    return unitsToBytes(4, color);
}

/// Rounds each number from 0 to 1 to the nearest of its 256 steps.
inline fn unitsToBytes(comptime len: usize, units: @Vector(len, f32)) [len]u8 {
    const Units = @Vector(len, f32);
    const steps = std.math.clamp(units, @as(Units, @splat(0)), @as(Units, @splat(1))) * @as(Units, @splat(255));
    const rounded: @Vector(len, u8) = @round(steps);
    return rounded;
}

/// Divides red, green and blue by the alpha.
fn unpremultiply(pixel: [4]u8) [4]u8 {
    const alpha = pixel[3];
    if (alpha == 0) return @splat(0);
    var straight = pixel;
    for (straight[0..3]) |*channel| {
        const value = @as(f32, channel.*) * 255 / @as(f32, alpha);
        channel.* = @round(@min(value, 255));
    }
    return straight;
}

const testing = std.testing;
const Segment = @import("../scene.zig").Segment;

/// A placement that moves nothing and cuts nothing.
const everywhere: Placement = .{ .clip = .{ .w = 4096, .h = 4096 } };

/// Adds a segment that holds `records`, and an item that draws all of them
/// with `placement`.
fn place(scene: *Scene, placement: Placement, records: []const Record) !void {
    const gpa = testing.allocator;
    try scene.segments.ensureUnusedCapacity(gpa, 1);
    try scene.placements.ensureUnusedCapacity(gpa, 1);
    try scene.items.ensureUnusedCapacity(gpa, 1);
    var segment: Segment = .{};
    try segment.records.appendSlice(gpa, records);
    scene.items.appendAssumeCapacity(.{
        .segment = @intCast(scene.segments.items.len),
        .first = 0,
        .len = @intCast(records.len),
        .placement = @intCast(scene.placements.items.len),
    });
    scene.segments.appendAssumeCapacity(segment);
    scene.placements.appendAssumeCapacity(placement);
}

/// Adds texels to an atlas page, as the core does when it rasterizes.
fn addTexels(scene: *Scene, format: AtlasFormat, page: u16, rect: @import("../scene.zig").AtlasRect, texels: []const u8) !void {
    const gpa = testing.allocator;
    try scene.uploads.append(gpa, .{ .format = format, .page = page, .rect = rect, .start = @intCast(scene.upload_bytes.items.len) });
    try scene.upload_bytes.appendSlice(gpa, texels);
}

/// Draws `records` on a black image of `size` device pixels.
fn drawRecords(size: [2]u32, records: []const Record) !Renderer {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    try place(&scene, everywhere, records);
    return drawScene(size, &scene);
}

/// Draws all of a scene that a test changed by hand, as the core damages a
/// window whose every pixel changed.
fn drawAll(renderer: *Renderer, scene: *Scene) !void {
    scene.damage.clear();
    scene.damage.add(.{ .w = renderer.size[0], .h = renderer.size[1] });
    try renderer.draw(scene);
}

fn drawScene(size: [2]u32, scene: *const Scene) !Renderer {
    var renderer: Renderer = try .init(testing.allocator, testing.io, .headless, size);
    errdefer renderer.deinit();
    try renderer.draw(scene);
    return renderer;
}

fn pixelAt(renderer: *const Renderer, x: usize, y: usize) Color {
    const bytes = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

fn expectPixel(renderer: *const Renderer, x: usize, y: usize, expected: Color) !void {
    try testing.expectEqual(expected, pixelAt(renderer, x, y));
}

const black: Color = .rgb(0x000000);
const amber: Color = .rgb(0xc86400);
const teal: Color = .rgb(0x0a788c);

test "a quad fills its rectangle with its color and leaves the rest as the background" {
    var renderer = try drawRecords(.{ 40, 30 }, &.{
        .quad(.{ .rect = .{ .x = 10, .y = 8, .w = 20, .h = 12 }, .background = amber }),
    });
    defer renderer.deinit();

    try expectPixel(&renderer, 20, 14, amber);
    for ([_][2]usize{ .{ 10, 8 }, .{ 29, 8 }, .{ 10, 19 }, .{ 29, 19 } }) |inside| {
        try expectPixel(&renderer, inside[0], inside[1], amber);
    }
    for ([_][2]usize{ .{ 9, 14 }, .{ 30, 14 }, .{ 20, 7 }, .{ 20, 20 }, .{ 0, 0 }, .{ 39, 29 } }) |outside| {
        try expectPixel(&renderer, outside[0], outside[1], black);
    }
}

test "a pixel whose center is on a straight edge is half covered" {
    // The left edge passes through the centers of column 10, and the bottom
    // edge through the centers of row 20.
    var renderer = try drawRecords(.{ 40, 30 }, &.{
        .quad(.{ .rect = .{ .x = 10.5, .y = 8, .w = 20, .h = 12.5 }, .background = amber }),
    });
    defer renderer.deinit();

    try expectPixel(&renderer, 9, 14, black);
    try expectPixel(&renderer, 10, 14, .rgb(0x643200));
    try expectPixel(&renderer, 11, 14, amber);
    try expectPixel(&renderer, 20, 19, amber);
    try expectPixel(&renderer, 20, 20, .rgb(0x643200));
    try expectPixel(&renderer, 20, 21, black);
}

test "a quad thinner than a pixel covers no more than its area" {
    var renderer = try drawRecords(.{ 40, 30 }, &.{
        // Half a pixel wide, inside column 10.
        .quad(.{ .rect = .{ .x = 10.25, .y = 4, .w = 0.5, .h = 20 }, .background = amber }),
        // Half a pixel wide and ending half way down row 4 of column 20.
        .quad(.{ .rect = .{ .x = 20.25, .y = 4.5, .w = 0.5, .h = 20 }, .background = amber }),
    });
    defer renderer.deinit();

    try expectPixel(&renderer, 9, 10, black);
    try expectPixel(&renderer, 10, 10, .rgb(0x643200));
    try expectPixel(&renderer, 11, 10, black);
    try expectPixel(&renderer, 20, 4, .rgb(0x321900));
    try expectPixel(&renderer, 20, 10, .rgb(0x643200));
}

test "where a border ends at an antialiased side, each color covers its share of the pixel" {
    // The left side lies a quarter of a pixel into column 4, and the top of
    // the border half way down row 21.
    var renderer = try drawRecords(.{ 50, 30 }, &.{
        .quad(.{
            .rect = .{ .x = 4.25, .y = 4, .w = 39.5, .h = 20 },
            .background = .rgb(0x408000),
            .border_color = .rgb(0x0080c0),
            .border_widths = .{ .bottom = 2.5 },
        }),
    });
    defer renderer.deinit();

    // Three quarters of column 4 is inside the quad, and of that, row 21
    // is half background and half border.
    try expectPixel(&renderer, 4, 10, .rgb(0x306000));
    try expectPixel(&renderer, 4, 21, .rgb(0x186048));
    try expectPixel(&renderer, 4, 22, .rgb(0x006090));
}

test "an edge between two pixel centers covers each pixel by its distance" {
    // The left edge is a quarter of a pixel past the centers of column 10,
    // and the right edge a quarter of a pixel short of those of column 30.
    var renderer = try drawRecords(.{ 40, 30 }, &.{
        .quad(.{ .rect = .{ .x = 10.75, .y = 8, .w = 19.5, .h = 12 }, .background = amber }),
    });
    defer renderer.deinit();

    try expectPixel(&renderer, 9, 14, black);
    try expectPixel(&renderer, 10, 14, .rgb(0x321900));
    try expectPixel(&renderer, 11, 14, amber);
    try expectPixel(&renderer, 29, 14, amber);
    try expectPixel(&renderer, 30, 14, .rgb(0x321900));
    try expectPixel(&renderer, 31, 14, black);
}

test "a point outside a rounded corner has the background" {
    var renderer = try drawRecords(.{ 60, 60 }, &.{
        .quad(.{ .rect = .{ .x = 10, .y = 10, .w = 40, .h = 40 }, .background = amber, .corner_radii = .all(12) }),
    });
    defer renderer.deinit();

    // Inside the rectangle and outside the arc, in each corner.
    for ([_][2]usize{ .{ 11, 11 }, .{ 48, 11 }, .{ 48, 48 }, .{ 11, 48 } }) |outside| {
        try expectPixel(&renderer, outside[0], outside[1], black);
    }
    // The arc crosses the diagonal 3.5 pixels in from the corner.
    for ([_][2]usize{ .{ 15, 15 }, .{ 44, 15 }, .{ 44, 44 }, .{ 15, 44 } }) |inside| {
        try expectPixel(&renderer, inside[0], inside[1], amber);
    }
    try expectPixel(&renderer, 30, 10, amber);
    try expectPixel(&renderer, 10, 30, amber);
}

test "a rounded corner is antialiased along its arc" {
    var renderer = try drawRecords(.{ 60, 60 }, &.{
        .quad(.{ .rect = .{ .x = 10, .y = 10, .w = 40, .h = 40 }, .background = .rgb(0xffffff), .corner_radii = .all(12) }),
    });
    defer renderer.deinit();

    // The arc's center is at (22, 22). The center of pixel (11, 16) is
    // 11.85 from it, 0.15 short of the edge, so the quad covers 0.65 of it.
    try expectPixel(&renderer, 11, 16, .rgb(0xa5a5a5));
    // The center of pixel (13, 13) is 12.02 from it, which leaves 0.48.
    try expectPixel(&renderer, 13, 13, .rgb(0x7a7a7a));
}

test "a border is drawn in its color inside the edge, over the background" {
    var renderer = try drawRecords(.{ 40, 40 }, &.{
        .quad(.{
            .rect = .{ .x = 5, .y = 5, .w = 30, .h = 30 },
            .background = amber,
            .border_color = teal,
            .border_widths = .all(3),
        }),
    });
    defer renderer.deinit();

    for ([_][2]usize{ .{ 5, 20 }, .{ 7, 20 }, .{ 34, 20 }, .{ 32, 20 }, .{ 20, 5 }, .{ 20, 7 }, .{ 20, 34 }, .{ 6, 6 } }) |border| {
        try expectPixel(&renderer, border[0], border[1], teal);
    }
    for ([_][2]usize{ .{ 8, 20 }, .{ 31, 20 }, .{ 20, 8 }, .{ 20, 31 }, .{ 20, 20 } }) |background| {
        try expectPixel(&renderer, background[0], background[1], amber);
    }
    try expectPixel(&renderer, 4, 20, black);
}

test "a translucent border lets the background show through it" {
    var renderer = try drawRecords(.{ 20, 20 }, &.{
        .quad(.{
            .rect = .{ .x = 2, .y = 2, .w = 16, .h = 16 },
            .background = .rgb(0x000064),
            .border_color = .rgba(0xc8000033),
            .border_widths = .all(2),
        }),
    });
    defer renderer.deinit();

    // A fifth of the border's red over four fifths of the background's blue.
    try expectPixel(&renderer, 2, 10, .rgb(0x280050));
    try expectPixel(&renderer, 10, 10, .rgb(0x000064));
}

test "a double side as wide as its box shows both its lines, across from its own edge" {
    const across: Rect = .{ .x = 4, .y = 2, .w = 6, .h = 16 };
    const down: Rect = .{ .x = 2, .y = 4, .w = 16, .h = 6 };
    const cases = [_]struct { style.BorderStyles, geometry.Edges, Rect }{
        .{ .{ .left = .double }, .{ .left = 6 }, across }, .{ .{ .right = .double }, .{ .right = 6 }, across },
        .{ .{ .top = .double }, .{ .top = 6 }, down },     .{ .{ .bottom = .double }, .{ .bottom = 6 }, down },
    };
    const ink: Color = .rgb(0xc86432);
    for (cases) |case| {
        const styles, const widths, const rect = case;
        var renderer = try drawRecords(.{ 20, 20 }, &.{.styledQuad(.{ .rect = rect, .border_color = ink, .border_widths = widths }, styles)});
        defer renderer.deinit();
        for ([_]Color{ ink, ink, black, black, ink, ink }, 4..) |expected, at| {
            if (rect.w == 6) try expectPixel(&renderer, at, 10, expected) else try expectPixel(&renderer, 10, at, expected);
        }
    }
}

test "a border's inner edge is antialiased" {
    // The border is 2.5 wide, so its inner edge passes through the centers
    // of column 4.
    var renderer = try drawRecords(.{ 20, 20 }, &.{
        .quad(.{
            .rect = .{ .x = 2, .y = 2, .w = 16, .h = 16 },
            .background = .rgb(0x000000),
            .border_color = .rgb(0xc86432),
            .border_widths = .all(2.5),
        }),
    });
    defer renderer.deinit();

    try expectPixel(&renderer, 3, 10, .rgb(0xc86432));
    try expectPixel(&renderer, 4, 10, .rgb(0x643219));
    try expectPixel(&renderer, 5, 10, .rgb(0x000000));
}

test "each corner takes its own radius and each side its own border width" {
    var renderer = try drawRecords(.{ 120, 120 }, &.{
        .quad(.{
            .rect = .{ .x = 10, .y = 10, .w = 100, .h = 100 },
            .background = amber,
            .border_color = teal,
            .corner_radii = .{ .top_left = 10, .top_right = 20, .bottom_right = 30, .bottom_left = 40 },
            .border_widths = .{ .top = 2, .right = 4, .bottom = 6, .left = 8 },
        }),
    });
    defer renderer.deinit();

    // An arc of radius r crosses its corner's diagonal 0.29 r in from the
    // corner. Each pair below is a pixel outside the arc, which the next
    // smaller radius would cover, and a pixel inside it, which the next
    // larger radius would leave out.
    try expectPixel(&renderer, 10 + 1, 10 + 1, black);
    try expectPixel(&renderer, 10 + 4, 10 + 4, teal);
    try expectPixel(&renderer, 109 - 4, 10 + 4, black);
    try expectPixel(&renderer, 109 - 7, 10 + 7, teal);
    try expectPixel(&renderer, 109 - 7, 109 - 7, black);
    try expectPixel(&renderer, 109 - 10, 109 - 10, teal);
    try expectPixel(&renderer, 10 + 10, 109 - 10, black);
    try expectPixel(&renderer, 10 + 13, 109 - 13, teal);

    // Along the middle of each side, the border is as wide as that side's
    // width and the background starts right after it.
    try expectPixel(&renderer, 60, 10 + 1, teal);
    try expectPixel(&renderer, 60, 10 + 2, amber);
    try expectPixel(&renderer, 109 - 3, 60, teal);
    try expectPixel(&renderer, 109 - 4, 60, amber);
    try expectPixel(&renderer, 60, 109 - 5, teal);
    try expectPixel(&renderer, 60, 109 - 6, amber);
    try expectPixel(&renderer, 10 + 7, 60, teal);
    try expectPixel(&renderer, 10 + 8, 60, amber);
}

test "where two border widths differ, the border's inner corner is a quarter of an ellipse" {
    var renderer = try drawRecords(.{ 80, 80 }, &.{
        .quad(.{
            .rect = .{ .x = 10, .y = 10, .w = 60, .h = 60 },
            .background = amber,
            .border_color = teal,
            .corner_radii = .all(20),
            .border_widths = .{ .left = 2, .top = 10 },
        }),
    });
    defer renderer.deinit();

    // The outer arc has its center at (30, 30). The inner edge is an
    // ellipse around the same center that reaches 18 to the left and 10 up.
    // This pixel is outside the ellipse, and inside the circle that a left
    // border on every side would leave.
    try expectPixel(&renderer, 15, 21, teal);
    // This one is inside the ellipse, and outside the circle that a top
    // border on every side would leave.
    try expectPixel(&renderer, 20, 25, amber);
}

test "a side with no border shows none of the border's color" {
    var renderer = try drawRecords(.{ 30, 30 }, &.{
        .quad(.{
            .rect = .{ .x = 5, .y = 5, .w = 20, .h = 20 },
            .background = amber,
            .border_color = teal,
            .border_widths = .{ .left = 4 },
        }),
    });
    defer renderer.deinit();

    try expectPixel(&renderer, 5, 15, teal);
    try expectPixel(&renderer, 8, 15, teal);
    try expectPixel(&renderer, 9, 15, amber);
    try expectPixel(&renderer, 24, 15, amber);
    try expectPixel(&renderer, 15, 5, amber);
    try expectPixel(&renderer, 15, 24, amber);
}

test "a half covered pixel on a side with no border has only the background's color" {
    // The right edge passes through the centers of column 24.
    var renderer = try drawRecords(.{ 30, 30 }, &.{
        .quad(.{
            .rect = .{ .x = 5, .y = 5, .w = 19.5, .h = 20 },
            .background = amber,
            .border_color = teal,
            .border_widths = .{ .left = 4 },
        }),
    });
    defer renderer.deinit();

    try expectPixel(&renderer, 23, 15, amber);
    try expectPixel(&renderer, 24, 15, .rgb(0x643200));
    try expectPixel(&renderer, 25, 15, black);
}

test "a radius larger than half the shorter side makes a pill" {
    var renderer = try drawRecords(.{ 60, 30 }, &.{
        .quad(.{ .rect = .{ .x = 5, .y = 5, .w = 50, .h = 20 }, .background = amber, .corner_radii = .all(1000) }),
    });
    defer renderer.deinit();

    // The ends are half circles of radius 10 around (15, 15) and (45, 15).
    try expectPixel(&renderer, 6, 14, amber);
    try expectPixel(&renderer, 53, 15, amber);
    try expectPixel(&renderer, 30, 5, amber);
    try expectPixel(&renderer, 30, 24, amber);
    try expectPixel(&renderer, 7, 7, black);
    try expectPixel(&renderer, 52, 22, black);
}

test "radii that overlap along a side shrink together, by the side over their sum" {
    // On the left side 30 and 20 add up to 50 on a side of 40, so each
    // radius takes four fifths of itself, as css-backgrounds-3
    // §corner-overlap says: 24 at the top left and 16 at the bottom left.
    var renderer = try drawRecords(.{ 120, 60 }, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 100, .h = 40 }, .background = amber, .corner_radii = .{ .top_left = 30, .bottom_left = 20 } }),
    });
    defer renderer.deinit();

    // The center of pixel (6, 6) is 24.75 from (24, 24), past the curve,
    // and inside the curve of 20 that a clamp at half the side would give.
    try expectPixel(&renderer, 6, 6, black);
    try expectPixel(&renderer, 8, 8, amber);
    // The bottom left curve is 16 around (16, 24).
    try expectPixel(&renderer, 3, 36, black);
    try expectPixel(&renderer, 5, 34, amber);
}

test "a corner rounder than half a side keeps its curve past the middle of the side" {
    // 30 on a side of 40 overlaps nothing, so it stays 30, around (30, 30).
    var renderer = try drawRecords(.{ 120, 60 }, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 100, .h = 40 }, .background = amber, .corner_radii = .{ .top_left = 30 } }),
    });
    defer renderer.deinit();

    // Below the middle of the left side the curve still cuts: the center
    // of pixel (0, 21) is 30.7 from (30, 30).
    try expectPixel(&renderer, 0, 21, black);
    try expectPixel(&renderer, 2, 21, amber);
    // Past the curve's box the bottom left corner is square.
    try expectPixel(&renderer, 0, 39, amber);
    try expectPixel(&renderer, 99, 39, amber);
}

/// Whether the pixel is a gray within a step of `level`.
fn expectGray(renderer: *const Renderer, x: usize, y: usize, level: u8) !void {
    const pixel = pixelAt(renderer, x, y);
    try testing.expect(pixel.r == pixel.g and pixel.g == pixel.b);
    try testing.expect(@abs(@as(i16, pixel.r) - level) <= 1);
}

/// The coverage of `Quad.Rectangle.coverageNear`, by its rules alone: no
/// pixel is answered before each corner near it was looked at.
fn coverageByCorners(rectangle: Quad.Rectangle, from_center: Vec2, corners: [4]Vec2) f32 {
    const edges = @abs(from_center) - rectangle.half_size;
    var distance = @reduce(.Max, edges);
    var is_curved = false;
    for (nearCorners(from_center)) |corner| {
        const radii = corners[corner];
        const from_arc_center = cornerSign(corner) * from_center - rectangle.half_size + radii;
        if (!(@reduce(.Min, radii) > 0 and @reduce(.Min, from_arc_center) > 0)) continue;
        distance = @max(distance, ellipseDistance(from_arc_center, radii));
        is_curved = true;
    }
    if (is_curved) return std.math.clamp(0.5 - distance, 0, rectangle.limit);
    const along = std.math.clamp(@as(Vec2, @splat(0.5)) - edges, zero2, spanOf(rectangle.half_size));
    return along[0] * along[1];
}

/// The color a quad gives the pixel centered on `point`, with its corners
/// worked out for that pixel from its radii and the widths of its border.
fn colorByCorners(quad: Quad, point: Vec2) Premultiplied {
    var outer_radii: [4]Vec2 = undefined;
    for (&outer_radii, quad.radii) |*corner, radius| corner.* = @splat(radius);
    const top, const right, const bottom, const left = quad.border_widths;
    var inner_radii: [4]Vec2 = undefined;
    for (&inner_radii, quad.radii, [4]Vec2{ .{ left, top }, .{ right, top }, .{ right, bottom }, .{ left, bottom } }) |*corner, radius, widths| {
        corner.* = @max(@as(Vec2, @splat(radius)) - widths, zero2);
    }
    inner_radii = fitEllipses(inner_radii, quad.inner.half_size * @as(Vec2, @splat(2)));
    const outer = coverageByCorners(quad.outer, point - quad.outer.center, outer_radii);
    const inner = @min(outer, coverageByCorners(quad.inner, point - quad.inner.center, inner_radii));
    return quad.background * splat4(inner) + quad.band * splat4(outer - inner);
}

test "a quad of any size, place, radii and border draws each pixel as working its corners out for that pixel does" {
    const gpa = testing.allocator;
    const side = 40;
    var prng: std.Random.DefaultPrng = .init(5);
    const random = prng.random();
    var inside: u32 = 0;
    for (0..160) |round| {
        const scale: f32 = ([_]f32{ 1, 1.25, 2 })[round % 3];
        // A quarter of the quads have no radius and a quarter no border, and
        // some of the radii and the widths are longer than the quad is.
        const roundness: f32 = if (random.uintLessThan(u8, 4) == 0) 0 else random.float(f32) * 24;
        const width: f32 = if (random.uintLessThan(u8, 4) == 0) 0 else random.float(f32) * 9;
        const record: Record = .quad(.{
            .rect = .{
                .x = random.float(f32) * 8,
                .y = random.float(f32) * 8,
                .w = random.float(f32) * side / scale,
                .h = random.float(f32) * side / scale,
            },
            // Half of the quads are opaque.
            .background = .rgba(random.int(u32) | @as(u32, if (round % 2 == 0) 0xff else 0)),
            .border_color = .rgba(random.int(u32)),
            .border_widths = .{ .top = random.float(f32) * width, .right = width, .bottom = random.float(f32) * width, .left = random.float(f32) * width },
            .corner_radii = .{ .top_left = roundness, .top_right = random.float(f32) * roundness, .bottom_right = random.float(f32) * roundness, .bottom_left = 0 },
        });
        errdefer std.debug.print("quad {d} at scale {d}: {any}\n", .{ round, scale, record });
        var scene: Scene = .empty;
        defer scene.deinit(gpa);
        scene.scale = scale;
        scene.background = .rgb(0x336699);
        try place(&scene, everywhere, &.{record});
        var renderer = try drawScene(.{ side, side }, &scene);
        defer renderer.deinit();

        const quad: Quad = .init(record, .init(record.rect, .{}, scale), scale);
        const ground = unit(toBytes(premultiply(scene.background)));
        for (0..side) |y| for (0..side) |x| {
            const point: Vec2 = .{ @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5 };
            const expected = toBytes(over(colorByCorners(quad, point), ground));
            try testing.expectEqual(expected, renderer.pixels()[(y * side + x) * 4 ..][0..4].*);
            inside += @intFromBool(@reduce(.And, @abs(point - quad.inner.center) < quad.inner.half_size));
        };
    }
    try testing.expect(inside > 10_000);
}

test "a picture of any size, tilt and roundness in a plane covers each pixel as measuring it does, and most of them unmeasured" {
    const side = 60;
    const area: PixelIterator = .init(.of(0, side), .of(0, side));
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();
    var covered: u32 = 0;
    var measured: u32 = 0;
    var clear: u32 = 0;
    var known: u32 = 0;
    for (0..400) |round| {
        const ends: Rect = .{ .x = random.float(f32) * 9, .y = random.float(f32) * 9, .w = random.float(f32) * 120, .h = random.float(f32) * 120 };
        // A box of its own cuts every other picture and rounds it, by a
        // radius of 0 in some corners.
        const inset = random.float(f32) * 8 - 4;
        const cut: Rect = .{ .x = ends.x + inset, .y = ends.y, .w = @max(ends.w - inset, 0), .h = ends.h };
        var radii: [4]u16 = @splat(0);
        if (round % 2 == 0) for (&radii) |*radius| {
            radius.* = if (random.boolean()) 0 else @trunc(random.float(f32) * 50 * Record.fixed_steps);
        };
        var shape: PictureShape = .init(ends, cut, radii);
        // Every third is a piece, with another to its left and one below it.
        if (round % 3 == 0) {
            shape.piece.min[0] = ends.x + random.float(f32) * ends.w / 2;
            shape.piece.max[1] = ends.y + ends.h - random.float(f32) * ends.h / 2;
        }
        const back = turnedPlane(random, ends, side);
        const rows = shape.rows(back, area);
        errdefer std.debug.print("picture {d}: {any} by {any}\n", .{ round, shape, back });
        const is_known = rows.shown != null and rows.whole != null;
        known += @intFromBool(is_known);
        for (0..side) |line| {
            const y: i32 = @intCast(line);
            const shown, const whole = rows.at(y, area.columns);
            try testing.expect(shown.start <= whole.start and whole.start <= whole.end and whole.end <= shown.end);
            var it: PixelIterator = .init(area.columns, .of(y, 1));
            while (it.next()) |pixel| {
                const coverage = if (planeAt(back, pixel.center)) |local| shape.coverageAt(local) else 0;
                covered += @intFromBool(is_known and coverage > 0);
                if (pixel.x >= whole.start and pixel.x < whole.end) {
                    try testing.expectEqual(1, coverage);
                } else if (pixel.x < shown.start or pixel.x >= shown.end) {
                    try testing.expectEqual(0, coverage);
                    clear += 1;
                } else measured += @intFromBool(is_known);
            }
        }
    }
    try testing.expect(known > 200 and clear > 300_000);
    try testing.expect(measured < covered);
}

/// The map from the screen to a plane that holds the middle of `rect` in the
/// middle of a screen of `side`, at any turn, and close enough to the viewer
/// that some planes run behind it. One in sixteen is seen from its edge.
fn turnedPlane(random: std.Random, rect: Rect, side: f32) space.Homography {
    const turn: space.Mat4 = if (random.uintLessThan(u32, 16) == 0) .rotationX(std.math.pi / 2.0) else .rotation(.{ .x = random.float(f32) - 0.5, .y = random.float(f32) - 0.5, .z = random.float(f32) - 0.5 }, random.float(f32) * std.math.tau);
    const middle: space.Mat4 = .translation(.{ .x = -rect.x - rect.w / 2, .y = -rect.y - rect.h / 2, .z = 0 });
    const placed = space.Mat4.translation(.{ .x = side / 2, .y = side / 2, .z = 0 }).times(.perspective(60 + random.float(f32) * 300)).times(turn).times(middle);
    return space.Homography.of(placed).inverse();
}

test "a quad, a gradient or a shadow in a plane has the color that measuring it gives where nothing measures it, for any border, radius and tilt" {
    const side = 60;
    const area: PixelIterator = .init(.of(0, side), .of(0, side));
    var prng: std.Random.DefaultPrng = .init(11);
    const random = prng.random();
    var known: std.enums.EnumArray(enum { quad, gradient, ramp, cut_ramp, sharp_inset, blurred_inset, cast }, [2]u32) = .initFill(@splat(0));
    for (0..1400) |round| {
        const rect: Rect = .{ .x = random.float(f32) * 9, .y = random.float(f32) * 9, .w = random.float(f32) * 120, .h = random.float(f32) * 120 };
        var lengths: [8]f32 = undefined;
        for (lengths[0..4]) |*radius| radius.* = if (random.boolean()) 0 else random.float(f32) * 40;
        for (lengths[4..]) |*width| width.* = if (random.boolean()) 0 else random.float(f32) * 20;
        const radii: geometry.Corners = .{ .top_left = lengths[0], .top_right = lengths[1], .bottom_right = lengths[2], .bottom_left = lengths[3] };
        const widths: geometry.Edges = .{ .top = lengths[4], .right = lengths[5], .bottom = lengths[6], .left = lengths[7] };
        const offset: Point = .{ .x = random.float(f32) * 8, .y = random.float(f32) * 8 - 4 };
        const back = turnedPlane(random, rect, side);
        const opacity = splat4(random.float(f32));
        const box: Box = .init(rect, .{}, 1);
        const kind: @TypeOf(known).Key = @fromBackingInt(@intCast(round % @TypeOf(known).len));
        errdefer std.debug.print("{t} {d}: {any} with {any} by {any}\n", .{ kind, round, rect, lengths, back });
        const counts = switch (kind) {
            .quad => counts: {
                const quad: Projected = .init(.quad(.{ .rect = rect, .corner_radii = radii, .border_widths = widths, .background = amber, .border_color = .rgba(0x20406080) }));
                const painter: QuadPainter = .{ .quad = &quad, .opacity = opacity };
                break :counts try unmeasured(&painter, quad.rows(back, area), back, area, 0);
            },
            .gradient => counts: {
                const record: Record = .gradient(.{ .rect = rect, .corner_radii = radii, .border_widths = widths, .border_color = .rgba(0x20406080) }, .{ .angle = 30, .from = amber, .to = .rgba(0x10203040) });
                const quad: Projected = .init(record);
                const painter: GradientPainter = .{ .quad = &quad, .gradient = .init(record, box, 1), .opacity = opacity };
                break :counts try unmeasured(&painter, quad.rows(back, area), back, area, 0);
            },
            .ramp, .cut_ramp => counts: {
                const record: Record = .ramp(rect, radii, .{
                    .shape = .linear,
                    .extends_before = true,
                    .origin = .{},
                    .size = .{ rect.w, rect.h },
                    .angle = 30,
                    .range = .{ 0, 0.5 },
                    .from = amber,
                    .to = .rgba(0x10203040),
                    .cut = if (kind == .ramp) null else .{
                        .corner = .top_left,
                        .radius = lengths[0],
                        .reach = .{ random.float(f32) * 9, random.float(f32) * 9 },
                        .seams = .{ .right = random.boolean(), .bottom = random.boolean() },
                    },
                });
                const painter: RampPainter = .{ .shape = .init(record, box, 1), .span = .init(record, box, 1), .opacity = opacity };
                break :counts try unmeasured(&painter, painter.shape.rows(back, area), back, area, 0);
            },
            .sharp_inset, .blurred_inset => counts: {
                const blur = if (kind == .sharp_inset) 0 else random.float(f32) * 12;
                const painter: InsetPainter = .init(.insetShadow(.{ .rect = rect, .corner_radii = radii, .border_widths = widths, .blur = blur, .spread = random.float(f32) * 8 - 2, .offset = offset, .color = amber }), opacity);
                // A blur is as good as gone in its hole.
                break :counts try unmeasured(&painter, painter.rows(back, area), back, area, if (kind == .sharp_inset) 0 else 1e-4);
            },
            .cast => counts: {
                const shadow: Projected = .init(.quad(.{ .rect = .{ .x = rect.x + offset.x, .y = rect.y + offset.y, .w = rect.w, .h = rect.h }, .corner_radii = radii, .background = amber }));
                const painter: CastPainter = .{ .caster = .init(.quad(.{ .rect = rect, .corner_radii = radii })), .blurred = null, .sharp = &shadow, .opacity = opacity };
                break :counts try unmeasured(&painter, painter.rows(back, area), back, area, 0);
            },
        };
        for (known.getPtr(kind), counts) |*sum, count| sum.* += count;
    }
    for (std.enums.values(@TypeOf(known).Key)) |kind| {
        const whole, const empty = known.get(kind);
        errdefer std.debug.print("{t}: {d} whole and {d} empty\n", .{ kind, whole, empty });
        try testing.expect(whole > 10_000 and (empty > 100_000 or kind == .cast));
    }
}

/// How many pixels of `area` the `rows` of `painter` take as covered whole and
/// as empty. Fails where one has another color than `painter` measures there,
/// up to `tolerance`.
fn unmeasured(painter: anytype, rows: PlaneRows, back: space.Homography, area: PixelIterator, tolerance: f32) ![2]u32 {
    var counts: [2]u32 = @splat(0);
    var it = area;
    while (it.next()) |pixel| {
        const shown, const whole = rows.at(pixel.y, area.columns);
        const is_whole = pixel.x >= whole.start and pixel.x < whole.end;
        if (!is_whole and pixel.x >= shown.start and pixel.x < shown.end) continue;
        counts[@intFromBool(!is_whole)] += 1;
        const point = pointAt(back, pixel.center);
        const taken = if (is_whole) painter.wholeAt(point) orelse splat4(0) else splat4(0);
        if (is_whole) if (painter.even()) |even| try testing.expectEqual(even, taken);
        const measured = if (planeAt(back, pixel.center)) |local| painter.colorAt(local) orelse splat4(0) else splat4(0);
        try testing.expect(@reduce(.And, @abs(measured - taken) <= splat4(tolerance)));
    }
    return counts;
}

test "a gradient of any kind drawn several pixels at once has the colors of one measured a pixel at a time, over an image, in a group and under curves" {
    const size = [2]u32{ 67, 12 };
    var several = try drawRecords(size, &.{});
    defer several.deinit();
    var measured = try drawRecords(size, &.{});
    defer measured.deinit();
    for ([_]*Renderer{ &several, &measured }) |renderer| try Target.addTexture(renderer, .{ .x = 3, .y = 2, .w = 61, .h = 9 });
    var prng: std.Random.DefaultPrng = .init(23);
    const random = prng.random();
    var whole: std.enums.EnumArray(Target, u32) = .initFill(0);
    for (0..1200) |round| {
        const target: Target = @fromBackingInt(@intCast(round % @TypeOf(whole).len));
        target.set(random, .{ &several, &measured });
        const record = anyGradient(random);
        const scale: f32 = if (random.boolean()) 1 else 1.5;
        const placement: Placement = .{ .clip = everywhere.clip, .opacity = if (random.boolean()) 1 else random.float(f32) };
        errdefer std.debug.print("{t} {d}: {any} at scale {d}\n", .{ target, round, record, scale });
        if (target == .curves) try several.drawPieces(record, placement, scale) else several.drawRecord(record, placement, scale);
        const box: Box = .init(record.rect, .{}, scale);
        const area = measured.pixelsInside(box.grown(0.5), .init(placement.clip, .{}, scale));
        whole.getPtr(target).* += if (record.isRamp())
            blendEach(&measured, &FilledSpan{ .shape = .init(record, box, scale), .gradient = .init(record, box, scale) }, splat4(placement.opacity), area)
        else
            blendEach(&measured, &FilledQuad{ .quad = .init(record, box, scale), .gradient = .init(record, box, scale) }, splat4(placement.opacity), area);
        try testing.expectEqualSlices(u8, measured.image, several.image);
        try testing.expectEqualSlices(effects.Color, measured.scratch.items, several.scratch.items);
    }
    for (whole.values) |count| try testing.expect(count > 20_000);
}

test "a quad of any kind drawn a run at a time has the colors of one measured a pixel at a time, over an image, in a group and under curves" {
    const size = [2]u32{ 67, 12 };
    var by_runs = try drawRecords(size, &.{});
    defer by_runs.deinit();
    var measured = try drawRecords(size, &.{});
    defer measured.deinit();
    for ([_]*Renderer{ &by_runs, &measured }) |renderer| try Target.addTexture(renderer, .{ .x = 3, .y = 2, .w = 61, .h = 9 });
    var prng: std.Random.DefaultPrng = .init(41);
    const random = prng.random();
    var even: std.enums.EnumArray(Target, u32) = .initFill(0);
    for (0..1200) |round| {
        const target: Target = @fromBackingInt(@intCast(round % @TypeOf(even).len));
        target.set(random, .{ &by_runs, &measured });
        const record = anyQuad(random);
        const scale: f32 = if (random.boolean()) 1 else 1.5;
        const placement: Placement = .{ .clip = everywhere.clip, .opacity = if (random.boolean()) 1 else random.float(f32) };
        errdefer std.debug.print("{t} {d}: {any} at scale {d}\n", .{ target, round, record, scale });
        by_runs.drawRecord(record, placement, scale);
        const box: Box = .init(record.rect, .{}, scale);
        const quad: Quad = .init(record, box, scale);
        var it = measured.pixelsInside(box.grown(0.5), .init(placement.clip, .{}, scale));
        while (it.next()) |pixel| {
            measured.blend(pixel, quad.colorAt(pixel.center) * splat4(placement.opacity));
            const run = measured.uncutRun(pixel.y, quad.evenRun(pixel.y, it.columns));
            even.getPtr(target).* += @intFromBool(pixel.x >= run.start and pixel.x < run.end);
        }
        try testing.expectEqualSlices(u8, measured.image, by_runs.image);
        try testing.expectEqualSlices(effects.Color, measured.scratch.items, by_runs.scratch.items);
    }
    for (even.values) |count| try testing.expect(count > 20_000);
}

/// A quad of any place, size, roundness and border, whose background is clear,
/// opaque or between.
fn anyQuad(random: std.Random) Record {
    var radii: [4]f32 = undefined;
    for (&radii) |*radius| radius.* = if (random.boolean()) 0 else random.float(f32) * 6;
    const background = random.int(u32);
    return .quad(.{
        .rect = .{ .x = random.float(f32) * 24 - 8, .y = random.float(f32) * 8 - 6, .w = 2 + random.float(f32) * 70, .h = 2 + random.float(f32) * 16 },
        .corner_radii = .{ .top_left = radii[0], .top_right = radii[1], .bottom_right = radii[2], .bottom_left = radii[3] },
        .border_widths = .all(if (random.boolean()) 0 else random.float(f32) * 3),
        .border_color = .rgba(random.int(u32)),
        .background = switch (random.uintLessThan(u32, 4)) {
            0 => .rgba(0),
            1 => .rgba(background | 0xff),
            else => .rgba(background),
        },
    });
}

/// Where a test draws the same records with two renderers.
const Target = enum {
    /// The image of the window.
    image,
    /// The texture of an open group.
    group,
    /// The image, under two rounded clips.
    curves,

    /// Gives `renderer` the texture of a group that covers `bounds`.
    fn addTexture(renderer: *Renderer, bounds: PixelRect) !void {
        const gpa = testing.allocator;
        const texture = try renderer.scratch.addManyAsSlice(gpa, @as(usize, bounds.w) * bounds.h);
        const layer: effects.Layer = .{ .x = @intCast(bounds.x), .y = @intCast(bounds.y), .width = bounds.w, .height = bounds.h, .pixels = texture };
        try renderer.kept.append(gpa, .{ .segment = 0, .record = 0, .stamp = 0, .bounds = bounds, .layer = layer, .mask = layer });
        try renderer.open_groups.ensureTotalCapacity(gpa, 1);
        try renderer.cuts.ensureTotalCapacity(gpa, 2);
    }

    /// Makes both renderers draw here next, over the same random colors.
    fn set(target: Target, random: std.Random, renderers: [2]*Renderer) void {
        random.bytes(renderers[0].image);
        for (renderers[0].scratch.items) |*color| color.* = premultiplyUnit(.{ random.float(f32), random.float(f32), random.float(f32), random.float(f32) });
        @memcpy(renderers[1].image, renderers[0].image);
        @memcpy(renderers[1].scratch.items, renderers[0].scratch.items);
        const curves = [2]ClipCurve{ anyCurve(random), anyCurve(random) };
        for (renderers) |renderer| {
            renderer.open_groups.clearRetainingCapacity();
            renderer.cuts.clearRetainingCapacity();
            switch (target) {
                .image => {},
                .group => renderer.open_groups.appendAssumeCapacity(.{ .kept = 0, .placement = everywhere, .curve = Curve.none, .group = undefined, .was_kept = false }),
                .curves => renderer.cuts.appendSliceAssumeCapacity(&curves),
            }
        }
    }
};

/// Blends each pixel of `area` that `shape` measures, and returns how many of
/// them `drawFilled` takes as covered whole and cut by no curve.
fn blendEach(renderer: *Renderer, shape: anytype, opacity: Premultiplied, area: PixelIterator) u32 {
    var whole: u32 = 0;
    var it = area;
    while (it.next()) |pixel| {
        renderer.blend(pixel, shape.colorAt(pixel.center) * opacity);
        const run = renderer.uncutRun(pixel.y, shape.wholeRun(pixel.y, area.columns));
        whole += @intFromBool(pixel.x >= run.start and pixel.x < run.end);
    }
    return whole;
}

test "a shadow of any kind drawn a row at a time has the colors of one measured a pixel at a time, over an image, in a group and under curves" {
    // Wider than the columns that share their numbers at once.
    const size = [2]u32{ ShadowRows.most + 40, 14 };
    var by_rows = try drawRecords(size, &.{});
    defer by_rows.deinit();
    var measured = try drawRecords(size, &.{});
    defer measured.deinit();
    for ([_]*Renderer{ &by_rows, &measured }) |renderer| try Target.addTexture(renderer, .{ .x = 3, .y = 2, .w = size[0] - 9, .h = 11 });
    var prng: std.Random.DefaultPrng = .init(31);
    const random = prng.random();
    for (0..900) |round| {
        const target: Target = @fromBackingInt(@intCast(round % std.enums.values(Target).len));
        target.set(random, .{ &by_rows, &measured });
        const record = anyShadow(random);
        const scale: f32 = if (random.boolean()) 1 else 1.5;
        const placement: Placement = .{ .clip = everywhere.clip, .opacity = if (random.boolean()) 1 else random.float(f32) };
        errdefer std.debug.print("{t} {d}: {any} at scale {d}\n", .{ target, round, record, scale });
        by_rows.drawRecord(record, placement, scale);
        const box: Box = .init(record.rect, .{}, scale);
        const clip: Box = .init(placement.clip, .{}, scale);
        if (record.isInset()) {
            const inset: InsetShadow = .init(record, .{}, scale);
            shadeEach(&measured, &inset, inset.empty(), splat4(placement.opacity), measured.pixelsInside(box.grown(0.5), clip));
        } else if (record.casterOf()) |caster| {
            const cast: CutShadow = .init(record, caster, .{}, scale);
            shadeEach(&measured, &cast, cast.caster.hole(), splat4(placement.opacity), measured.pixelsInside(box.grown(cast.reach() + 0.5), clip));
        } else {
            const shadow = Shadow.init(record, box, scale).?;
            shadeEach(&measured, &shadow, .{ .min = zero2, .max = zero2 }, splat4(placement.opacity), measured.pixelsInside(box.grown(shadow.reach + 0.5), clip));
        }
        try testing.expectEqualSlices(u8, measured.image, by_rows.image);
        try testing.expectEqualSlices(effects.Color, measured.scratch.items, by_rows.scratch.items);
    }
}

test "the root that shapes a shadow's corner has the bits of std's power" {
    var prng: std.Random.DefaultPrng = .init(37);
    const random = prng.random();
    for (0..100_000) |round| {
        const x = std.math.pow(f32, random.float(f32) * 300, 2 + random.float(f32) * 2);
        const y = if (round % 4 == 0) 0.5 else 1 / (2 + random.float(f32) * 2);
        try testing.expectEqual(std.math.pow(f32, x, y), ShadowRows.rootOf(x, y));
    }
}

/// Blends each pixel of `area` outside `hole` in the color that `shade`
/// measures there.
fn shadeEach(renderer: *Renderer, shade: anytype, hole: Box, opacity: Premultiplied, area: PixelIterator) void {
    var it: Ring = .init(area, hole);
    while (it.next()) |pixel| renderer.blend(pixel, shade.colorAt(pixel.center) * opacity);
}

/// A blurred shadow of any kind, place, size and roundness.
fn anyShadow(random: std.Random) Record {
    const width = random.float(f32) * (if (random.boolean()) @as(f32, 40) else 400);
    const rect: Rect = .{ .x = random.float(f32) * 80 - 30, .y = random.float(f32) * 24 - 16, .w = 2 + width, .h = 2 + random.float(f32) * 24 };
    var radii: [4]f32 = undefined;
    for (&radii) |*radius| radius.* = if (random.boolean()) 0 else random.float(f32) * 9;
    const corners: geometry.Corners = .{ .top_left = radii[0], .top_right = radii[1], .bottom_right = radii[2], .bottom_left = radii[3] };
    const blur = 0.5 + random.float(f32) * (if (random.boolean()) @as(f32, 4) else 16);
    const color: Color = .rgba(random.int(u32));
    const offset: Point = .{ .x = random.float(f32) * 6 - 3, .y = random.float(f32) * 6 - 3 };
    const shadow: Record = .shadow(.{ .rect = rect, .corner_radii = corners, .blur = blur, .color = color });
    return switch (random.uintLessThan(u32, 3)) {
        0 => shadow,
        1 => shadow.cutByCaster(offset, random.float(f32) * 2 - 1, corners),
        else => .insetShadow(.{ .rect = rect, .corner_radii = corners, .border_widths = .all(random.float(f32)), .blur = blur, .spread = random.float(f32) - 0.5, .offset = offset, .color = color }),
    };
}

test "a record of any kind drawn in the pieces that round clips leave has the bytes of one that asks them for each pixel" {
    const gpa = testing.allocator;
    const size = [2]u32{ 67, 24 };
    var prng: std.Random.DefaultPrng = .init(29);
    const random = prng.random();
    var texels: [16 * 16 * 4]u8 = undefined;
    random.bytes(&texels);
    var scene: Scene = .empty;
    defer scene.deinit(gpa);
    try addTexels(&scene, .rgba8, 0, .{ .x = 0, .y = 0, .w = 16, .h = 16 }, &texels);
    try addTexels(&scene, .a8, 0, .{ .x = 0, .y = 0, .w = 16, .h = 16 }, texels[0 .. 16 * 16]);
    var in_pieces = try drawScene(size, &scene);
    defer in_pieces.deinit();
    var asked = try drawScene(size, &scene);
    defer asked.deinit();
    var uncut: std.enums.EnumArray(Drawn, [2]u64) = .initFill(@splat(0));
    for (0..1600) |round| {
        const kind: Drawn = @fromBackingInt(@intCast(round % std.enums.values(Drawn).len));
        random.bytes(in_pieces.image);
        @memcpy(asked.image, in_pieces.image);
        const curves = [2]ClipCurve{ anyCurve(random), anyCurve(random) };
        for ([_]*Renderer{ &in_pieces, &asked }) |renderer| {
            renderer.cuts.clearRetainingCapacity();
            try renderer.cuts.appendSlice(gpa, curves[0 .. 1 + round % 2]);
        }
        const record = kind.any(random);
        const scale: f32 = if (random.boolean()) 1 else 1.5;
        const placement: Placement = .{ .clip = .{ .x = random.float(f32) * 4, .w = 60, .h = 40 }, .offset = .{ .x = random.float(f32), .y = random.float(f32) }, .opacity = if (random.boolean()) 1 else random.float(f32) };
        errdefer std.debug.print("{t} {d}: {any} at {any} and scale {d}, under {any}\n", .{ kind, round, record, placement, scale, curves });
        try in_pieces.drawPieces(record, placement, scale);
        asked.drawRecord(record, placement, scale);
        try testing.expectEqualSlices(u8, asked.image, in_pieces.image);
        const reached: Box = .init(drawnRect(record), placement.offset, scale);
        var pieces: Pieces = .init(&in_pieces, in_pieces.pixelsInside(reached.grown(1), .init(placement.clip, .{}, scale)));
        while (pieces.next()) |piece| {
            const columns: u64 = @intCast(piece.area.columns.end - piece.area.columns.start);
            uncut.getPtr(kind)[@intFromBool(piece.share == 1)] += columns * @as(u64, @intCast(piece.area.rows.end - piece.area.rows.start));
        }
    }
    // Of each kind some pixels ask, and more do not.
    for (uncut.values) |counts| try testing.expect(counts[0] > 2_000 and counts[1] > counts[0]);
}

/// A kind of record that a round clip can cut.
const Drawn = enum {
    quad,
    gradient,
    shadow,
    cast_shadow,
    inset_shadow,
    glyph,
    image,
    cut_image,

    /// A record of the kind of any place, size and look.
    fn any(kind: Drawn, random: std.Random) Record {
        const rect: Rect = .{ .x = random.float(f32) * 40 - 6, .y = random.float(f32) * 12 - 3, .w = random.float(f32) * 60, .h = random.float(f32) * 24 };
        var lengths: [4]f32 = undefined;
        for (&lengths) |*length_of| length_of.* = if (random.boolean()) 0 else random.float(f32) * 6;
        const radii: geometry.Corners = .{ .top_left = lengths[0], .top_right = lengths[1], .bottom_right = lengths[2], .bottom_left = lengths[3] };
        const color: Color = .rgba(random.int(u32) | (if (random.boolean()) @as(u32, 0xff) else 0));
        const offset: Point = .{ .x = random.float(f32) * 6 - 3, .y = random.float(f32) * 6 - 3 };
        const blur = if (random.boolean()) 0 else random.float(f32) * 8;
        const shadow: Record = .shadow(.{ .rect = rect, .corner_radii = radii, .blur = blur, .color = color });
        return switch (kind) {
            .quad => .quad(.{ .rect = rect, .corner_radii = radii, .border_widths = .all(lengths[0]), .border_color = .rgba(random.int(u32)), .background = color }),
            .gradient => anyGradient(random),
            .shadow => shadow,
            .cast_shadow => shadow.cutByCaster(offset, 0, radii),
            .inset_shadow => .insetShadow(.{ .rect = rect, .corner_radii = radii, .border_widths = .all(lengths[1]), .blur = blur, .spread = lengths[2], .offset = offset, .color = color }),
            .glyph => .glyph(rect, .{ .x = 0, .y = 0, .w = 16, .h = 16 }, 0, color),
            .image => .image(rect, .{ .x = 0, .y = 0, .w = 16, .h = 16 }, 0, color),
            .cut_image => Record.image(rect, .{ .x = 0, .y = 0, .w = 16, .h = 16 }, 0, color).cutBy(rect, radii),
        };
    }
};

/// A rounded clip of any place, size and roundness.
fn anyCurve(random: std.Random) ClipCurve {
    var corners: [4]Vec2 = undefined;
    for (&corners) |*radii| radii.* = if (random.boolean()) zero2 else .{ random.float(f32) * 12, random.float(f32) * 8 };
    const center: Vec2 = .{ random.float(f32) * 60, random.float(f32) * 12 };
    const half_size: Vec2 = .{ 12 + random.float(f32) * 30, 8 + random.float(f32) * 8 };
    if (random.boolean()) for (&corners, 0..) |*radii, corner| {
        // An arc whose center is just past that of a pixel, and rounds to it.
        const arc_center = @floor(center + cornerSign(corner) * (half_size - radii.*)) + @as(Vec2, @splat(0.5));
        radii.* = @max(zero2, half_size - cornerSign(corner) * (arc_center - center));
        const inf = std.math.inf(f32);
        radii.* = .{ std.math.nextAfter(f32, radii[0], inf), std.math.nextAfter(f32, radii[1], inf) };
    };
    return .{ .inner = .init(center, half_size), .corners = corners };
}

/// A gradient of any shape, place, size and roundness.
fn anyGradient(random: std.Random) Record {
    const rect: Rect = .{ .x = random.float(f32) * 20 - 6, .y = random.float(f32) * 6 - 3, .w = random.float(f32) * 80, .h = random.float(f32) * 20 };
    var lengths: [8]f32 = undefined;
    for (&lengths) |*length_of| length_of.* = if (random.boolean()) 0 else random.float(f32) * 6;
    const radii: geometry.Corners = .{ .top_left = lengths[0], .top_right = lengths[1], .bottom_right = lengths[2], .bottom_left = lengths[3] };
    var colors: [2]Color = undefined;
    for (&colors) |*color| {
        color.* = .rgba(random.int(u32));
        if (random.boolean()) color.a = if (random.boolean()) 0 else 255;
    }
    // One in four goes up or down, where a row has nearly one color.
    const angle: f32 = if (random.uintLessThan(u32, 4) == 0) 180 else random.float(f32) * 360;
    if (random.uintLessThan(u32, 4) == 0) return .gradient(.{
        .rect = rect,
        .corner_radii = radii,
        .border_widths = .{ .top = lengths[4], .right = lengths[5], .bottom = lengths[6], .left = lengths[7] },
        .border_color = .rgba(random.int(u32)),
    }, .{ .angle = angle, .from = colors[0], .to = colors[1] });
    const shape = random.enumValue(Record.Ramp.Shape);
    const start = random.float(f32);
    return .ramp(rect, radii, .{
        .shape = shape,
        .repeating = random.boolean(),
        .extends_before = random.boolean(),
        .extends_after = random.boolean(),
        .origin = .{ .x = random.float(f32) * rect.w, .y = random.float(f32) * rect.h },
        .size = if (shape == .conic) .{ random.float(f32), 0 } else .{ random.float(f32) * 60, random.float(f32) * 30 },
        .angle = if (shape == .radial) random.float(f32) else angle,
        // One in four stops hard.
        .range = .{ start, if (random.uintLessThan(u32, 4) == 0) start else start + random.float(f32) * (1 - start) },
        .from = colors[0],
        .to = colors[1],
        .cut = if (random.boolean()) null else .{
            .corner = random.enumValue(Record.Ramp.Cut.Corner),
            .radius = lengths[4],
            .reach = .{ lengths[5], lengths[6] },
            .seams = .{ .left = random.boolean(), .top = random.boolean() },
        },
    });
}

test "a shadow fades across a straight edge as a Gaussian does" {
    // A standard deviation of two pixels, and the top edge through the
    // centers of row 8.
    var renderer = try drawRecords(.{ 64, 40 }, &.{
        .shadow(.{ .rect = .{ .x = 8, .y = 8.5, .w = 48, .h = 24 }, .blur = 4, .color = .rgb(0xffffff) }),
    });
    defer renderer.deinit();

    try expectGray(&renderer, 32, 20, 255);
    // Half of the Gaussian lies inside at the edge, 15.9% one standard
    // deviation out, and 2.3% two out.
    try expectGray(&renderer, 32, 8, 128);
    try expectGray(&renderer, 32, 6, 40);
    try expectGray(&renderer, 32, 4, 6);
    // Two and a half out the shadow still shows, at 0.6%.
    try expectGray(&renderer, 32, 3, 2);
    // Past three standard deviations and half a pixel, nothing is drawn.
    try expectPixel(&renderer, 32, 1, black);
}

test "a shadow cut by the box that casts it shows only outside the box, for any spread and through a fade" {
    const box: Rect = .{ .x = 10, .y = 8, .w = 20, .h = 12 };
    const cast: Record = .shadow(.{ .rect = .{ .x = box.x + 4, .y = box.y + 3, .w = 20, .h = 12 }, .color = amber });
    // Far past what a length in fixed steps holds.
    const far: Record = .shadow(.{ .rect = .{ .x = box.x - 9999, .y = box.y - 9999, .w = box.w + 2 * 9999, .h = box.h + 2 * 9999 }, .color = amber });
    const round: geometry.Corners = .all(6);
    for ([_]Record{ cast.cutByCaster(.{ .x = 4, .y = 3 }, 0, round), far.cutByCaster(.{}, 9999, round) }) |record| {
        for ([_]Record{ record, record.faded(1) }) |drawn| {
            try testing.expectEqual(Record.Caster{ .rect = box, .corner_radii = round }, drawn.casterOf().?);
            var renderer = try drawRecords(.{ 40, 30 }, &.{drawn});
            defer renderer.deinit();
            for ([_][2]usize{ .{ 20, 14 }, .{ 11, 14 }, .{ 20, 9 }, .{ 28, 14 } }) |inside| try expectPixel(&renderer, inside[0], inside[1], black);
            for ([_][2]usize{ .{ 31, 14 }, .{ 20, 21 }, .{ 29, 19 } }) |outside| try expectPixel(&renderer, outside[0], outside[1], amber);
        }
    }
    try testing.expectEqual(null, cast.casterOf());
}

test "the pixels around a hole and those in it are all of a block's, once each" {
    // Placed for each side of the block, past it, across it and with no area.
    for ([_][4]f32{ .{ 3, 2, 7, 5 }, .{ -4, -4, 30, 30 }, .{ 0, 2, 5, 4 }, .{ 6, -3, 40, 4 }, .{ 5, 5, 5, 5 }, .{ 7, 5, 3, 2 }, .{ 20, 20, 30, 30 } }) |edges| {
        var seen: [8][10]u8 = @splat(@splat(0));
        var ring: Ring = .init(.init(.of(0, 10), .of(0, 8)), .{ .min = edges[0..2].*, .max = edges[2..4].* });
        while (ring.next()) |pixel| seen[@intCast(pixel.y)][@intCast(pixel.x)] += 1;
        for (seen, 0..) |row, y| for (row, 0..) |count, x| {
            const at: [2]f32 = .{ @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5 };
            const is_in = at[0] >= edges[0] and at[0] < edges[2] and at[1] >= edges[1] and at[1] < edges[3];
            try testing.expectEqual(@intFromBool(!is_in), count);
        };
    }
}

test "a shadow draws nothing that shows where a draw leaves its middle out" {
    const boxes = [_]Rect{ .{ .x = 0, .y = 0, .w = 200, .h = 120 }, .{ .x = 3.5, .y = 2.25, .w = 60, .h = 170 }, .{ .x = 0, .y = 0, .w = 30, .h = 24 } };
    var left_out: u32 = 0;
    for (boxes) |rect| for ([_]f32{ 0, 6, 24, 60 }) |blur| for ([_]f32{ 0, 8, 40 }) |radius| for ([_]f32{ -6, 0, 9 }) |spread| for ([_]f32{ 1, 1.5 }) |scale| {
        const inset: InsetShadow = .init(.insetShadow(.{ .rect = rect, .corner_radii = .all(radius), .blur = blur, .spread = spread, .offset = .{ .x = 4, .y = -7 }, .color = .rgb(0x000000) }), .{}, scale);
        const cast_record: Record = .shadow(.{ .rect = rect, .corner_radii = .all(radius), .blur = blur, .color = .rgb(0x000000) });
        const cast: CutShadow = .init(cast_record, .{ .rect = rect, .corner_radii = .all(radius) }, .{}, scale);
        const block: PixelIterator = .init(.of(-20, 360), .of(-20, 320));
        for ([2]Box{ inset.empty(), cast.caster.hole() }, 0..) |hole, index| {
            var it: PixelIterator = .init(.covered(hole.min[0], hole.max[0], block.columns), .covered(hole.min[1], hole.max[1], block.rows));
            while (it.next()) |pixel| {
                left_out += 1;
                const color = if (index == 0) inset.colorAt(pixel.center) else cast.colorAt(pixel.center);
                // Less than half a step of eight bits.
                try testing.expect(color[3] < 0.5 / 255.0);
            }
        }
    };
    try testing.expect(left_out > 100_000);
}

test "a shadow with no blur is a quad with no border" {
    var renderer = try drawRecords(.{ 40, 30 }, &.{
        .shadow(.{ .rect = .{ .x = 10, .y = 8, .w = 20, .h = 12 }, .color = amber }),
    });
    defer renderer.deinit();

    for ([_][2]usize{ .{ 10, 8 }, .{ 29, 8 }, .{ 20, 14 }, .{ 29, 19 } }) |inside| {
        try expectPixel(&renderer, inside[0], inside[1], amber);
    }
    for ([_][2]usize{ .{ 9, 14 }, .{ 30, 14 }, .{ 20, 7 }, .{ 20, 20 } }) |outside| {
        try expectPixel(&renderer, outside[0], outside[1], black);
    }
}

test "a gradient mixes its colors along its line, with their alpha multiplied in" {
    var renderer = try drawRecords(.{ 64, 24 }, &.{
        .gradient(.{ .rect = .{ .w = 64, .h = 8 } }, .{ .angle = 90, .from = black, .to = .rgb(0xffffff) }),
        .gradient(.{ .rect = .{ .y = 12, .w = 64, .h = 8 } }, .{ .angle = 90, .from = .rgba(0xff000000), .to = .rgb(0xffffff) }),
    });
    defer renderer.deinit();

    // The center of pixel 31 is 31.5 of the line's 64 pixels along.
    try expectGray(&renderer, 0, 4, 2);
    try expectGray(&renderer, 31, 4, 126);
    try expectGray(&renderer, 63, 4, 253);
    // A transparent red brings no red to the mix.
    try expectGray(&renderer, 31, 16, 126);
}

test "a later record covers an earlier one" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    try place(&scene, everywhere, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .background = amber }),
        .quad(.{ .rect = .{ .x = 10, .y = 10, .w = 20, .h = 20 }, .background = teal }),
    });
    // A later item covers every record of an earlier item.
    try place(&scene, everywhere, &.{
        .quad(.{ .rect = .{ .x = 20, .y = 20, .w = 20, .h = 20 }, .background = .rgb(0xffffff) }),
    });
    var renderer = try drawScene(.{ 40, 40 }, &scene);
    defer renderer.deinit();

    try expectPixel(&renderer, 5, 5, amber);
    try expectPixel(&renderer, 15, 15, teal);
    try expectPixel(&renderer, 25, 25, .rgb(0xffffff));
}

test "a translucent record blends over what is under it" {
    var renderer = try drawRecords(.{ 20, 20 }, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .background = .rgb(0x0000c8) }),
        .quad(.{ .rect = .{ .x = 5, .y = 5, .w = 10, .h = 10 }, .background = .rgba(0xc8640099) }),
    });
    defer renderer.deinit();

    // Three fifths of the upper color and two fifths of the lower one.
    try expectPixel(&renderer, 10, 10, .rgb(0x783c50));
    try expectPixel(&renderer, 2, 2, .rgb(0x0000c8));
}

test "an item draws only the run of records it names" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    try place(&scene, everywhere, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 10, .h = 10 }, .background = amber }),
        .quad(.{ .rect = .{ .x = 10, .y = 0, .w = 10, .h = 10 }, .background = teal }),
        .quad(.{ .rect = .{ .x = 20, .y = 0, .w = 10, .h = 10 }, .background = .rgb(0xffffff) }),
    });
    scene.items.items[0].first = 1;
    scene.items.items[0].len = 1;
    var renderer = try drawScene(.{ 30, 10 }, &scene);
    defer renderer.deinit();

    try expectPixel(&renderer, 5, 5, black);
    try expectPixel(&renderer, 15, 5, teal);
    try expectPixel(&renderer, 25, 5, black);
}

test "a placement's offset moves its records and its clip cuts them" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    const records: []const Record = &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 10, .h = 10 }, .background = amber }),
    };
    try place(&scene, .{ .offset = .{ .x = 20, .y = 30 }, .clip = everywhere.clip }, records);
    // The clip is in window coordinates, so the offset does not move it.
    try place(&scene, .{ .offset = .{ .x = 40, .y = 30 }, .clip = .{ .x = 42, .y = 33, .w = 5, .h = 4 } }, records);
    var renderer = try drawScene(.{ 60, 50 }, &scene);
    defer renderer.deinit();

    try expectPixel(&renderer, 5, 5, black);
    try expectPixel(&renderer, 20, 30, amber);
    try expectPixel(&renderer, 29, 39, amber);
    try expectPixel(&renderer, 30, 39, black);

    try expectPixel(&renderer, 42, 33, amber);
    try expectPixel(&renderer, 46, 36, amber);
    try expectPixel(&renderer, 41, 35, black);
    try expectPixel(&renderer, 47, 35, black);
    try expectPixel(&renderer, 44, 32, black);
    try expectPixel(&renderer, 44, 37, black);
}

test "a clip cuts hard through an antialiased edge" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    try place(&scene, .{ .clip = .{ .x = 0, .y = 0, .w = 10, .h = 20 } }, &.{
        .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 12, .h = 12 }, .background = amber, .corner_radii = .all(4) }),
    });
    var renderer = try drawScene(.{ 20, 20 }, &scene);
    defer renderer.deinit();

    try expectPixel(&renderer, 9, 10, amber);
    try expectPixel(&renderer, 10, 10, black);
}

test "a clip edge half way across a pixel moves to the pixel boundary farther from zero" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    try place(&scene, .{ .clip = .{ .x = 2.5, .y = 1.5, .w = 4, .h = 2 } }, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 10, .h = 6 }, .background = amber }),
    });
    var renderer = try drawScene(.{ 10, 6 }, &scene);
    defer renderer.deinit();

    // The clip's edges are at 2.5 and 6.5 across, and at 1.5 and 3.5 down.
    try expectPixel(&renderer, 2, 2, black);
    try expectPixel(&renderer, 3, 2, amber);
    try expectPixel(&renderer, 6, 2, amber);
    try expectPixel(&renderer, 7, 2, black);
    try expectPixel(&renderer, 4, 1, black);
    try expectPixel(&renderer, 4, 2, amber);
    try expectPixel(&renderer, 4, 3, amber);
    try expectPixel(&renderer, 4, 4, black);
}

test "a placement's opacity scales the alpha of its records" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    try place(&scene, .{ .clip = everywhere.clip, .opacity = 0.5 }, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 10, .h = 10 }, .background = amber }),
        // An alpha of two fifths, at half opacity, is one fifth.
        .quad(.{ .rect = .{ .x = 10, .y = 0, .w = 10, .h = 10 }, .background = .rgba(0xc8640066) }),
    });
    var renderer = try drawScene(.{ 20, 10 }, &scene);
    defer renderer.deinit();

    try expectPixel(&renderer, 5, 5, .rgb(0x643200));
    try expectPixel(&renderer, 15, 5, .rgb(0x281400));
}

test "the scene's scale turns logical pixels into device pixels" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    scene.scale = 2;
    try place(&scene, .{ .offset = .{ .x = 1, .y = 2 }, .clip = .{ .x = 0, .y = 0, .w = 9, .h = 20 } }, &.{
        .quad(.{
            .rect = .{ .x = 2, .y = 1, .w = 10, .h = 6 },
            .background = amber,
            .border_color = teal,
            .border_widths = .all(1.5),
        }),
    });
    var renderer = try drawScene(.{ 40, 40 }, &scene);
    defer renderer.deinit();

    // The quad spans columns 6 to 25 and rows 6 to 17, with a border of
    // three device pixels, and the clip ends it after column 17.
    try expectPixel(&renderer, 5, 10, black);
    try expectPixel(&renderer, 6, 10, teal);
    try expectPixel(&renderer, 8, 10, teal);
    try expectPixel(&renderer, 9, 10, amber);
    try expectPixel(&renderer, 12, 5, black);
    try expectPixel(&renderer, 12, 6, teal);
    try expectPixel(&renderer, 12, 17, teal);
    try expectPixel(&renderer, 12, 18, black);
    try expectPixel(&renderer, 17, 10, amber);
    try expectPixel(&renderer, 18, 10, black);
}

test "a glyph shows the coverage that was uploaded, in its color" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    // Coverage of none, a fifth, three fifths and all.
    try addTexels(&scene, .a8, 1, .{ .x = 5, .y = 7, .w = 2, .h = 2 }, &.{ 0, 51, 153, 255 });
    try place(&scene, everywhere, &.{
        .glyph(.{ .x = 10, .y = 20, .w = 2, .h = 2 }, .{ .x = 5, .y = 7, .w = 2, .h = 2 }, 1, .rgb(0xc86432)),
    });
    var renderer = try drawScene(.{ 30, 30 }, &scene);
    defer renderer.deinit();

    try expectPixel(&renderer, 10, 20, black);
    try expectPixel(&renderer, 11, 20, .rgb(0x28140a));
    try expectPixel(&renderer, 10, 21, .rgb(0x783c1e));
    try expectPixel(&renderer, 11, 21, .rgb(0xc86432));
    for ([_][2]usize{ .{ 9, 20 }, .{ 12, 21 }, .{ 10, 19 }, .{ 11, 22 } }) |outside| {
        try expectPixel(&renderer, outside[0], outside[1], black);
    }
}

test "a glyph blends its color over what is under it by its coverage" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = .rgb(0x0000c8);
    try addTexels(&scene, .a8, 0, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, &.{153});
    try place(&scene, everywhere, &.{
        .glyph(.{ .x = 1, .y = 1, .w = 1, .h = 1 }, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, 0, .rgb(0xc86400)),
    });
    var renderer = try drawScene(.{ 3, 3 }, &scene);
    defer renderer.deinit();

    try expectPixel(&renderer, 1, 1, .rgb(0x783c50));
}

test "a corrected glyph's partial coverage blends as in linear light, white on black and black on white" {
    for ([_]struct { text: Color, ground: Color, fifth: Color, three_fifths: Color }{
        // White text gains no contrast, and a fifth of it is a fifth of the
        // light: 0.2 in linear light is 124 in sRGB, and 0.6 is 203.
        .{ .text = .rgb(0xffffff), .ground = black, .fifth = .rgb(0x7c7c7c), .three_fifths = .rgb(0xcbcbcb) },
        // Black text first gains Skia's contrast, a + (1 - a) a / 2, so a
        // fifth covers 0.28 and three fifths 0.72. White less that much
        // light is 0.72 and 0.28 in linear light, 221 and 144 in sRGB.
        .{ .text = black, .ground = .rgb(0xffffff), .fifth = .rgb(0xdddddd), .three_fifths = .rgb(0x909090) },
    }) |case| {
        var scene: Scene = .empty;
        defer scene.deinit(testing.allocator);
        scene.background = case.ground;
        try addTexels(&scene, .a8, 0, .{ .x = 0, .y = 0, .w = 4, .h = 1 }, &.{ 0, 51, 153, 255 });
        var corrected: Record = .glyph(.{ .x = 1, .y = 1, .w = 4, .h = 1 }, .{ .x = 0, .y = 0, .w = 4, .h = 1 }, 0, case.text);
        corrected.padding = Record.corrected_flag;
        try place(&scene, everywhere, &.{corrected});
        var renderer = try drawScene(.{ 6, 3 }, &scene);
        defer renderer.deinit();

        try expectPixel(&renderer, 1, 1, case.ground);
        try expectPixel(&renderer, 2, 1, case.fifth);
        try expectPixel(&renderer, 3, 1, case.three_fifths);
        try expectPixel(&renderer, 4, 1, case.text);
    }
}

test "a glyph that asks for no correction blends its coverage in sRGB" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    try addTexels(&scene, .a8, 0, .{ .x = 0, .y = 0, .w = 2, .h = 1 }, &.{ 51, 153 });
    try place(&scene, everywhere, &.{
        .glyph(.{ .x = 1, .y = 1, .w = 2, .h = 1 }, .{ .x = 0, .y = 0, .w = 2, .h = 1 }, 0, .rgb(0xffffff)),
    });
    var renderer = try drawScene(.{ 4, 3 }, &scene);
    defer renderer.deinit();

    try expectPixel(&renderer, 1, 1, .rgb(0x333333));
    try expectPixel(&renderer, 2, 1, .rgb(0x999999));
}

test "an image shows its texels, multiplied by its tint" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    try addTexels(&scene, .rgba8, 2, .{ .x = 100, .y = 200, .w = 2, .h = 2 }, &.{
        0xff, 0x00, 0x00, 0xff, 0x00, 0xff, 0x00, 0xff,
        0x00, 0x00, 0xff, 0xff, 0x33, 0x33, 0x33, 0x33,
    });
    const source: @import("../scene.zig").AtlasRect = .{ .x = 100, .y = 200, .w = 2, .h = 2 };
    try place(&scene, everywhere, &.{
        .image(.{ .x = 4, .y = 4, .w = 2, .h = 2 }, source, 2, .rgb(0xffffff)),
        // A tint of one fifth red, three fifths green, all blue.
        .image(.{ .x = 10, .y = 4, .w = 2, .h = 2 }, source, 2, .rgb(0x3399ff)),
        // A tint whose alpha is a fifth.
        .image(.{ .x = 16, .y = 4, .w = 2, .h = 2 }, source, 2, .rgba(0xffffff33)),
    });
    var renderer = try drawScene(.{ 22, 10 }, &scene);
    defer renderer.deinit();

    try expectPixel(&renderer, 4, 4, .rgb(0xff0000));
    try expectPixel(&renderer, 5, 4, .rgb(0x00ff00));
    try expectPixel(&renderer, 4, 5, .rgb(0x0000ff));
    // White at an alpha of a fifth, over black.
    try expectPixel(&renderer, 5, 5, .rgb(0x333333));

    try expectPixel(&renderer, 10, 4, .rgb(0x330000));
    try expectPixel(&renderer, 11, 4, .rgb(0x009900));
    try expectPixel(&renderer, 10, 5, .rgb(0x0000ff));

    try expectPixel(&renderer, 16, 4, .rgb(0x330000));
    try expectPixel(&renderer, 17, 4, .rgb(0x003300));
}

test "a stretched image mixes each pixel from the texels nearest to it" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    // Red, blue and green, at the left edge of the page. The image's source
    // is the first two.
    try addTexels(&scene, .rgba8, 0, .{ .x = 0, .y = 0, .w = 3, .h = 1 }, &.{
        0xc8, 0x00, 0x00, 0xff, 0x00, 0x00, 0xc8, 0xff, 0x00, 0xc8, 0x00, 0xff,
    });
    try place(&scene, everywhere, &.{
        .image(.{ .x = 2, .y = 2, .w = 4, .h = 1 }, .{ .x = 0, .y = 0, .w = 2, .h = 1 }, 0, .rgb(0xffffff)),
    });
    var renderer = try drawScene(.{ 8, 5 }, &scene);
    defer renderer.deinit();

    // Two pixels for each texel put the pixel centers a quarter of a texel
    // to either side of each texel's center. The first pixel reaches past
    // the page's edge, where the edge's texel repeats.
    try expectPixel(&renderer, 2, 2, .rgb(0xc80000));
    try expectPixel(&renderer, 3, 2, .rgb(0x960032));
    try expectPixel(&renderer, 4, 2, .rgb(0x320096));
    // The last pixel reaches past the source's last texel, and takes that
    // texel alone: the green beside it belongs to something else.
    try expectPixel(&renderer, 5, 2, .rgb(0x0000c8));
    try expectPixel(&renderer, 1, 2, black);
    try expectPixel(&renderer, 6, 2, black);
}

test "a stretched image takes no color from a clear texel" {
    const background: Color = .rgb(0x808080);
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = background;
    try addTexels(&scene, .rgba8, 0, .{ .x = 0, .y = 0, .w = 2, .h = 1 }, &.{ 0xff, 0xff, 0xff, 0xff, 0, 0, 0, 0 });
    try place(&scene, everywhere, &.{
        .image(.{ .x = 2, .y = 2, .w = 8, .h = 1 }, .{ .x = 0, .y = 0, .w = 2, .h = 1 }, 0, .rgb(0xffffff)),
    });
    var renderer = try drawScene(.{ 12, 5 }, &scene);
    defer renderer.deinit();

    // White thins out into the gray, and no pixel is darker than either.
    for (2..10) |x| {
        const pixel = pixelAt(&renderer, @intCast(x), 2);
        const share = std.math.clamp((6 - (@as(f32, @floatFromInt(x)) + 0.5)) / 4 + 0.5, 0, 1);
        try testing.expectApproxEqAbs(0x80 + (0xff - 0x80) * share, @as(f32, @floatFromInt(pixel.r)), 1);
    }
}

test "a stretched conic gradient takes each pixel's angle in its own box" {
    // A quarter turn from red to blue around the bottom-left corner of a
    // box 40 wide, stretched twice as much across as down. The center of
    // pixel (10, 10), 10.5 across and 9.5 up from the corner, lies 5.25
    // across in the gradient's own box, at 29 degrees and not at 48.
    var renderer = try drawRecords(.{ 40, 20 }, &.{
        Record.ramp(.{ .x = 0, .y = 0, .w = 40, .h = 20 }, .{}, .{
            .shape = .conic,
            .extends_before = true,
            .extends_after = true,
            .origin = .{ .x = 0, .y = 20 },
            .size = .{ 1, 0 },
            .range = .{ 0, 0.25 },
            .from = .rgb(0xff0000),
            .to = .rgb(0x0000ff),
        }).stretched(0.5),
    });
    defer renderer.deinit();
    const share = std.math.atan2(@as(f32, 5.25), 9.5) / (std.math.pi / 2.0);
    const pixel = pixelAt(&renderer, 10, 10);
    try testing.expectApproxEqAbs(255 * share, @as(f32, @floatFromInt(pixel.b)), 2);
}

test "a nearest image takes each pixel from the texel it falls in alone" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    try addTexels(&scene, .rgba8, 0, .{ .x = 0, .y = 0, .w = 2, .h = 1 }, &.{
        0xc8, 0x00, 0x00, 0xff, 0x00, 0x00, 0xc8, 0xff,
    });
    try place(&scene, everywhere, &.{
        Record.image(.{ .x = 2, .y = 2, .w = 4, .h = 1 }, .{ .x = 0, .y = 0, .w = 2, .h = 1 }, 0, .rgb(0xffffff)).sampled(true),
    });
    var renderer = try drawScene(.{ 8, 5 }, &scene);
    defer renderer.deinit();

    // Where `image-rendering: auto` mixes the two texels in the middle
    // pixels, each pixel takes the one texel it falls in.
    try expectPixel(&renderer, 2, 2, .rgb(0xc80000));
    try expectPixel(&renderer, 3, 2, .rgb(0xc80000));
    try expectPixel(&renderer, 4, 2, .rgb(0x0000c8));
    try expectPixel(&renderer, 5, 2, .rgb(0x0000c8));
}

test "a nearest image takes the earlier of two texels that a pixel's center is between, to the far end of an atlas page" {
    // The texels of a source and the pixels it covers. The last says how
    // large `Record.nearest_bias` may be: its center nearest to the middle is
    // 1/512 of a texel past it, and takes the later texel.
    for ([_][2]u32{ .{ 2048, 3072 }, .{ 2048, 1024 }, .{ 1024, 2560 }, .{ 64, 96 }, .{ 64, 160 }, .{ 64, 32 }, .{ 64, 80 }, .{ 64, 64 }, .{ 2048, 2048 }, .{ 2, 512 } }) |sizes| {
        const count, const across = sizes;
        for (0..2) |axis| {
            var scene: Scene = .empty;
            defer scene.deinit(testing.allocator);
            scene.background = black;
            const texels = try testing.allocator.alloc([4]u8, count);
            defer testing.allocator.free(texels);
            for (texels, 0..) |*bytes, i| bytes.* = .{ @truncate(i), @truncate(i >> 8), 0x40, 0xff };
            const start: u16 = @intCast(2048 - count);
            const source: @import("../scene.zig").AtlasRect = if (axis == 0) .{ .x = start, .y = 2047, .w = @intCast(count), .h = 1 } else .{ .x = 2047, .y = start, .w = 1, .h = @intCast(count) };
            try addTexels(&scene, .rgba8, 0, source, std.mem.sliceAsBytes(texels));
            const covered: f32 = @floatFromInt(across);
            const rect: Rect = if (axis == 0) .{ .x = 3, .y = 1, .w = covered, .h = 1 } else .{ .x = 1, .y = 3, .w = 1, .h = covered };
            try place(&scene, everywhere, &.{Record.image(rect, source, 0, .rgb(0xffffff)).sampled(true)});
            var renderer = try drawScene(if (axis == 0) .{ across + 4, 2 } else .{ 2, across + 4 }, &scene);
            defer renderer.deinit();

            for (0..across) |i| {
                // The texel before the center, which is `(2 i + 1) count / (2 across)` texels along.
                const bytes = texels[((2 * i + 1) * count - 1) / (2 * across)];
                try expectPixel(&renderer, if (axis == 0) i + 3 else 1, if (axis == 0) 1 else i + 3, .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] });
            }
        }
    }
}

test "two glyphs packed side by side in an atlas take none of each other's texels" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    // One glyph of full coverage and, touching its right side, one of none.
    var texels: [4 * 8]u8 = undefined;
    for (&texels, 0..) |*texel_value, index| texel_value.* = if (index % 8 < 4) 255 else 0;
    try addTexels(&scene, .a8, 0, .{ .x = 0, .y = 0, .w = 8, .h = 4 }, &texels);
    // Stretched, and between two pixels, so that pixel centers near each
    // glyph's edge fall less than half a texel from the other glyph.
    try place(&scene, everywhere, &.{
        .glyph(.{ .x = 2.25, .y = 2.25, .w = 10, .h = 10 }, .{ .x = 0, .y = 0, .w = 4, .h = 4 }, 0, amber),
        .glyph(.{ .x = 20.25, .y = 2.25, .w = 10, .h = 10 }, .{ .x = 4, .y = 0, .w = 4, .h = 4 }, 0, amber),
    });
    var renderer = try drawScene(.{ 34, 16 }, &scene);
    defer renderer.deinit();

    for (2..12) |y| {
        for (2..12) |x| try expectPixel(&renderer, x, y, amber);
        for (20..30) |x| try expectPixel(&renderer, x, y, black);
    }
}

test "a glyph between two device pixels spreads its coverage over both" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    try addTexels(&scene, .a8, 0, .{ .x = 4, .y = 4, .w = 1, .h = 1 }, &.{255});
    try place(&scene, .{ .offset = .{ .x = 0.5, .y = 0 }, .clip = everywhere.clip }, &.{
        // The source keeps an empty texel on each side of the one that is
        // set.
        .glyph(.{ .x = 1, .y = 1, .w = 3, .h = 1 }, .{ .x = 3, .y = 4, .w = 3, .h = 1 }, 0, .rgb(0xc86400)),
    });
    var renderer = try drawScene(.{ 6, 3 }, &scene);
    defer renderer.deinit();

    try expectPixel(&renderer, 1, 1, black);
    try expectPixel(&renderer, 2, 1, .rgb(0x643200));
    try expectPixel(&renderer, 3, 1, .rgb(0x643200));
    try expectPixel(&renderer, 4, 1, black);
}

test "uploaded texels stay for the frames that follow" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    try addTexels(&scene, .a8, 0, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, &.{255});
    try place(&scene, everywhere, &.{
        .glyph(.{ .x = 0, .y = 0, .w = 1, .h = 1 }, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, 0, amber),
        .glyph(.{ .x = 1, .y = 0, .w = 1, .h = 1 }, .{ .x = 1, .y = 0, .w = 1, .h = 1 }, 0, amber),
    });
    var renderer = try drawScene(.{ 2, 1 }, &scene);
    defer renderer.deinit();
    try expectPixel(&renderer, 0, 0, amber);
    try expectPixel(&renderer, 1, 0, black);

    // The core empties the uploads after each draw. The next frame adds a
    // texel beside the first.
    scene.uploads.clearRetainingCapacity();
    scene.upload_bytes.clearRetainingCapacity();
    try addTexels(&scene, .a8, 0, .{ .x = 1, .y = 0, .w = 1, .h = 1 }, &.{255});
    try drawAll(&renderer, &scene);
    try expectPixel(&renderer, 0, 0, amber);
    try expectPixel(&renderer, 1, 0, amber);
}

test "a record whose atlas page has no upload draws nothing" {
    var renderer = try drawRecords(.{ 4, 4 }, &.{
        .glyph(.{ .x = 0, .y = 0, .w = 2, .h = 2 }, .{ .x = 0, .y = 0, .w = 2, .h = 2 }, 3, amber),
        .image(.{ .x = 2, .y = 2, .w = 2, .h = 2 }, .{ .x = 0, .y = 0, .w = 2, .h = 2 }, 3, amber),
    });
    defer renderer.deinit();

    try expectPixel(&renderer, 1, 1, black);
    try expectPixel(&renderer, 3, 3, black);
}

test "the image has straight alpha where the background is translucent" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = .rgba(0xc8643233);
    try place(&scene, everywhere, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 1, .h = 1 }, .background = amber }),
    });
    var renderer = try drawScene(.{ 2, 1 }, &scene);
    defer renderer.deinit();

    try expectPixel(&renderer, 0, 0, amber);
    try expectPixel(&renderer, 1, 0, .rgba(0xc8643233));

    scene.background = .transparent;
    try drawAll(&renderer, &scene);
    try expectPixel(&renderer, 1, 0, .transparent);
}

test "a draw of all of the scene starts from the background" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = black;
    try place(&scene, everywhere, &.{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 2, .h = 2 }, .background = amber }),
    });
    var renderer = try drawScene(.{ 2, 2 }, &scene);
    defer renderer.deinit();
    try expectPixel(&renderer, 1, 1, amber);

    scene.items.clearRetainingCapacity();
    scene.background = teal;
    try drawAll(&renderer, &scene);
    try expectPixel(&renderer, 1, 1, teal);
}

test "records outside the image, or with no area, draw nothing and do no harm" {
    var renderer = try drawRecords(.{ 8, 8 }, &.{
        .quad(.{ .rect = .{ .x = -100, .y = -100, .w = 50, .h = 50 }, .background = amber }),
        .quad(.{ .rect = .{ .x = 100, .y = 100, .w = 50, .h = 50 }, .background = amber }),
        .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 0, .h = 0 }, .background = amber }),
        .glyph(.{ .x = 2, .y = 2, .w = 2, .h = 2 }, .{ .x = 0, .y = 0, .w = 0, .h = 0 }, 0, amber),
        // A quad that hangs over the image's corner is cut by the image.
        .quad(.{ .rect = .{ .x = -4, .y = -4, .w = 6, .h = 6 }, .background = teal }),
    });
    defer renderer.deinit();

    try expectPixel(&renderer, 1, 1, teal);
    try expectPixel(&renderer, 2, 2, black);
    try expectPixel(&renderer, 4, 4, black);
    try expectPixel(&renderer, 7, 7, black);
}

test "resize gives the image a new size" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    scene.background = teal;
    var renderer = try drawScene(.{ 4, 3 }, &scene);
    defer renderer.deinit();
    try testing.expectEqual(4 * 3 * 4, renderer.pixels().len);

    try renderer.resize(.{ 7, 5 });
    try testing.expectEqual([2]u32{ 7, 5 }, renderer.size);
    try testing.expectEqual(7 * 5 * 4, renderer.pixels().len);
    try expectPixel(&renderer, 6, 4, .transparent);

    try renderer.draw(&scene);
    try expectPixel(&renderer, 6, 4, teal);
}

test "init takes a headless surface only" {
    // The pointers are never followed.
    const surface: backend.Surface = .{ .wayland = .{ .display = @ptrFromInt(1), .surface = @ptrFromInt(1) } };
    try testing.expectError(error.UnsupportedSurface, Renderer.init(testing.allocator, testing.io, surface, .{ 1, 1 }));
}

test "a failed allocation leaves nothing behind" {
    const drawOnce = struct {
        fn drawOnce(gpa: Allocator) !void {
            var scene: Scene = .empty;
            defer scene.deinit(testing.allocator);
            try addTexels(&scene, .a8, 0, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, &.{255});
            try addTexels(&scene, .rgba8, 1, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, &.{ 1, 2, 3, 4 });

            var renderer: Renderer = try .init(gpa, testing.io, .headless, .{ 2, 2 });
            defer renderer.deinit();
            try renderer.draw(&scene);
            try renderer.resize(.{ 4, 4 });
        }
    }.drawOnce;
    try testing.checkAllAllocationFailures(testing.allocator, drawOnce, .{});
}

const Ui = @import("../Ui.zig");
const TestWindow = @import("../testing.zig").Window;

/// A label, a button with looks, four cells that are views, and a list that
/// scrolls, whose rows have a hover look and every other one is a view.
const Panel = struct {
    pub const Props = struct { cells: *const [4]u8, clicks: *u32, fade: *const f32 };

    pub fn render(_: *Panel, ui: *Ui, props: Props) !void {
        // A translucent page, so that drawing a pixel twice shows.
        const page = ui.open(.{ .width = .fill, .height = .fill, .gap = 6, .padding = .all(5), .background = .rgba(0x14161ac0) });
        defer ui.close(page);
        ui.print("Clicked {d} times", .{props.clicks.*}, .{ .size = 12, .color = .rgb(0xe6e9ef) });
        const button = ui.open(.{
            .id = .named("increment"),
            .padding = .symmetric(8, 4),
            .background = .rgb(0x3e63dd),
            .border = .{ .widths = .all(2), .color = .rgb(0x3e63dd) },
            .radius = .all(4),
            .shadow = .{ .offset = .{ .x = 1, .y = 2.5 }, .blur = 5, .spread = 0.5, .color = .rgba(0x000000a0) },
            .hover = .{ .background = .rgb(0x30a46c), .shadow_color = .rgba(0x30a46c80) },
            .active = .{ .background = .rgb(0xe5484d) },
            .clickable = true,
        });
        ui.write("Add", .{ .size = 12, .color = .rgb(0xffffff) });
        if (ui.wasClicked(button)) props.clicks.* += 1;
        ui.close(button);
        const strip = ui.open(.{ .direction = .row, .gap = 2, .opacity = props.fade.* });
        for (props.cells, 0..) |color, i| _ = ui.mount(Cell, .{ .color = color }, .{ .id = .index(i) });
        ui.close(strip);
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .fill, .padding = .all(2), .border = .{ .widths = .all(1), .color = .rgb(0x303030) }, .radius = .all(3) });
        defer ui.close(list);
        for (0..12) |i| {
            if (i % 2 == 0) {
                ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 13.5 }, .radius = .all(2), .background = .rgb(0x202830), .hover = .{ .background = .rgb(0x405060) }, .clickable = true }));
            } else {
                _ = ui.mount(Row, .{}, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = 13.5 } });
            }
        }
    }

    const Cell = struct {
        pub const Props = struct { color: u8 };

        pub fn render(_: *Cell, ui: *Ui, props: Cell.Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = 11 }, .height = .{ .fixed = 7 }, .radius = .all(1.5), .background = .rgb(@as(u24, props.color) * 0x010101) }));
        }
    };

    const Row = struct {
        pub const Props = struct {};

        pub fn render(_: *Row, ui: *Ui, _: Row.Props) !void {
            ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x504030), .border = .{ .widths = .all(1), .color = .rgb(0x806040) }, .hover = .{ .background = .rgb(0x605040) }, .clickable = true }));
        }
    };
};

/// A window of the core on the testing backend, whose scene two software
/// renderers draw: `partial` draws only the damage, and `whole` draws all
/// of every frame.
const Pair = struct {
    window: TestWindow,
    partial: Renderer,
    whole: Renderer,

    fn init(pair: *Pair, props: Panel.Props, options: TestWindow.Options) !void {
        var damaged = options;
        damaged.has_damage = true;
        pair.window = try .init(testing.allocator, testing.io, Panel, props, damaged);
        errdefer pair.window.deinit();
        const size = pair.window.core.scene.pixelSize();
        pair.partial = try .init(testing.allocator, testing.io, .headless, size);
        errdefer pair.partial.deinit();
        pair.whole = try .init(testing.allocator, testing.io, .headless, size);
        try pair.frame();
    }

    fn deinit(pair: *Pair) void {
        pair.whole.deinit();
        pair.partial.deinit();
        pair.window.deinit();
    }

    fn act(pair: *Pair, event: @import("../input.zig").Event) !void {
        try pair.window.dispatch(event);
        while (pair.window.needsFrame()) try pair.frame();
    }

    fn settle(pair: *Pair) !void {
        while (pair.window.needsFrame()) try pair.frame();
    }

    /// Draws one frame as `Window.frame` does, with both renderers, and
    /// fails unless the two pictures are the same.
    fn frame(pair: *Pair) !void {
        const core = &pair.window.core;
        if (!try core.update(&pair.window.text)) return;
        try pair.partial.draw(&core.scene);
        pair.whole.is_kept = false;
        try pair.whole.draw(&core.scene);
        core.scene.uploads.clearRetainingCapacity();
        core.scene.upload_bytes.clearRetainingCapacity();
        core.scene.damage.clear();
        try testing.expectEqualSlices(u8, pair.whole.pixels(), pair.partial.pixels());
    }
};

test "partial frames draw the picture a whole redraw draws, at scale 1 and 2" {
    for ([_]f32{ 1, 2 }) |scale| {
        var cells: [4]u8 = .{ 0x40, 0x60, 0x80, 0xa0 };
        var clicks: u32 = 0;
        var fade: f32 = 1;
        var pair: Pair = undefined;
        try pair.init(.{ .cells = &cells, .clicks = &clicks, .fade = &fade }, .{ .size = .{ .w = 120, .h = 110 }, .scale = scale });
        defer pair.deinit();
        const all = @as(u64, pair.partial.size[0]) * pair.partial.size[1];
        try testing.expectEqual(all, pair.partial.pixels_drawn);

        const button: Point = .{ .x = 14, .y = 26 };
        try pair.act(.{ .pointer_move = button });
        try testing.expect(pair.partial.pixels_drawn > 0 and pair.partial.pixels_drawn < all / 4);
        try pair.act(.{ .pointer_button = .{ .position = button, .button = .left, .pressed = true } });
        try pair.act(.{ .pointer_move = .{ .x = 100, .y = 5 } });
        try pair.act(.{ .pointer_move = button });
        try pair.act(.{ .pointer_button = .{ .position = button, .button = .left, .pressed = false } });
        try testing.expectEqual(1, clicks);

        cells[1] = 0xf0;
        pair.window.invalidate();
        try pair.settle();
        cells[3] = 0x10;
        pair.window.invalidate();
        try pair.settle();
        fade = 0.5;
        pair.window.invalidate();
        try pair.settle();

        const in_list: Point = .{ .x = 60, .y = 80 };
        try pair.act(.{ .pointer_move = in_list });
        for ([_]f32{ 7.25, 13, 3.5, -9 }) |dy| {
            try pair.act(.{ .scroll = .{ .position = in_list, .delta = .{ .y = dy } } });
        }
        try pair.act(.pointer_leave);
    }
}

/// Three rows, each a view, whose tool a sheet shows while the pointer is on
/// the row.
const HoverRows = struct {
    pub const Props = struct {};

    const source =
        \\.row { background-color: #202830 }
        \\.row:hover { background-color: #405060 }
        \\.row .tool { opacity: 0 }
        \\.row:hover .tool { opacity: 1 }
    ;

    pub fn render(_: *HoverRows, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        for (0..3) |i| _ = ui.mount(HoverRow, .{}, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = 20 } });
    }

    const HoverRow = struct {
        pub const Props = struct {};

        pub fn render(_: *HoverRow, ui: *Ui, _: HoverRow.Props) !void {
            const row = ui.open(.{ .id = .named("row"), .direction = .row, .width = .fill, .height = .fill, .clickable = true, .classes = comptime &.{.named("row")} });
            defer ui.close(row);
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = .rgb(0xffffff), .classes = comptime &.{.named("tool")} }));
        }
    };
};

test "a partial frame takes the hover off a row that the pointer left for the third in two moves" {
    var window: TestWindow = try .init(testing.allocator, testing.io, HoverRows, .{}, .{ .has_damage = true, .size = .{ .w = 80, .h = 60 } });
    defer window.deinit();
    try window.setSheet(HoverRows.source, null);
    const core = &window.core;
    var partial: Renderer = try .init(testing.allocator, testing.io, .headless, core.scene.pixelSize());
    defer partial.deinit();
    var whole: Renderer = try .init(testing.allocator, testing.io, .headless, core.scene.pixelSize());
    defer whole.deinit();
    const moves = [_][]const Point{
        &.{},
        &.{.{ .x = 40, .y = 10 }},
        &.{ .{ .x = 40, .y = 30 }, .{ .x = 40, .y = 50 } },
    };
    for (moves) |batch| {
        for (batch) |at| try window.dispatch(.{ .pointer_move = at });
        while (window.needsFrame()) {
            if (!try core.update(&window.text)) continue;
            try partial.draw(&core.scene);
            whole.is_kept = false;
            try whole.draw(&core.scene);
            core.scene.uploads.clearRetainingCapacity();
            core.scene.upload_bytes.clearRetainingCapacity();
            core.scene.damage.clear();
            try testing.expectEqualSlices(u8, whole.pixels(), partial.pixels());
        }
    }
}

/// A box under a sheet of glass, which blurs what lies under it.
const UnderGlass = struct {
    pub const Props = struct { color: *const Color };

    pub fn render(_: *UnderGlass, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(30), .background = .rgb(0xf4f1ea) });
        defer ui.close(page);
        ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 16 }, .background = props.color.* }));
        ui.close(ui.open(.{ .position = .absolute, .inset = &.{ .left = .{ .fixed = 0 }, .top = .{ .fixed = 0 } }, .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .backdrop_filter = &.{.{ .blur = 4 }} }));
    }
};

test "the areas drawn hold every pixel that a change under a backdrop filter changes, past the damage of the scene" {
    var color: Color = .rgb(0x2563eb);
    var window: TestWindow = try .init(testing.allocator, testing.io, UnderGlass, .{ .color = &color }, .{ .has_damage = true, .size = .{ .w = 120, .h = 80 } });
    defer window.deinit();
    const core = &window.core;
    var renderer: Renderer = try .init(testing.allocator, testing.io, .headless, core.scene.pixelSize());
    defer renderer.deinit();
    _ = try core.update(&window.text);
    try renderer.draw(&core.scene);
    core.scene.damage.clear();
    const before = try testing.allocator.dupe(u8, renderer.pixels());
    defer testing.allocator.free(before);

    color = .rgb(0xdc2626);
    window.invalidate();
    try testing.expect(try core.update(&window.text));
    try renderer.draw(&core.scene);
    var spread: usize = 0;
    for (std.mem.bytesAsSlice([4]u8, before), std.mem.bytesAsSlice([4]u8, renderer.pixels()), 0..) |was, is, index| {
        if (std.mem.eql(u8, &was, &is)) continue;
        const at: PixelRect = .{ .x = @intCast(index % renderer.size[0]), .y = @intCast(index / renderer.size[0]), .w = 1, .h = 1 };
        try testing.expect(renderer.areas_drawn.holds(at));
        spread += @intFromBool(!core.scene.damage.holds(at));
    }
    try testing.expect(spread != 0);
}

/// A window under one sheet of glass, as a program with a translucent window
/// has: a badge behind it, and over it a picture that a panel of glass of its
/// own covers in part, a card in that panel, and a faded row.
const GlassWindow = struct {
    pub const Props = struct { look: *const Look };

    /// The colors of each, and how much of the row shows.
    const Look = struct {
        behind: Color = .rgb(0x2563eb),
        picture: Color = .rgb(0xdc2626),
        card: Color = .rgb(0x16a34a),
        row: Color = .rgb(0x111827),
        fade: f32 = 0.5,
        radius: f32 = 6,
    };

    pub fn render(_: *GlassWindow, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(4), .background = .rgb(0xf4f1ea) });
        defer ui.close(page);
        ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 16 }, .background = props.look.behind }));
        const sheet = ui.open(.{ .position = .absolute, .inset = &.{ .left = .{ .fixed = 0 }, .top = .{ .fixed = 0 } }, .width = .fill, .height = .fill, .radius = .all(8), .padding = .all(10), .gap = 6, .background = .rgba(0xffffff60), .backdrop_filter = &.{ .{ .blur = 4 }, .{ .saturate = 1.4 } } });
        defer ui.close(sheet);
        _ = ui.mount(Swatch, .{ .color = props.look.picture }, .{ .id = .named("picture"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 } });
        const row = ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 12 }, .opacity = props.look.fade });
        _ = ui.mount(Swatch, .{ .color = props.look.row }, .{ .id = .named("row"), .width = .fill, .height = .fill });
        ui.close(row);
        const panel = ui.open(.{ .position = .absolute, .inset = &.{ .left = .{ .fixed = 50 }, .top = .{ .fixed = 20 } }, .width = .{ .fixed = 60 }, .height = .{ .fixed = 50 }, .padding = .all(8), .radius = .all(props.look.radius), .background = .rgba(0x00000030), .backdrop_filter = &.{.{ .blur = 2 }} });
        defer ui.close(panel);
        _ = ui.mount(Swatch, .{ .color = props.look.card }, .{ .id = .named("card"), .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 } });
    }

    const Swatch = struct {
        pub const Props = struct { color: Color };

        pub fn render(_: *Swatch, ui: *Ui, props: Swatch.Props) !void {
            ui.close(ui.open(.{ .width = .fill, .height = .fill, .radius = .all(3), .background = props.color, .border = .{ .widths = .all(1), .color = .rgb(0x000000) } }));
        }
    };
};

test "a change over a backdrop filter draws only where it shows, and the picture a whole redraw draws, at scale 1 and 2" {
    for ([_]f32{ 1, 2 }) |scale| {
        var look: GlassWindow.Look = .{};
        var window: TestWindow = try .init(testing.allocator, testing.io, GlassWindow, .{ .look = &look }, .{ .has_damage = true, .size = .{ .w = 140, .h = 100 }, .scale = scale });
        defer window.deinit();
        const size = window.core.scene.pixelSize();
        var partial: Renderer = try .init(testing.allocator, testing.io, .headless, size);
        defer partial.deinit();
        var whole: Renderer = try .init(testing.allocator, testing.io, .headless, size);
        defer whole.deinit();
        const all = @as(u64, size[0]) * size[1];
        const steps = [_]struct { look: GlassWindow.Look, most: u64 }{
            .{ .look = .{}, .most = all },
            // The picture lies behind the panel, which filters it again.
            .{ .look = .{ .picture = .rgb(0xfacc15) }, .most = all / 2 },
            .{ .look = .{ .picture = .rgb(0xfacc15), .card = .rgb(0x9333ea) }, .most = all / 20 },
            .{ .look = .{ .picture = .rgb(0xfacc15), .card = .rgb(0x9333ea), .row = .rgb(0xffffff) }, .most = all / 2 },
            .{ .look = .{ .picture = .rgb(0xfacc15), .card = .rgb(0x111111), .row = .rgb(0xffffff), .fade = 0.9 }, .most = all / 2 },
            .{ .look = .{ .picture = .rgb(0xfacc15), .card = .rgb(0x111111), .row = .rgb(0xffffff), .fade = 0.9, .radius = 20 }, .most = all },
            .{ .look = .{ .behind = .rgb(0x000000), .card = .rgb(0x111111), .radius = 20 }, .most = all },
            .{ .look = .{ .behind = .rgb(0x000000), .card = .rgb(0xffffff), .radius = 20 }, .most = all / 20 },
        };
        for (steps, 0..) |step, at| {
            errdefer std.debug.print("step {d} at scale {d}: {d} of {d} pixels\n", .{ at, scale, partial.pixels_drawn, all });
            look = step.look;
            window.invalidate();
            while (window.needsFrame()) {
                if (!try window.core.update(&window.text)) continue;
                try partial.draw(&window.core.scene);
                whole.is_kept = false;
                for (whole.kept.items) |*kept| kept.is_drawn = false;
                try whole.draw(&window.core.scene);
                window.core.scene.uploads.clearRetainingCapacity();
                window.core.scene.upload_bytes.clearRetainingCapacity();
                window.core.scene.damage.clear();
                try testing.expectEqualSlices(u8, whole.pixels(), partial.pixels());
                try testing.expect(partial.pixels_drawn <= step.most);
            }
        }
    }
}

/// Two sheets of glass that overlap, over a view with a dot that only the
/// second lies on, which turns black while the pointer is on the view.
const TwoSheets = struct {
    pub const Props = struct {};

    const source =
        \\.dot { background-color: #dc2626 }
        \\.page:hover .dot { background-color: #000000 }
    ;

    pub fn render(_: *TwoSheets, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        _ = ui.mount(Page, .{}, .{ .id = .named("page"), .width = .fill, .height = .fill });
        for ([_]f32{ 0, 40 }) |left| {
            ui.close(ui.open(.{ .position = .absolute, .inset = &.{ .left = .{ .fixed = left }, .top = .{ .fixed = 0 } }, .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .background = .rgba(0x2563eb40), .backdrop_filter = &.{.{ .blur = 3 }} }));
        }
    }

    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *Page, ui: *Ui, _: Page.Props) !void {
            const page = ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill, .padding = .{ .left = 80, .top = 20 }, .background = .rgb(0xf4f1ea), .clickable = true, .classes = comptime &.{.named("page")} });
            defer ui.close(page);
            ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .classes = comptime &.{.named("dot")} }));
        }
    };
};

test "a backdrop filter that the area of a later one reaches filters again" {
    var window: TestWindow = try .init(testing.allocator, testing.io, TwoSheets, .{}, .{ .has_damage = true, .size = .{ .w = 120, .h = 60 } });
    defer window.deinit();
    try window.setSheet(TwoSheets.source, null);
    var partial: Renderer = try .init(testing.allocator, testing.io, .headless, window.core.scene.pixelSize());
    defer partial.deinit();
    for ([_]bool{ false, true }) |hovers| {
        if (hovers) try window.dispatch(.{ .pointer_move = .{ .x = 110, .y = 30 } });
        try testing.expect(try window.core.update(&window.text));
        try partial.draw(&window.core.scene);
        window.core.scene.damage.clear();
        var whole: Renderer = try .init(testing.allocator, testing.io, .headless, window.core.scene.pixelSize());
        defer whole.deinit();
        try whole.draw(&window.core.scene);
        try testing.expectEqualSlices(u8, whole.pixels(), partial.pixels());
    }
}

/// Tiles, each a view of its own, under panes of glass that may cover each
/// other.
const Panes = struct {
    pub const Props = struct { look: *const Look };

    const columns = 9;
    const rows = 6;

    const Look = struct {
        tiles: [columns * rows]Color = @splat(.rgb(0xf4f1ea)),
        panes: [3]Pane,
        fade: f32 = 1,
    };

    const Pane = struct { rect: Rect, filters: [2]style.Filter, radius: f32, opacity: f32, is_cut: bool, tint: Color = .rgba(0xffffff50) };

    pub fn render(_: *Panes, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x204060), .opacity = props.look.fade });
        defer ui.close(page);
        for (props.look.tiles, 0..) |color, index| {
            const left: f32 = @floatFromInt(16 * (index % columns));
            const top: f32 = @floatFromInt(16 * (index / columns));
            _ = ui.mount(Tile, .{ .color = color }, .{ .id = .index(index), .position = .absolute, .inset = &.{ .left = .{ .fixed = left }, .top = .{ .fixed = top } }, .width = .{ .fixed = 11 }, .height = .{ .fixed = 13 } });
        }
        for (&props.look.panes) |*pane| ui.close(ui.open(.{
            .position = .absolute,
            .inset = &.{ .left = .{ .fixed = pane.rect.x }, .top = .{ .fixed = pane.rect.y } },
            .width = .{ .fixed = pane.rect.w },
            .height = .{ .fixed = pane.rect.h },
            .radius = .all(pane.radius),
            .opacity = pane.opacity,
            .background = pane.tint,
            .clip_path = if (pane.is_cut) comptime &.{ .shape = .{ .inset = .{ .left = .pixels(4), .top = .pixels(3) } } } else null,
            .backdrop_filter = &pane.filters,
        }));
    }

    const Tile = struct {
        pub const Props = struct { color: Color };

        pub fn render(_: *Tile, ui: *Ui, props: Tile.Props) !void {
            ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = props.color }));
        }
    };
};

test "a change behind backdrop filters of any size and blur draws what a whole redraw draws, and less" {
    var prng: std.Random.DefaultPrng = .init(83);
    const random = prng.random();
    // Of narrow blurs and of wide ones, which run over cells of several pixels.
    var drawn: [2]u64 = @splat(0);
    var most: [2]u64 = @splat(0);
    for (0..24) |round| {
        const is_wide = round >= 12;
        const scale: f32 = ([_]f32{ 1, 1.5, 2 })[round % 3];
        const page: geometry.Size = if (is_wide) .{ .w = 260 / scale, .h = 180 / scale } else .{ .w = 140, .h = 96 };
        // Every fourth page is a group of its own around the panes.
        var look: Panes.Look = .{ .panes = undefined, .fade = if (round % 4 == 3) 0.8 else 1 };
        for (&look.panes) |*pane| pane.* = .{
            .rect = if (is_wide)
                .{ .x = random.float(f32) * 40 - 20, .y = random.float(f32) * 40 - 20, .w = (0.5 + random.float(f32) * 0.6) * page.w, .h = (0.5 + random.float(f32) * 0.6) * page.h }
            else
                .{ .x = random.float(f32) * 90 - 10, .y = random.float(f32) * 60 - 10, .w = 6 + random.float(f32) * 90, .h = 6 + random.float(f32) * 70 },
            .filters = .{ .{ .blur = if (is_wide) ([_]f32{ 5.99, 6, 12, 15.99, 16, 40 })[random.uintLessThan(usize, 6)] / scale else if (random.boolean()) 1.5 else random.float(f32) * 6 }, .{ .saturate = 1.5 } },
            .radius = random.float(f32) * 12,
            .opacity = if (random.boolean()) 1 else 0.7,
            .is_cut = random.boolean(),
        };
        var window: TestWindow = try .init(testing.allocator, testing.io, Panes, .{ .look = &look }, .{ .has_damage = true, .size = page, .scale = scale });
        defer window.deinit();
        const size = window.core.scene.pixelSize();
        var partial: Renderer = try .init(testing.allocator, testing.io, .headless, size);
        defer partial.deinit();
        for (0..@as(usize, if (is_wide) 8 else 24)) |turn| {
            errdefer std.debug.print("round {d}, turn {d}, scale {d}, fade {d}: {any}\n", .{ round, turn, scale, look.fade, look.panes });
            if (random.uintLessThan(u8, 6) == 0)
                look.panes[random.uintLessThan(usize, 3)].tint = .rgba(random.int(u24) * @as(u32, 256) + 90)
            else for (0..1 + random.uintLessThan(usize, 2)) |_| {
                look.tiles[random.uintLessThan(usize, look.tiles.len)] = .rgb(random.int(u24));
            }
            window.invalidate();
            try testing.expect(try window.core.update(&window.text));
            try partial.draw(&window.core.scene);
            window.core.scene.damage.clear();
            var whole: Renderer = try .init(testing.allocator, testing.io, .headless, size);
            defer whole.deinit();
            try whole.draw(&window.core.scene);
            try testing.expectEqualSlices(u8, whole.pixels(), partial.pixels());
            if (turn == 0) continue;
            drawn[@intFromBool(is_wide)] += partial.pixels_drawn;
            most[@intFromBool(is_wide)] += whole.pixels_drawn;
        }
    }
    errdefer std.debug.print("{any} of {any} pixels\n", .{ drawn, most });
    try testing.expect(drawn[0] < most[0] / 3);
    try testing.expect(drawn[1] < most[1] / 3 * 2);
}

/// A box whose text clips its background, in a color of its own.
const ClippedText = struct {
    pub const Props = struct { color: *const Color };

    pub fn render(_: *ClippedText, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .width = .fill, .height = .fill, .background = props.color.*, .backgrounds = &.{.{ .image = .none, .clip = .text }} });
        defer ui.close(box);
        ui.write("A B", .{ .size = 20, .color = .transparent });
    }
};

test "a new color of a background that its text clips draws inside the text alone" {
    var color: Color = .rgb(0xdc2626);
    var window: TestWindow = try .init(testing.allocator, testing.io, ClippedText, .{ .color = &color }, .{ .has_damage = true, .size = .{ .w = 40, .h = 24 } });
    defer window.deinit();
    var partial: Renderer = try .init(testing.allocator, testing.io, .headless, window.core.scene.pixelSize());
    defer partial.deinit();
    var whole: Renderer = try .init(testing.allocator, testing.io, .headless, window.core.scene.pixelSize());
    defer whole.deinit();
    for ([_]Color{ .rgb(0xdc2626), .rgb(0x000000) }) |next| {
        color = next;
        window.invalidate();
        try testing.expect(try window.core.update(&window.text));
        try partial.draw(&window.core.scene);
        try testing.expectEqual(1, partial.kept.items.len);
        whole.is_kept = false;
        for (whole.kept.items) |*kept| kept.is_drawn = false;
        try whole.draw(&window.core.scene);
        window.core.scene.uploads.clearRetainingCapacity();
        window.core.scene.upload_bytes.clearRetainingCapacity();
        window.core.scene.damage.clear();
        try testing.expectEqualSlices(u8, whole.pixels(), partial.pixels());
    }
}

test "a scene with no damage draws nothing" {
    var cells: [4]u8 = @splat(0x40);
    var clicks: u32 = 0;
    var fade: f32 = 1;
    var pair: Pair = undefined;
    try pair.init(.{ .cells = &cells, .clicks = &clicks, .fade = &fade }, .{ .size = .{ .w = 60, .h = 50 } });
    defer pair.deinit();
    const before = try testing.allocator.dupe(u8, pair.partial.pixels());
    defer testing.allocator.free(before);
    try pair.partial.draw(&pair.window.core.scene);
    try testing.expectEqual(0, pair.partial.pixels_drawn);
    try testing.expectEqualSlices(u8, before, pair.partial.pixels());
}

/// The testing platform and text stack, with this renderer.
const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};

test "a window on the software renderer works out its damage unasked" {
    var cells: [4]u8 = @splat(0x40);
    var clicks: u32 = 0;
    var fade: f32 = 1;
    var window: @import("../Window.zig").Window(Software) = try .init(testing.allocator, testing.io, Panel, .{ .cells = &cells, .clicks = &clicks, .fade = &fade }, .{ .size = .{ .w = 120, .h = 110 } });
    defer window.deinit();
    try testing.expect(window.core.scene.has_damage);
    try window.frame();
    const all = @as(u64, window.renderer.size[0]) * window.renderer.size[1];
    try testing.expectEqual(all, window.renderer.pixels_drawn);
    try window.dispatch(.{ .pointer_move = .{ .x = 14, .y = 26 } });
    try window.frame();
    try testing.expect(window.renderer.pixels_drawn > 0 and window.renderer.pixels_drawn < all / 4);
}

/// A window of glass: stripes of three colors under a box with rounded
/// corners, a translucent fill, a line of text and a backdrop filter, with
/// an element that has a mask and one that has a filter inside it when
/// `Props` asks.
const Glass = struct {
    pub const Props = struct {
        backdrop: []const style.Filter,
        has_mask: bool = false,
        has_filter: bool = false,
        /// Whether the corners of the page cut the glass.
        is_cut: bool = false,
        /// What the glass fades and filters itself by.
        opacity: f32 = 1,
        filter: []const style.Filter = &.{},
    };

    const stripes = [_]style.Background{.{ .image = .{ .linear = .{ .angle = 30, .repeating = true, .stops = &.{
        .{ .color = .rgb(0xe5484d), .at = .pixels(0) },
        .{ .color = .rgb(0xe5484d), .at = .pixels(5) },
        .{ .color = .rgb(0x3e63dd), .at = .pixels(5) },
        .{ .color = .rgb(0x3e63dd), .at = .pixels(10) },
        .{ .color = .rgb(0xf5d90a), .at = .pixels(10) },
        .{ .color = .rgb(0xf5d90a), .at = .pixels(15) },
    } } } }};
    const fade: style.Background = .{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = .rgba(0x000000ff) }, .{ .color = .rgba(0x00000000) } } } } };
    const soft = [_]style.Filter{.{ .blur = 2 }};

    pub fn render(_: *Glass, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(if (props.is_cut) 2 else 6), .backgrounds = &stripes, .radius = .all(if (props.is_cut) 32 else 0), .clip = props.is_cut });
        defer ui.close(page);
        const glass = ui.open(.{ .width = .fill, .height = .fill, .gap = 4, .padding = .all(8), .radius = .all(9), .background = .rgba(0xfafaf985), .backdrop_filter = props.backdrop, .opacity = props.opacity, .filter = props.filter });
        defer ui.close(glass);
        ui.write("Glass", .{ .size = 12, .color = .rgb(0x2e3436) });
        if (props.has_mask) ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 8 }, .background = .rgb(0x30a46c), .images = &.{ .mask = &.{fade} } }));
        if (props.has_filter) ui.close(ui.open(.{ .width = .{ .fixed = 12 }, .height = .{ .fixed = 6 }, .background = .rgb(0x000000), .filter = &soft }));
    }
};

/// A window of `Glass` on the testing backend, whose scene a software
/// renderer from `gpa` draws.
const GlassFrame = struct {
    window: TestWindow,
    renderer: Renderer,

    fn init(frame: *GlassFrame, gpa: Allocator, props: Glass.Props, scale: f32) !void {
        frame.window = try .init(testing.allocator, testing.io, Glass, props, .{ .size = .{ .w = 96, .h = 64 }, .scale = scale });
        errdefer frame.window.deinit();
        _ = try frame.window.core.update(&frame.window.text);
        frame.renderer = try .init(gpa, testing.io, .headless, frame.window.core.scene.pixelSize());
    }

    fn deinit(frame: *GlassFrame) void {
        frame.renderer.deinit();
        frame.window.deinit();
    }

    /// Draws all of the scene, its groups' records too.
    fn draw(frame: *GlassFrame) !void {
        frame.renderer.is_kept = false;
        for (frame.renderer.kept.items) |*kept| kept.is_drawn = false;
        try frame.renderer.draw(&frame.window.core.scene);
    }
};

test "a backdrop that runs a row at a time draws the bytes that a plane of what is behind it draws, cut, faded and in a texture too, at scale 1 and 2" {
    // A shadow of no color changes no pixel, and keeps a list from running
    // a row at a time.
    const clear_shadow: style.Filter = .{ .drop_shadow = .{ .color = .rgba(0x00000000) } };
    const blurred = [_]style.Filter{ .{ .saturate = 1.25 }, .{ .blur = 3 }, .{ .brightness = 0.9 } };
    const colored = [_]style.Filter{ .{ .grayscale = 0.5 }, .{ .hue_rotate = 40 } };
    const lists = [_][2][]const style.Filter{
        .{ &blurred, &(blurred ++ [_]style.Filter{clear_shadow}) },
        .{ &colored, &(colored ++ [_]style.Filter{clear_shadow}) },
    };
    for (lists) |pair| {
        try testing.expect(effects.RowFilter.of(pair[0]) != null);
        try testing.expect(effects.RowFilter.of(pair[1]) == null);
        for ([_]Glass.Props{
            .{ .backdrop = &.{} },
            .{ .backdrop = &.{}, .is_cut = true },
            .{ .backdrop = &.{}, .opacity = 0.6 },
            .{ .backdrop = &.{}, .is_cut = true, .filter = &.{.{ .brightness = 0.8 }} },
        }) |look| for ([_]f32{ 1, 2 }) |scale| {
            var props = look;
            props.has_mask = true;
            props.backdrop = pair[0];
            var by_rows: GlassFrame = undefined;
            try by_rows.init(testing.allocator, props, scale);
            defer by_rows.deinit();
            try by_rows.draw();
            props.backdrop = pair[1];
            var by_plane: GlassFrame = undefined;
            try by_plane.init(testing.allocator, props, scale);
            defer by_plane.deinit();
            try by_plane.draw();
            try testing.expectEqualSlices(u8, by_plane.renderer.pixels(), by_rows.renderer.pixels());
            const middle = by_rows.renderer.pixels()[((by_rows.renderer.size[1] / 2) * by_rows.renderer.size[0] + by_rows.renderer.size[0] / 2) * 4 ..][0..4];
            for ([_][3]u8{ .{ 0xe5, 0x48, 0x4d }, .{ 0x3e, 0x63, 0xdd }, .{ 0xf5, 0xd9, 0x0a } }) |stripe| try testing.expect(!std.mem.eql(u8, &stripe, middle[0..3]));
        };
    }
}

/// The bytes the lists of `renderer` hold room for, past its image and its
/// atlas pages.
fn listBytes(renderer: *const Renderer) usize {
    var bytes = renderer.half_planes.capacity * @sizeOf(space.HalfPlane) +
        renderer.open_groups.capacity * @sizeOf(OpenGroup) +
        renderer.kept.capacity * @sizeOf(Kept) + renderer.backdrops.capacity * @sizeOf([2]u32) +
        renderer.cuts.capacity * @sizeOf(ClipCurve) + renderer.cut_rows.capacity * @sizeOf(Outline.Rows) +
        renderer.scratch.capacity * @sizeOf(effects.Color) +
        renderer.kernel.capacity * @sizeOf(f32) + renderer.clip_cut.capacityBytes() + renderer.backdrop_cut.capacityBytes();
    for (renderer.cut_rows.items) |*rows| bytes += rows.capacityBytes();
    for (renderer.kept.items) |kept| {
        bytes += (kept.pixels.capacity + kept.mask_pixels.capacity + kept.backdrop.colors.capacity) * @sizeOf(effects.Color) + kept.total_pixels.capacity * @sizeOf(f32) + kept.backdrop.bytes.capacity * 4;
    }
    return bytes;
}

test "a frame with a backdrop blur holds its group's layer, the ring of its blur and a row, and no plane of what is behind" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    const backdrop = [_]style.Filter{ .{ .blur = 4 }, .{ .saturate = 1.25 } };
    var frame: GlassFrame = undefined;
    try frame.init(failing.allocator(), .{ .backdrop = &backdrop }, 1);
    defer frame.deinit();
    const width: usize = frame.renderer.size[0];
    const height: usize = frame.renderer.size[1];
    const image_bytes = failing.allocated_bytes;
    try frame.draw();
    const held = failing.allocated_bytes - failing.freed_bytes - image_bytes;

    try testing.expectEqual(1, frame.renderer.kept.items.len);
    const kept = frame.renderer.kept.items[0];
    // The blur reaches 12 pixels, so the ring holds 25 of the glass's rows,
    // and one row more.
    try testing.expectEqual((2 * 12 + 1 + 1) * @as(usize, kept.bounds.w), frame.renderer.scratch.capacity);
    try testing.expectEqual(@as(usize, kept.bounds.w) * kept.bounds.h, kept.pixels.capacity);
    try testing.expectEqual(0, kept.mask_pixels.capacity);
    // The text's page holds the rows its glyphs reached, and the pictures'
    // page none.
    var lowest: usize = 0;
    for (frame.window.core.scene.uploads.items) |upload| lowest = @max(lowest, @as(usize, upload.rect.y) + upload.rect.h);
    try testing.expect(lowest > 0 and lowest < atlas_page_size / 8);
    try testing.expectEqual(lowest * atlas_page_size, frame.renderer.pages.get(.a8)[0].items.len);
    try testing.expectEqual(0, frame.renderer.pages.get(.rgba8)[0].capacity);
    // Nothing else. The text's page has room for all its rows, but the
    // frame wrote only those its glyphs reached, and memory that is never
    // written takes none of the system's.
    const page_bytes = atlas_page_size * atlas_page_size;
    try testing.expectEqual(page_bytes, frame.renderer.pages.get(.a8)[0].capacity);
    try testing.expectEqual(listBytes(&frame.renderer) + page_bytes, held);
    const written = held - (page_bytes - lowest * atlas_page_size);
    // Less than the layer and a plane of what is behind the glass.
    try testing.expect(written < (kept.pixels.capacity + width * height) * @sizeOf(effects.Color));
}

test "a warm frame of a backdrop, a mask and a filter allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    const backdrop = [_]style.Filter{ .{ .blur = 4 }, .{ .saturate = 1.25 } };
    // A shadow takes the backdrop off the rows, onto a plane.
    const shadowed = [_]style.Filter{ .{ .blur = 2 }, .{ .drop_shadow = .{ .offset = .{ .x = 1, .y = 1 }, .blur = 1, .color = .rgba(0x00000080) } } };
    for ([_][]const style.Filter{ &backdrop, &shadowed }) |filters| {
        var frame: GlassFrame = undefined;
        try frame.init(failing.allocator(), .{ .backdrop = filters, .has_mask = true, .has_filter = true }, 1);
        defer frame.deinit();
        try frame.draw();
        try testing.expectEqual(3, frame.renderer.groups_drawn);
        for (0..2) |_| {
            const before = failing;
            try frame.draw();
            try testing.expectEqual(3, frame.renderer.groups_drawn);
            try testing.expectEqual(before.allocations, failing.allocations);
            try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        }
    }
}

test "an atlas page grows to the rows its uploads reach, and keeps what they held" {
    var scene: Scene = .empty;
    defer scene.deinit(testing.allocator);
    var renderer: Renderer = try .init(testing.allocator, testing.io, .headless, .{ 4, 4 });
    defer renderer.deinit();
    try addTexels(&scene, .a8, 1, .{ .x = 3, .y = 5, .w = 2, .h = 2 }, &.{ 10, 20, 30, 40 });
    try renderer.draw(&scene);
    try testing.expectEqual(7 * atlas_page_size, renderer.pages.get(.a8)[1].items.len);
    try testing.expectEqual(0, renderer.pages.get(.a8)[0].capacity);
    const room = renderer.pages.get(.a8)[1].allocatedSlice();
    scene.uploads.clearRetainingCapacity();
    scene.upload_bytes.clearRetainingCapacity();
    try addTexels(&scene, .a8, 1, .{ .x = 0, .y = 40, .w = 1, .h = 1 }, &.{50});
    try renderer.draw(&scene);
    try testing.expectEqual(41 * atlas_page_size, renderer.pages.get(.a8)[1].items.len);
    try testing.expectEqual(room.ptr, renderer.pages.get(.a8)[1].allocatedSlice().ptr);
    try testing.expectEqual(atlas_page_size * atlas_page_size, room.len);
    try testing.expectEqual(40, renderer.texel(.a8, 1, .{ 4, 6 })[0]);
    try testing.expectEqual(50, renderer.texel(.a8, 1, .{ 0, 40 })[0]);
    try testing.expectEqual(0, renderer.texel(.a8, 1, .{ 0, 20 })[0]);
    try testing.expectEqual(0, renderer.texel(.a8, 1, .{ 5, 2000 })[0]);
}
