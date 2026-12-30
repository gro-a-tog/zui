//! What tells a renderer that a 3D context draws what it drew before, so
//! that it keeps the texture of an effect group around the context.

const std = @import("std");
const Allocator = std.mem.Allocator;
const scenes = @import("../scene.zig");
const space = @import("../space.zig");
const Record = scenes.Record;
const Scene = scenes.Scene;

/// What moves on whenever a context draws something else while its view
/// stays as it was painted.
pub const Version = struct { stamp: [2]u16, generation: u32, texels: u32 };

/// The version of the context that `record` of segment `segment` stands
/// for, or null when only `of` tells one of its pictures from the next.
pub fn versionOf(scene: *const Scene, segment: u32, record: Record) ?Version {
    if (scene.videos.entries.items.len != 0) return null;
    const spatial = &scene.spatial.items[segment];
    const stamp = record.b[0..2].*;
    if (spatial.segment == scenes.Plane.none) return .{ .stamp = stamp, .generation = 0, .texels = texelsOfParts(scene) };
    if (!isSaid(scene, spatial)) return null;
    return .{ .stamp = stamp, .generation = scene.segments.items[spatial.segment].generation, .texels = scene.texelMovesOf(spatial.segment) };
}

/// What moves on with any change of texels in the window: no paint makes the
/// parts of `PlaneGroups` anew for one, and a part may draw any view's.
fn texelsOfParts(scene: *const Scene) u32 {
    return @truncate(std.hash.Wyhash.hash(scene.shared_texel_moves, std.mem.sliceAsBytes(scene.texel_moves.items)));
}

/// Whether the stamp of a context and the generation of the plane segment
/// of `spatial` say all that the context draws. A run that is no plane's is
/// a clip's, which scrolls.
fn isSaid(scene: *const Scene, spatial: *const scenes.Spatial) bool {
    return scene.segments.items[spatial.segment].children.items.len == 0 and spatial.runs.items.len == spatial.planes.items.len;
}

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
    if (spatial.segment == scenes.Plane.none) {
        hasher.update(std.mem.asBytes(&texelsOfParts(scene)));
    } else {
        // Each paint counts the context's stamp from the start again.
        hasher.update(std.mem.asBytes(&[_]u32{ scene.segments.items[spatial.segment].generation, scene.texelMovesOf(spatial.segment) }));
        is_said = isSaid(scene, spatial);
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
        hasher.update(std.mem.asBytes(&[_]u32{ item.segment, segment.generation, visitor.scene.texelMovesOf(item.segment), item.first, item.len }));
        hasher.update(std.mem.asBytes(&item.matrix));
        hasher.update(std.mem.asBytes(&item.opacity));
        hasher.update(std.mem.asBytes(&item.letter_shift));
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

const testing = std.testing;
const Color = @import("../geometry.zig").Color;
const Ui = @import("../Ui.zig");

/// A box that a transform makes a plane.
const Tile = struct {
    pub const Props = struct { color: *const Color };

    pub fn render(_: *Tile, ui: *Ui, props: Props) !void {
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = props.color.*, .transform = .translation(.{ .x = 5, .y = 5, .z = 0 }) }));
    }
};

test "a paint that leaves a context where it stood gives what it draws another hash and another version" {
    const gpa = testing.allocator;
    var color: Color = .rgb(0xff0000);
    var window: @import("../testing.zig").Window = try .init(gpa, testing.io, Tile, .{ .color = &color }, .{});
    defer window.deinit();
    var half_planes: std.ArrayList(space.HalfPlane) = .empty;
    defer half_planes.deinit(gpa);
    const scene = &window.core.scene;
    var records: [2]Record = undefined;
    var hashes: [2]u64 = undefined;
    var versions: [2]Version = undefined;
    for ([_]Color{ .rgb(0xff0000), .rgb(0x0000ff) }, 0..) |shown, i| {
        color = shown;
        window.invalidate();
        try window.frame();
        const segment = window.core.views.items(.segment)[0];
        records[i] = scene.segments.items[segment].records.items[scene.spatial.items[segment].contexts.items[0].record];
        hashes[i] = try of(scene, gpa, &half_planes, segment, records[i]);
        versions[i] = versionOf(scene, segment, records[i]).?;
    }
    try testing.expectEqual(records[0], records[1]);
    try testing.expect(hashes[0] != hashes[1]);
    try testing.expect(!std.meta.eql(versions[0], versions[1]));
}
