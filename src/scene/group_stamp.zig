//! What tells a renderer that an effect group looks as it did before, and that
//! what is behind it does, so that it keeps the picture of the group's
//! backdrop filter.

const std = @import("std");
const Allocator = std.mem.Allocator;
const context_stamp = @import("context_stamp.zig");
const geometry = @import("../geometry.zig");
const scenes = @import("../scene.zig");
const space = @import("../space.zig");
const style = @import("../style.zig");
const Curve = scenes.Curve;
const Group = scenes.Group;
const PixelRect = scenes.PixelRect;
const Scene = scenes.Scene;
const Stops = @import("Stops.zig");

/// Where a group opens: at record `record` of segment `segment`, which item
/// `item` of the scene holds.
pub const Open = struct { item: u32, segment: u32, record: u32 };

/// A hash of what a target `size` device pixels large holds inside `reads`
/// when the walk of the items reaches `open`: the window's background and
/// each item before it that reaches there. An item of a segment that draws in
/// the group or after it too counts by its records, since a change there moves
/// the segment's generation. `half_planes` is the renderer's, as `emitContext`
/// takes it.
pub fn behind(scene: *const Scene, gpa: Allocator, half_planes: *std.ArrayList(space.HalfPlane), open: Open, reads: PixelRect, size: [2]u32) Allocator.Error!u64 {
    var hasher: std.hash.Wyhash = .init(0);
    hasher.update(std.mem.asBytes(&scene.background));
    const has_extras = scene.videos.entries.items.len != 0 or scene.spatial.items.len != 0;
    for (scene.items.items[0 .. open.item + 1], 0..) |item, index| {
        const end = if (index == open.item) open.record else item.first + item.len;
        if (end <= item.first) continue;
        const segment = &scene.segments.items[item.segment];
        const placement = scene.placements.items[item.placement];
        // A segment draws inside its bounds, and one made by hand that
        // leaves them empty may draw anywhere.
        const bounds = segment.bounds;
        if (bounds.w > 0 and bounds.h > 0) {
            const placed: geometry.Rect = .{ .x = placement.offset.x + bounds.x, .y = placement.offset.y + bounds.y, .w = bounds.w, .h = bounds.h };
            if (!PixelRect.of(scenes.intersect(placed, placement.clip), scene.scale, size).overlaps(reads)) continue;
        }
        hasher.update(std.mem.asBytes(&item.segment));
        hasher.update(std.mem.asBytes(&item.first));
        hasher.update(std.mem.asBytes(&end));
        hasher.update(std.mem.asBytes(&placement));
        hashCurves(&hasher, scene, scene.curveOf(item.placement));
        const records = segment.records.items[item.first..end];
        if (item.segment == open.segment or isIn(scene.items.items[open.item + 1 ..], item.segment)) {
            hasher.update(std.mem.sliceAsBytes(records));
            for (records) |record| {
                const mark = record.groupOf() orelse continue;
                if (mark.part == .open) hashGroup(&hasher, &scene.effects.items[item.segment].groups.items[mark.index]);
            }
            hasher.update(std.mem.asBytes(&texelMovesIn(scene, item.segment, records)));
        } else {
            hasher.update(std.mem.asBytes(&[_]u32{ segment.generation, scene.texelMovesOf(item.segment) }));
            // A group fades and a picture moves with no record changed.
            if (item.segment < scene.effects.items.len) for (scene.effects.items[item.segment].groups.items) |group| {
                hasher.update(std.mem.asBytes(&group.alpha));
                if (group.picture) |shown| hashPicture(&hasher, shown);
            };
        }
        if (!has_extras) continue;
        var stops: Stops = .init(scene, .{ .segment = item.segment, .first = item.first, .len = end - item.first, .placement = item.placement }, true);
        while (stops.next()) |at| {
            const record = segment.records.items[at];
            if (record.contextIndex() != null) hasher.update(std.mem.asBytes(&try context_stamp.of(scene, gpa, half_planes, item.segment, record)));
            if (record.videoIndex()) |video| hashVideo(&hasher, scene, video);
        }
    }
    return hasher.final();
}

/// Whether an item of `items` draws records of segment `segment`.
fn isIn(items: []const scenes.DrawItem, segment: u32) bool {
    return for (items) |item| {
        if (item.segment == segment) break true;
    } else false;
}

/// How often texels that `records` of segment `segment` draw changed while the
/// records stayed. Those of a picture may be of another picture of the segment.
/// Those of a glyph change only where the atlas starts over, which counts for
/// every segment.
fn texelMovesIn(scene: *const Scene, segment: u32, records: []const scenes.Record) u32 {
    return for (records) |record| {
        if (record.kind == .image) break scene.texelMovesOf(segment);
    } else scene.shared_texel_moves;
}

/// Adds to `hasher` what records `first` up to `end` of segment `segment` draw
/// in placement `placement`, an index into the scene's placements: the records,
/// their texels and the curves that cut them. An effect group that the records
/// open, a 3D context and a video each count by a stamp of their own.
pub fn hashRecords(hasher: *std.hash.Wyhash, scene: *const Scene, segment: u32, first: u32, end: u32, placement: u32) void {
    const records = scene.segments.items[segment].records.items[first..end];
    hasher.update(std.mem.sliceAsBytes(records));
    hasher.update(std.mem.asBytes(&texelMovesIn(scene, segment, records)));
    hashCurves(hasher, scene, scene.curveOf(placement));
}

/// A hash of everything of `group` that draws.
pub fn look(group: *const Group) u64 {
    var hasher: std.hash.Wyhash = .init(0);
    hashGroup(&hasher, group);
    return hasher.final();
}

/// `look` of `group` but for what changes how it shows and no texel of its
/// texture: its opacity and its picture.
pub fn lookOfTexture(group: *const Group) u64 {
    var still = group.*;
    still.alpha = 1;
    still.picture = null;
    return look(&still);
}

/// Adds to `hasher` the curves that cut what `curve`, an index into the
/// scene's curves or `Curve.none`, cuts: it and those around it.
pub fn hashCurves(hasher: *std.hash.Wyhash, scene: *const Scene, curve: u32) void {
    var at = curve;
    while (at != Curve.none) : (at = scene.curves.items[at].parent) hasher.update(std.mem.asBytes(&scene.curves.items[at]));
}

/// Adds to `hasher` the picture that entry `index` of the scene's videos
/// shows. A new picture changes no record, so what is drawn around a video is
/// kept only while the video shows the same picture.
pub fn hashVideo(hasher: *std.hash.Wyhash, scene: *const Scene, index: u32) void {
    const player = scene.videos.playerAt(index) orelse return;
    const shown = player.showing() orelse return;
    hasher.update(std.mem.asBytes(&shown.stamp));
}

/// Adds to `hasher` everything of `group` that draws, field by field, since
/// a float or a union may hold bytes between its fields that are not part
/// of its value.
fn hashGroup(hasher: *std.hash.Wyhash, group: *const Group) void {
    hasher.update(std.mem.asBytes(&group.box));
    hasher.update(std.mem.asBytes(&group.radii));
    hashFilters(hasher, group.filter);
    hashFilters(hasher, group.backdrop_filter);
    if (group.clip_path) |*figure| figure.hash(hasher);
    if (group.backdrop_path) |figure| figure.hash(hasher);
    hasher.update(std.mem.asBytes(&@backingInt(group.blend)));
    hasher.update(std.mem.asBytes(&group.alpha));
    hasher.update(std.mem.asBytes(&group.backdrop_alpha));
    if (group.picture) |shown| hashPicture(hasher, shown);
}

/// Adds to `hasher` where a group shows its texture as a picture, and how.
pub fn hashPicture(hasher: *std.hash.Wyhash, shown: *const scenes.Picture) void {
    hasher.update(std.mem.asBytes(&shown.from));
    hasher.update(std.mem.asBytes(&shown.to));
    hasher.update(std.mem.asBytes(&shown.opacity));
    hasher.update(std.mem.asBytes(&@backingInt(shown.blend)));
}

fn hashFilters(hasher: *std.hash.Wyhash, filters: []const style.Filter) void {
    for (filters) |filter| {
        hasher.update(std.mem.asBytes(&@backingInt(std.meta.activeTag(filter))));
        switch (filter) {
            .blur, .brightness, .contrast, .grayscale, .hue_rotate, .invert, .opacity, .saturate, .sepia => |amount| hasher.update(std.mem.asBytes(&amount)),
            .drop_shadow => |cast| {
                hasher.update(std.mem.asBytes(&cast.offset));
                hasher.update(std.mem.asBytes(&cast.blur));
                hasher.update(std.mem.asBytes(&cast.color));
                if (cast.bend) |bend| hasher.update(std.mem.asBytes(bend));
            },
            .color_matrix => |matrix| hasher.update(std.mem.asBytes(matrix)),
            .url => |id| hasher.update(id),
        }
    }
}
