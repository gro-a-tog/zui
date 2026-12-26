//! A renderer that draws nothing and keeps a pointer to the scene it was
//! handed, so a frame on this backend costs what building the scene costs.
//! The scene is the window's own, which lives as long as the window stays
//! where it is.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const backend = @import("../backend.zig");
const Rect = @import("../geometry.zig").Rect;
const Record = @import("../scene.zig").Record;
const Scene = @import("../scene.zig").Scene;
const intersect = @import("../scene.zig").intersect;
const Renderer = @This();

/// The scene of the last `draw`.
scene: ?*const Scene = null,
/// The size it was last given, in device pixels.
size: [2]u32,
/// How many scenes it was handed.
draws: u32 = 0,

pub fn init(gpa: Allocator, io: Io, surface: backend.Surface, size: [2]u32) !Renderer {
    _ = gpa;
    _ = io;
    _ = surface;
    return .{ .size = size };
}

pub fn deinit(renderer: *Renderer) void {
    renderer.* = undefined;
}

pub fn resize(renderer: *Renderer, size: [2]u32) !void {
    renderer.size = size;
}

pub fn draw(renderer: *Renderer, scene: *const Scene) !void {
    renderer.scene = scene;
    renderer.draws += 1;
}

/// How many records the views of the last scene draw, leaving out the
/// scrollbars that the window draws over them, which `bars` has.
pub fn count(renderer: *const Renderer) usize {
    const scene = renderer.scene orelse return 0;
    var total: usize = 0;
    for (scene.items.items) |item| {
        if (item.segment != scene.bars.segment) total += item.len;
    }
    return total;
}

/// A record as the last scene draws it: its rectangle in window coordinates,
/// the clip of its placement, outside of which nothing of it shows, and how
/// far its placement and the groups around it fade it.
pub const Placed = struct {
    record: Record,
    clip: Rect,
    opacity: f32,

    /// What of the record shows: its rectangle, cut by its clip.
    pub fn shown(drawn: Placed) Rect {
        return intersect(drawn.record.rect, drawn.clip);
    }
};

/// Every record the views of the last scene draw, in the order a renderer
/// draws them, with its rectangle in window coordinates, its clip and its
/// opacity. The caller frees the result.
pub fn placed(renderer: *const Renderer, gpa: Allocator) Allocator.Error![]Placed {
    const scene = renderer.scene orelse return &.{};
    const result = try gpa.alloc(Placed, renderer.count());
    errdefer gpa.free(result);
    // The alpha of each group open, times those around it.
    var alphas: std.ArrayList(f32) = .empty;
    defer alphas.deinit(gpa);
    var i: usize = 0;
    for (scene.items.items) |item| {
        if (item.segment == scene.bars.segment) continue;
        const placement = scene.placements.items[item.placement];
        for (scene.segments.items[item.segment].records.items[item.first..][0..item.len]) |record| {
            if (record.groupOf()) |mark| switch (mark.part) {
                .open => try alphas.append(gpa, (alphas.getLastOrNull() orelse 1) * scene.effects.items[item.segment].groups.items[mark.index].alpha),
                .mask => {},
                .close => _ = alphas.pop(),
            };
            result[i] = .{ .record = record, .clip = placement.clip, .opacity = placement.opacity * (alphas.getLastOrNull() orelse 1) };
            result[i].record.rect.x += placement.offset.x;
            result[i].record.rect.y += placement.offset.y;
            i += 1;
        }
    }
    return result;
}

/// Every record the views of the last scene draw, in the order a renderer
/// draws them, with its rectangle in window coordinates. The caller frees
/// the result.
pub fn records(renderer: *const Renderer, gpa: Allocator) Allocator.Error![]Record {
    const scene = renderer.scene orelse return &.{};
    const result = try gpa.alloc(Record, renderer.count());
    var i: usize = 0;
    for (scene.items.items) |item| {
        if (item.segment == scene.bars.segment) continue;
        const offset = scene.placements.items[item.placement].offset;
        for (scene.segments.items[item.segment].records.items[item.first..][0..item.len]) |record| {
            result[i] = record;
            result[i].rect.x += offset.x;
            result[i].rect.y += offset.y;
            i += 1;
        }
    }
    return result;
}

/// A record of a scrollbar as the last scene draws it, with the opacity of
/// its placement, which is how far its fade has come.
pub const Bar = struct {
    record: Record,
    clip: Rect,
    opacity: f32,
};

/// Every record of the scrollbars the window draws over the views of the
/// last scene, in the order a renderer draws them, with its rectangle in
/// window coordinates. The caller frees the result.
pub fn bars(renderer: *const Renderer, gpa: Allocator) Allocator.Error![]Bar {
    const scene = renderer.scene orelse return &.{};
    var total: usize = 0;
    for (scene.items.items) |item| {
        if (item.segment == scene.bars.segment) total += item.len;
    }
    const result = try gpa.alloc(Bar, total);
    var i: usize = 0;
    for (scene.items.items) |item| {
        if (item.segment != scene.bars.segment) continue;
        const placement = scene.placements.items[item.placement];
        for (scene.segments.items[item.segment].records.items[item.first..][0..item.len]) |record| {
            result[i] = .{ .record = record, .clip = placement.clip, .opacity = placement.opacity };
            result[i].record.rect.x += placement.offset.x;
            result[i].record.rect.y += placement.offset.y;
            i += 1;
        }
    }
    return result;
}
