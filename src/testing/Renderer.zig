//! A renderer that draws nothing and keeps the scene it was handed.
//!
//! It keeps a pointer and copies nothing, so that a frame on this backend
//! costs what building the scene costs. The pointer is to the window's own
//! scene, which lives as long as the window stays where it is.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const backend = @import("../backend.zig");
const Rect = @import("../geometry.zig").Rect;
const Damage = @import("../scene.zig").Damage;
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
/// The damage of the last scene, which the core empties once `draw`
/// returns.
damage: Damage = .{},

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
    renderer.damage = scene.damage;
    renderer.draws += 1;
}

/// How many records the last scene draws.
pub fn count(renderer: *const Renderer) usize {
    const scene = renderer.scene orelse return 0;
    var total: usize = 0;
    for (scene.items.items) |item| total += item.len;
    return total;
}

/// A record as the last scene draws it: its rectangle in window coordinates,
/// and the clip of its placement, outside of which nothing of it shows.
pub const Placed = struct {
    record: Record,
    clip: Rect,

    /// What of the record shows: its rectangle, cut by its clip.
    pub fn shown(drawn: Placed) Rect {
        return intersect(drawn.record.rect, drawn.clip);
    }
};

/// Every record the last scene draws, in the order a renderer draws them,
/// with its rectangle in window coordinates and its clip. The caller frees
/// the result.
pub fn placed(renderer: *const Renderer, gpa: Allocator) Allocator.Error![]Placed {
    const scene = renderer.scene orelse return &.{};
    const result = try gpa.alloc(Placed, renderer.count());
    var i: usize = 0;
    for (scene.items.items) |item| {
        const placement = scene.placements.items[item.placement];
        for (scene.segments.items[item.segment].records.items[item.first..][0..item.len]) |record| {
            result[i] = .{ .record = record, .clip = placement.clip };
            result[i].record.rect.x += placement.offset.x;
            result[i].record.rect.y += placement.offset.y;
            i += 1;
        }
    }
    return result;
}

/// Every record the last scene draws, in the order a renderer draws them,
/// with its rectangle in window coordinates. The caller frees the result.
pub fn records(renderer: *const Renderer, gpa: Allocator) Allocator.Error![]Record {
    const scene = renderer.scene orelse return &.{};
    const result = try gpa.alloc(Record, renderer.count());
    var i: usize = 0;
    for (scene.items.items) |item| {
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
