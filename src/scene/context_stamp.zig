//! What tells a renderer that a 3D context draws what it drew before, so
//! that it keeps the texture of an effect group around the context.

const std = @import("std");
const Allocator = std.mem.Allocator;
const scenes = @import("../scene.zig");
const space = @import("../space.zig");
const Record = scenes.Record;
const Scene = scenes.Scene;

/// A hash of what the context that `record` of segment `segment` stands for
/// draws. A look or a scroll in a plane changes it, and so does a view that
/// a plane mounts, though none moves the generation of the segment.
/// `half_planes` is the renderer's, as `emitContext` takes it.
pub fn of(scene: *const Scene, gpa: Allocator, half_planes: *std.ArrayList(space.HalfPlane), segment: u32, record: Record) Allocator.Error!u64 {
    var hasher: std.hash.Wyhash = .init(0);
    // The record holds the context's stamp, which moves on with its planes,
    // and that of a part that `PlaneGroups` made says all the part draws.
    hasher.update(std.mem.asBytes(&record));
    const spatial = &scene.spatial.items[segment];
    var is_said = true;
    if (spatial.segment != scenes.Plane.none) {
        const held = &scene.segments.items[spatial.segment];
        hasher.update(std.mem.asBytes(&held.generation));
        // A run that is no plane's is a clip's, which scrolls.
        is_said = held.children.items.len == 0 and spatial.runs.items.len == spatial.planes.items.len;
    }
    if (is_said and scene.videos.entries.items.len == 0) return hasher.final();
    var visitor: Visitor = .{ .scene = scene, .hasher = &hasher };
    try scenes.emitContext(scene, gpa, half_planes, segment, record.contextIndex().?, .{}, &visitor);
    return hasher.final();
}

const Visitor = struct {
    scene: *const Scene,
    hasher: *std.hash.Wyhash,

    pub fn drawItem(visitor: *Visitor, item: scenes.PlaneItem) void {
        const hasher = visitor.hasher;
        const segment = &visitor.scene.segments.items[item.segment];
        hasher.update(std.mem.asBytes(&[_]u32{ item.segment, segment.generation, item.first, item.len }));
        hasher.update(std.mem.asBytes(&item.matrix));
        hasher.update(std.mem.asBytes(&item.opacity));
        hasher.update(std.mem.sliceAsBytes(item.half_planes));
        const videos = &visitor.scene.videos;
        if (videos.entries.items.len == 0) return;
        for (segment.records.items[item.first..][0..item.len]) |record| {
            const player = videos.playerAt(record.videoIndex() orelse continue) orelse continue;
            const shown = player.showing() orelse continue;
            hasher.update(std.mem.asBytes(&shown.stamp));
        }
    }
};
