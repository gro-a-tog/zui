//! The background layers and masks of elements whose layers change after
//! the first ones they painted, as a transition of a registered custom
//! property that an image reads changes them at every frame.
//!
//! `Rules.internLayers` keeps each list it is given while the sheet stands,
//! so that elements that paint the same layers share one. A motion would
//! keep one list there for each of its frames. Here an element whose
//! layers change from a list it took from there has a pair of lists of its
//! own instead, and writes its next layers into the one its decor does not
//! paint, so that the cascade can still compare the decor it paints with
//! the next one. The element finds its pair by the list its decor paints.
//! Layers that `Rules.painted` holds already go there, which hands the
//! element's pair back for another element to take. Each list of a pair
//! copies the images' lists into room that it keeps, so that a frame that
//! moves layers allocates nothing once both lists have room for them.
//!
//! A list given to `Rules.painted` for the first time has its images'
//! lists copied into `kept` first, since layers that `Holes.fill` built
//! point into room the resolver uses again at the next restyle.
//!
//! A pair stays taken when its element goes before it paints a list of
//! `Rules.painted` again, such as when its view declares its decor anew,
//! until the sheet goes. Past `limit` pairs, changed layers go to
//! `Rules.painted` as they did before.
//!
//! Modelled on `Rules.internLayers` and `Rules.templates`, with the room of
//! each list a `std.heap.FixedBufferAllocator` over bytes it keeps, as
//! std/heap/FixedBufferAllocator.zig hands out one buffer. The lists are
//! found by their address in a list sorted by it, with `std.sort`, as
//! std/debug/Dwarf.zig finds a unit by its address, and not in a hash map,
//! whose probes would vary with where the process's memory lies and make
//! the benchmark's count of a frame vary from run to run.

const std = @import("std");
const Allocator = std.mem.Allocator;
const style = @import("../../style.zig");
const Holes = @import("Holes.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Background = style.Background;
const MovingLayers = @This();

pairs: std.ArrayList(Pair) = .empty,
/// The pairs handed back, by index, which `take` gives again.
free: std.ArrayList(u32) = .empty,
/// The pair and the list of each list's room, in the order of its address.
owners: std.ArrayList(Owner) = .empty,
/// The owner after the one `ownerOf` found last, which the next element
/// most often looks for, since elements take their rooms in the order the
/// cascade reaches them.
hint: usize = 0,
/// The images' lists of the layers given to `Rules.painted`.
kept: std.heap.ArenaAllocator.State = .init,
/// How many pairs may be taken at once.
limit: usize = 256,

/// The two lists of one element.
pub const Pair = struct {
    lists: [2]List = .{ .{}, .{} },
    /// The list the element's decor paints.
    current: u1 = 0,
};

/// A list of layers, and the room it and its images' lists are copied into.
pub const List = struct {
    room: []align(@alignOf(Background)) u8 = &.{},
    layers: []const Background = &.{},
};

const Owner = struct {
    /// The address of the list's room.
    at: usize,
    pair: u32,
    list: u1,
};

pub fn deinit(moving: *MovingLayers, gpa: Allocator) void {
    for (moving.pairs.items) |pair| {
        for (pair.lists) |list| gpa.free(list.room);
    }
    moving.pairs.deinit(gpa);
    moving.free.deinit(gpa);
    moving.owners.deinit(gpa);
    moving.kept.promote(gpa).deinit();
    moving.* = undefined;
}

/// How many pairs are taken.
pub fn count(moving: *const MovingLayers) usize {
    return moving.pairs.items.len - moving.free.items.len;
}

/// The list that an element whose decor paints `current` paints `layers`
/// from: `current` when it holds them, one that `rules` keeps, or one of
/// the element's pair.
pub fn intern(moving: *MovingLayers, gpa: Allocator, rules: *Rules, current: []const Background, layers: []const Background) Allocator.Error![]const Background {
    const owner: ?Owner = if (current.len == 0) null else moving.ownerOf(@intFromPtr(current.ptr));
    if (owner) |found| {
        if (Style.eqlDeep(current, layers)) return current;
        if (paintedOf(rules, layers)) |kept| {
            // The cascade puts the kept list in the decor in place of the
            // pair's, which then paints nothing.
            moving.free.appendAssumeCapacity(found.pair);
            return kept;
        }
        return moving.write(gpa, found.pair, layers);
    }
    if (paintedOf(rules, layers)) |kept| return kept;
    if (current.len != 0 and isPainted(rules, current) and moving.count() < moving.limit) {
        return moving.write(gpa, try moving.take(gpa), layers);
    }
    return moving.keep(gpa, rules, layers);
}

/// Writes `layers` into the list of the pair whose other list is
/// `current`, which its element then paints, and returns it, or returns
/// null when no pair's list is `current`. It compares nothing and searches
/// no list `Rules.painted` keeps, for an element whose layers `LiveReaders`
/// knows moved.
pub fn rewrite(moving: *MovingLayers, gpa: Allocator, current: []const Background, layers: []const Background) Allocator.Error!?[]const Background {
    if (current.len == 0) return null;
    const owner = moving.ownerOf(@intFromPtr(current.ptr)) orelse return null;
    return try moving.write(gpa, owner.pair, layers);
}

/// Whether `layers` is a list of a pair, which one element alone paints.
pub fn isOwned(moving: *MovingLayers, layers: []const Background) bool {
    return layers.len != 0 and moving.ownerOf(@intFromPtr(layers.ptr)) != null;
}

/// The owner of the room at `at`, or null when no list's room is there.
fn ownerOf(moving: *MovingLayers, at: usize) ?Owner {
    const items = moving.owners.items;
    const hint = moving.hint;
    const index = if (hint < items.len and items[hint].at == at) hint else std.sort.binarySearch(Owner, items, at, orderOwner) orelse return null;
    moving.hint = index + 1;
    return items[index];
}

fn orderOwner(at: usize, owner: Owner) std.math.Order {
    return std.math.order(at, owner.at);
}

/// The list of `rules` that holds `layers`.
fn paintedOf(rules: *const Rules, layers: []const Background) ?[]const Background {
    for (rules.painted.items) |kept| {
        if (Style.eqlDeep(kept, layers)) return kept;
    }
    return null;
}

/// Whether `rules` keeps the list `layers`.
fn isPainted(rules: *const Rules, layers: []const Background) bool {
    for (rules.painted.items) |kept| {
        if (kept.ptr == layers.ptr) return true;
    }
    return false;
}

/// A pair for an element, one handed back if there is one.
fn take(moving: *MovingLayers, gpa: Allocator) Allocator.Error!u32 {
    if (moving.free.pop()) |index| return index;
    try moving.pairs.ensureUnusedCapacity(gpa, 1);
    // Room to hand each pair back, so that `intern` never allocates for it.
    try moving.free.ensureTotalCapacity(gpa, moving.pairs.items.len + 1);
    moving.pairs.appendAssumeCapacity(.{});
    return @intCast(moving.pairs.items.len - 1);
}

/// Writes `layers` into the list of pair `index` that its element does not
/// paint, which it then paints.
fn write(moving: *MovingLayers, gpa: Allocator, index: u32, layers: []const Background) Allocator.Error![]const Background {
    const pair = &moving.pairs.items[index];
    const next = ~pair.current;
    const list = &pair.lists[next];
    while (true) {
        var room: std.heap.FixedBufferAllocator = .init(list.room);
        if (Holes.copy(room.allocator(), layers)) |copied| {
            list.layers = copied;
            break;
        } else |_| {}
        // Room for twice what did not fit, so that a list that grows by a
        // little at each frame stops allocating soon.
        const size = @max(256, list.room.len * 2);
        try moving.owners.ensureUnusedCapacity(gpa, 1);
        const room_bytes = try gpa.alignedAlloc(u8, .of(Background), size);
        if (list.room.len != 0) {
            const old = std.sort.binarySearch(Owner, moving.owners.items, @intFromPtr(list.room.ptr), orderOwner).?;
            _ = moving.owners.orderedRemove(old);
        }
        gpa.free(list.room);
        list.room = room_bytes;
        const at = @intFromPtr(room_bytes.ptr);
        const place = std.sort.lowerBound(Owner, moving.owners.items, at, orderOwner);
        moving.owners.insertAssumeCapacity(place, .{ .at = at, .pair = index, .list = next });
    }
    std.debug.assert(@intFromPtr(list.layers.ptr) == @intFromPtr(list.room.ptr));
    pair.current = next;
    return list.layers;
}

/// `layers` as a list that `rules` keeps, with its images' lists copied
/// into `kept`.
fn keep(moving: *MovingLayers, gpa: Allocator, rules: *Rules, layers: []const Background) Allocator.Error![]const Background {
    var kept = moving.kept.promote(gpa);
    defer moving.kept = kept.state;
    var copied: [16]Background = undefined;
    const n = @min(layers.len, copied.len);
    for (layers[0..n], copied[0..n]) |layer, *slot| slot.* = try Holes.copy(kept.allocator(), layer);
    return rules.internLayers(gpa, copied[0..n]);
}
