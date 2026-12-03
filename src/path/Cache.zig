//! The rasters of the paths a window draws, and which segments draw each.
//!
//! A raster is keyed by what it draws: the hash of the path, the hash of
//! its fill or stroke, how many device pixels a unit of the path takes and
//! where its origin lands, and the size of the box that cuts it. Its texels
//! sit in a band of the `a8` atlas, which `Atlas.addCoverage` gives it.
//!
//! Each segment holds the rasters its records draw. A paint of a segment
//! writes its records anew, and the path element tells where one starts
//! and ends without a hook in the walk, which would cost every paint: the
//! first path a paint draws finds that the segment's generation moved, and
//! sets aside what the segment held, and the last path of the tape lets go
//! of what was set aside and not drawn again. A raster that no segment
//! holds any more gives its room back to the atlas there and then, so a
//! path that changes leaves no raster behind, and one drawn the same in
//! every frame keeps its own.
//!
//! A segment whose paint draws no path because its tape declares none, as
//! when its view stops drawing one, lets go of its rasters at that paint,
//! which `forget` does once a body has declared a path. A segment whose
//! view goes, or whose paths all hide, keeps them until the atlas lacks
//! room for another. Then `sweep` finds which of them no record draws any
//! more, and gives their room back. An atlas that starts over drops every
//! raster.
//!
//! The container follows std/hash_map.zig: `empty`, and the allocator on
//! each call that needs one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Atlas = @import("../text/Atlas.zig");
const path = @import("../path.zig");
const scene = @import("../scene.zig");
const Cache = @This();

rasters: std.AutoHashMapUnmanaged(Key, Raster) = .empty,
/// The rasters each segment's records draw, by the segment's index.
held: std.ArrayList(Held) = .empty,
/// What the segment being painted held before its paint began, which
/// `leave` lets go of.
releasing: std.ArrayList(Key) = .empty,
/// The segment of the last `enter`.
painting: u32 = 0,
/// The atlas's generation when the rasters were placed.
generation: u32 = 0,
/// Whether a body ever declared a path.
is_used: bool = false,
/// Kept between misses, so that a raster after the first allocates only
/// what it needs past them.
dashed: path.Builder = .empty,
device: path.Builder = .empty,
coverage: std.ArrayList(u8) = .empty,
/// How many rasters were made, and how many gave their room back.
rasterized: u64 = 0,
given_back: u64 = 0,
/// Whether the cache logged that a path was too large for an atlas page.
has_warned: bool = false,

pub const empty: Cache = .{};

/// What a raster draws. The floats are kept as their bits, which tell two
/// rasters apart exactly.
pub const Key = struct {
    path: u64,
    paint: u64,
    scale: u32,
    x: u32,
    y: u32,
    width: u16,
    height: u16,
};

/// Where a raster is: its cell, or null when it covers nothing, and its
/// top-left corner in device pixels from the corner of the box that cuts
/// it.
pub const Raster = struct {
    cell: ?Atlas.ImageCell,
    x: u16,
    y: u16,
    /// How many device pixels each of its pixels takes on a side: more than
    /// one for a path larger than an atlas page, whose raster is coarser so
    /// that it fits one. `x` and `y` count such pixels.
    shrink: u8 = 1,
    /// How many times the segments' records draw it.
    users: u32 = 0,
};

/// The rasters one segment's records draw, and the segment's generation
/// when its paint drew the first of them.
pub const Held = struct {
    keys: std.ArrayList(Key) = .empty,
    generation: ?u32 = null,
};

pub fn deinit(cache: *Cache, gpa: Allocator) void {
    cache.rasters.deinit(gpa);
    for (cache.held.items) |*held| held.keys.deinit(gpa);
    cache.held.deinit(gpa);
    cache.releasing.deinit(gpa);
    cache.dashed.deinit(gpa);
    cache.device.deinit(gpa);
    cache.coverage.deinit(gpa);
    cache.* = undefined;
}

/// Says that the paint of segment `index`, whose generation is now
/// `generation`, draws a path. The first path of a paint sets aside what
/// the segment held, for `leave`.
pub fn enter(cache: *Cache, gpa: Allocator, atlas: *Atlas, index: u32, generation: u32) Allocator.Error!void {
    cache.sync(atlas);
    if (index >= cache.held.items.len) {
        try cache.held.ensureTotalCapacity(gpa, index + 1);
        cache.held.appendNTimesAssumeCapacity(.{}, index + 1 - cache.held.items.len);
    }
    cache.painting = index;
    const held = &cache.held.items[index];
    if (held.generation == generation) return;
    // A paint whose last path did not draw, as one that `display: none`
    // hides, ended with the last paint that drew a path.
    cache.leave(atlas);
    try cache.releasing.appendSlice(gpa, held.keys.items);
    held.keys.clearRetainingCapacity();
    held.generation = generation;
}

/// Lets go of what the paint of the segment set aside, and gives back the
/// room of every raster that no segment holds any more.
pub fn leave(cache: *Cache, atlas: *Atlas) void {
    cache.sync(atlas);
    for (cache.releasing.items) |key| cache.release(atlas, key);
    cache.releasing.clearRetainingCapacity();
}

/// Lets go of the rasters segment `index` holds, whose paint draws no path
/// since its tape declares none, and gives back the room of each that no
/// segment holds any more.
pub fn forget(cache: *Cache, atlas: *Atlas, index: u32) void {
    if (index >= cache.held.items.len) return;
    const held = &cache.held.items[index];
    if (held.keys.items.len == 0) return;
    cache.sync(atlas);
    for (held.keys.items) |key| cache.release(atlas, key);
    held.keys.clearRetainingCapacity();
    held.generation = null;
}

/// Gives back the room of each raster that a segment other than the one
/// being painted held, and whose records no longer draw it: the segment
/// painted again with no path, or its view went. `segments` are the
/// scene's.
pub fn sweep(cache: *Cache, atlas: *Atlas, segments: []const scene.Segment) void {
    cache.sync(atlas);
    for (cache.held.items, 0..) |*held, index| {
        if (index == cache.painting or held.keys.items.len == 0) continue;
        const records = if (index < segments.len) segments[index].records.items else &.{};
        var kept: usize = 0;
        for (held.keys.items) |key| {
            const raster = cache.rasters.get(key) orelse continue;
            if (raster.cell) |cell| if (draws(records, cell)) {
                held.keys.items[kept] = key;
                kept += 1;
                continue;
            };
            cache.release(atlas, key);
        }
        held.keys.shrinkRetainingCapacity(kept);
    }
}

/// Whether a glyph record of `records` draws texels of `cell`.
fn draws(records: []const scene.Record, cell: Atlas.ImageCell) bool {
    for (records) |record| {
        if (record.kind == .glyph and record.page == cell.page and record.a[0] >= cell.rect.x and record.a[0] < cell.rect.x + cell.rect.w and
            record.a[1] >= cell.rect.y and record.a[1] < cell.rect.y + cell.rect.h) return true;
    }
    return false;
}

/// Whether a raster of `key` is in the atlas.
pub fn contains(cache: *Cache, atlas: *Atlas, key: Key) bool {
    cache.sync(atlas);
    return cache.rasters.contains(key);
}

/// Keeps a raster that `contains` did not find, which no segment holds yet.
/// Make room with `ensureUnusedCapacity` before its cell, so that this
/// cannot fail once the cell is placed.
pub fn putAssumeCapacity(cache: *Cache, key: Key, raster: Raster) void {
    cache.rasters.putAssumeCapacityNoClobber(key, raster);
    cache.rasterized += 1;
}

pub fn ensureUnusedCapacity(cache: *Cache, gpa: Allocator) Allocator.Error!void {
    try cache.rasters.ensureUnusedCapacity(gpa, 1);
}

/// Says that the segment of the last `enter` draws the raster of `key`,
/// which is in the cache, and returns it.
pub fn hold(cache: *Cache, gpa: Allocator, key: Key) Allocator.Error!Raster {
    const raster = cache.rasters.getPtr(key).?;
    try cache.held.items[cache.painting].keys.append(gpa, key);
    raster.users += 1;
    return raster.*;
}

/// Drops every raster when the atlas started over since they were placed.
pub fn sync(cache: *Cache, atlas: *const Atlas) void {
    if (cache.generation == atlas.generation) return;
    cache.rasters.clearRetainingCapacity();
    for (cache.held.items) |*held| held.keys.clearRetainingCapacity();
    cache.releasing.clearRetainingCapacity();
    cache.generation = atlas.generation;
}

fn release(cache: *Cache, atlas: *Atlas, key: Key) void {
    const raster = cache.rasters.getPtr(key) orelse return;
    raster.users -= 1;
    if (raster.users != 0) return;
    if (raster.cell) |cell| atlas.removeCoverage(cell);
    _ = cache.rasters.remove(key);
    cache.given_back += 1;
}

const testing = std.testing;

/// Places a raster of 4 by 4 texels under `key` and returns its cell.
fn place(cache: *Cache, atlas: *Atlas, target: *scene.Scene, key: Key) !Atlas.ImageCell {
    try testing.expect(!cache.contains(atlas, key));
    try cache.ensureUnusedCapacity(testing.allocator);
    const coverage: [16]u8 = @splat(0xff);
    const cell = (try atlas.addCoverage(testing.allocator, 4, 4, &coverage, target)).?;
    cache.putAssumeCapacity(key, .{ .cell = cell, .x = 0, .y = 0 });
    return cell;
}

fn testKey(id: u64) Key {
    return .{ .path = id, .paint = 0, .scale = 0, .x = 0, .y = 0, .width = 4, .height = 4 };
}

test "a raster lives while some segment draws it, and its room goes back once none does" {
    const gpa = testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var cache: Cache = .empty;
    defer cache.deinit(gpa);

    // Segments 0 and 3 both draw `a`.
    try cache.enter(gpa, &atlas, 0, 1);
    const cell = try place(&cache, &atlas, &target, testKey(1));
    _ = try cache.hold(gpa, testKey(1));
    cache.leave(&atlas);
    try cache.enter(gpa, &atlas, 3, 1);
    try testing.expectEqual(cell, (try cache.hold(gpa, testKey(1))).cell.?);
    cache.leave(&atlas);
    try testing.expectEqual(2, cache.rasters.get(testKey(1)).?.users);

    // Segment 0 paints `a` again in its next generation and keeps it, and
    // a second path of the same paint sets nothing aside.
    try cache.enter(gpa, &atlas, 0, 2);
    _ = try cache.hold(gpa, testKey(1));
    try cache.enter(gpa, &atlas, 0, 2);
    _ = try place(&cache, &atlas, &target, testKey(2));
    _ = try cache.hold(gpa, testKey(2));
    cache.leave(&atlas);
    try testing.expectEqual(2, cache.rasters.get(testKey(1)).?.users);
    try testing.expectEqual(1, cache.rasters.get(testKey(2)).?.users);

    // Then it paints `b` alone, and segment 3 paints with no path, which
    // reaches no `enter`. Another segment's paint then finds no room.
    try cache.enter(gpa, &atlas, 0, 3);
    const kept = (try cache.hold(gpa, testKey(2))).cell.?;
    cache.leave(&atlas);
    try testing.expectEqual(1, cache.rasters.get(testKey(1)).?.users);
    try testing.expectEqual(0, cache.given_back);
    try target.segments.appendNTimes(gpa, .{}, 6);
    try target.segments.items[0].records.append(gpa, .glyph(.{}, kept.rect, kept.page, .rgb(0)));
    try cache.enter(gpa, &atlas, 5, 1);
    cache.sweep(&atlas, target.segments.items);
    // Segment 0's records still draw `b`, and segment 3's no longer draw
    // `a`.
    try testing.expect(!cache.contains(&atlas, testKey(1)));
    try testing.expect(cache.contains(&atlas, testKey(2)));
    try testing.expectEqual(1, cache.given_back);
    try testing.expectEqual(cell, try place(&cache, &atlas, &target, testKey(1)));
}

test "a segment that forgets its rasters gives back the room of those no other segment holds" {
    const gpa = testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var cache: Cache = .empty;
    defer cache.deinit(gpa);
    try cache.enter(gpa, &atlas, 0, 1);
    _ = try place(&cache, &atlas, &target, testKey(1));
    _ = try cache.hold(gpa, testKey(1));
    _ = try place(&cache, &atlas, &target, testKey(2));
    _ = try cache.hold(gpa, testKey(2));
    cache.leave(&atlas);
    try cache.enter(gpa, &atlas, 1, 1);
    _ = try cache.hold(gpa, testKey(2));
    cache.leave(&atlas);
    cache.forget(&atlas, 0);
    try testing.expect(!cache.contains(&atlas, testKey(1)));
    try testing.expect(cache.contains(&atlas, testKey(2)));
    try testing.expectEqual(1, cache.given_back);
    // Forgetting what a segment does not hold does nothing.
    cache.forget(&atlas, 0);
    cache.forget(&atlas, 9);
    try testing.expectEqual(1, cache.given_back);
}

test "a paint whose last path never drew lets go at the next paint, and an atlas that starts over drops every raster" {
    const gpa = testing.allocator;
    var atlas: Atlas = .empty;
    defer atlas.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var cache: Cache = .empty;
    defer cache.deinit(gpa);

    try cache.enter(gpa, &atlas, 1, 1);
    _ = try place(&cache, &atlas, &target, testKey(1));
    _ = try cache.hold(gpa, testKey(1));
    cache.leave(&atlas);
    // This paint draws nothing, and reaches no `leave`.
    try cache.enter(gpa, &atlas, 1, 2);
    try testing.expect(cache.contains(&atlas, testKey(1)));
    try cache.enter(gpa, &atlas, 2, 1);
    try testing.expect(!cache.contains(&atlas, testKey(1)));

    _ = try place(&cache, &atlas, &target, testKey(1));
    atlas.clear();
    try testing.expect(!cache.contains(&atlas, testKey(1)));
    try testing.expectEqual(1, cache.generation);
}
