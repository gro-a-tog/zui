//! The background layers and masks of elements whose layers change after
//! their first paint, as a transition of a custom property an image reads
//! changes them each frame. Such an element writes into the one of a pair of
//! lists its decor does not paint, so that the cascade can compare the two,
//! and a moving frame allocates nothing once both have room.

const std = @import("std");
const Allocator = std.mem.Allocator;
const style = @import("../../style.zig");
const Holes = @import("Holes.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Tape = @import("../../Tape.zig");
const Background = style.Background;
const MovingLayers = @This();

pairs: std.ArrayList(Pair) = .empty,
/// The address of the list that each pair's element paints, by pair.
painted: std.ArrayList(usize) = .empty,
/// The pairs handed back, by index, which `take` gives again.
free: std.ArrayList(u32) = .empty,
/// The pair and the list of each list's room, in the order of its address.
owners: std.ArrayList(Owner) = .empty,
/// The pair after the one `pairOf` found last, which the next element most
/// often looks for, since elements take their pairs in the order the cascade
/// reaches them.
hint: u32 = 0,
/// How many pairs may be taken, and how many lists and groups `Rules.painted`
/// and `Rules.images` may hold, before `isFull`.
limits: Limits = .{},

pub const Limits = struct { pairs: usize = 256, painted: usize = 256 };

/// The two lists of one element.
pub const Pair = struct {
    lists: [2]List = .{ .{}, .{} },
    /// The list the element's decor paints.
    current: u1 = 0,
    /// Whether the sweep under way found an element that paints it.
    is_named: bool = false,
};

/// A list of layers, and the room it and its images' lists are copied into.
pub const List = struct {
    room: []align(@alignOf(Background)) u8 = &.{},
    layers: []const Background = &.{},
    /// For a list of `Rules.painted`, as `Pair.is_named`.
    is_named: bool = false,

    /// Copies `layers` into the room, or returns false when they do not fit.
    /// `caller` is as `Holes.copy` takes it.
    fn copy(list: *List, comptime caller: Holes.Caller, layers: []const Background) bool {
        var room: std.heap.FixedBufferAllocator = .init(list.room);
        list.layers = Holes.copy(caller, room.allocator(), layers) catch return false;
        return true;
    }

    /// How large the room of a list that did not fit in this one is: twice
    /// as large, so that a list that grows by a little at each frame stops
    /// allocating soon.
    fn nextSize(list: *const List) usize {
        return @max(256, list.room.len * 2);
    }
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
    moving.painted.deinit(gpa);
    moving.free.deinit(gpa);
    moving.owners.deinit(gpa);
    moving.* = undefined;
}

/// How many pairs are taken.
pub fn count(moving: *const MovingLayers) usize {
    return moving.pairs.items.len - moving.free.items.len;
}

/// The list that an element whose decor paints `current` paints `layers`
/// from: `current` when it holds them, one that `rules` keeps, or one of
/// the element's pair. An element that paints none hands its pair back.
pub fn intern(moving: *MovingLayers, gpa: Allocator, rules: *Rules, current: []const Background, layers: []const Background) Allocator.Error![]const Background {
    const pair: ?u32 = if (current.len == 0) null else moving.pairOf(@intFromPtr(current.ptr));
    // No layers have no address to find a pair by.
    if (layers.len == 0) {
        if (pair) |found| moving.free.appendAssumeCapacity(found);
        return &.{};
    }
    if (pair) |found| {
        if (Style.eqlDeep(current, layers)) return current;
        if (paintedOf(rules, layers)) |kept| {
            // The cascade puts the kept list in the decor in place of the
            // pair's, which then paints nothing.
            moving.free.appendAssumeCapacity(found);
            return kept;
        }
        return moving.write(gpa, found, layers);
    }
    if (paintedOf(rules, layers)) |kept| return kept;
    if (current.len != 0 and isPainted(rules, current) and moving.count() < moving.limits.pairs) {
        return moving.write(gpa, try moving.take(gpa), layers);
    }
    return keep(rules, gpa, layers);
}

/// Writes `layers` into the list of the pair whose other list is
/// `current`, which its element then paints, and returns it, or returns
/// null when no pair's list is `current`. It compares nothing and searches
/// no list `Rules.painted` keeps, for an element whose layers `LiveReaders`
/// knows moved.
pub fn rewrite(moving: *MovingLayers, gpa: Allocator, current: []const Background, layers: []const Background) Allocator.Error!?[]const Background {
    if (current.len == 0) return null;
    const pair = moving.pairOf(@intFromPtr(current.ptr)) orelse return null;
    return try moving.write(gpa, pair, layers);
}

/// Whether `layers` is a list of a pair, which one element alone paints.
pub fn isOwned(moving: *MovingLayers, layers: []const Background) bool {
    return layers.len != 0 and moving.pairOf(@intFromPtr(layers.ptr)) != null;
}

/// The pair of the list whose room is at `at`, or null when none is there.
fn pairOf(moving: *MovingLayers, at: usize) ?u32 {
    const painted = moving.painted.items;
    const hint = moving.hint;
    const index = if (hint < painted.len and painted[hint] == at) hint else index: {
        const owner = std.sort.binarySearch(Owner, moving.owners.items, at, orderOwner) orelse return null;
        break :index moving.owners.items[owner].pair;
    };
    moving.hint = index + 1;
    return index;
}

fn orderOwner(at: usize, owner: Owner) std.math.Order {
    return std.math.order(at, owner.at);
}

/// The list of `rules` that holds `layers`.
fn paintedOf(rules: *const Rules, layers: []const Background) ?[]const Background {
    for (rules.painted.items) |kept| {
        if (Style.eqlDeep(kept.layers, layers)) return kept.layers;
    }
    return null;
}

/// Whether `rules` keeps the list `layers`.
fn isPainted(rules: *const Rules, layers: []const Background) bool {
    for (rules.painted.items) |kept| {
        if (kept.layers.ptr == layers.ptr) return true;
    }
    return false;
}

/// A pair for an element, one handed back if there is one.
fn take(moving: *MovingLayers, gpa: Allocator) Allocator.Error!u32 {
    if (moving.free.pop()) |index| return index;
    try moving.pairs.ensureUnusedCapacity(gpa, 1);
    try moving.painted.ensureUnusedCapacity(gpa, 1);
    // Room to hand each pair back, so that `intern` never allocates for it.
    try moving.free.ensureTotalCapacity(gpa, moving.pairs.items.len + 1);
    moving.pairs.appendAssumeCapacity(.{});
    moving.painted.appendAssumeCapacity(0);
    return @intCast(moving.pairs.items.len - 1);
}

/// Writes `layers` into the list of pair `index` that its element does not
/// paint, which it then paints.
fn write(moving: *MovingLayers, gpa: Allocator, index: u32, layers: []const Background) Allocator.Error![]const Background {
    const pair = &moving.pairs.items[index];
    const next = ~pair.current;
    const list = &pair.lists[next];
    while (!list.copy(.moving, layers)) {
        try moving.owners.ensureUnusedCapacity(gpa, 1);
        const room = try gpa.alignedAlloc(u8, .of(Background), list.nextSize());
        if (list.room.len != 0) {
            const old = std.sort.binarySearch(Owner, moving.owners.items, @intFromPtr(list.room.ptr), orderOwner).?;
            _ = moving.owners.orderedRemove(old);
        }
        gpa.free(list.room);
        list.room = room;
        const at = @intFromPtr(room.ptr);
        const place = std.sort.lowerBound(Owner, moving.owners.items, at, orderOwner);
        moving.owners.insertAssumeCapacity(place, .{ .at = at, .pair = index, .list = next });
    }
    std.safety.assert(@intFromPtr(list.layers.ptr) == @intFromPtr(list.room.ptr));
    pair.current = next;
    moving.painted.items[index] = @intFromPtr(list.room.ptr);
    return list.layers;
}

/// `layers` as a list that `rules` keeps for every element that paints it.
fn keep(rules: *Rules, gpa: Allocator, layers: []const Background) Allocator.Error![]const Background {
    try rules.painted.ensureUnusedCapacity(gpa, 1);
    var list: List = .{};
    errdefer gpa.free(list.room);
    while (!list.copy(.cascade, layers)) {
        const room = try gpa.alignedAlloc(u8, .of(Background), list.nextSize());
        gpa.free(list.room);
        list.room = room;
    }
    rules.painted.appendAssumeCapacity(list);
    return list.layers;
}

/// Whether so many pairs are taken, or so many lists kept, that a sweep may
/// find some that no element paints: an element that goes, or whose body
/// runs, leaves its lists behind.
pub fn isFull(moving: *const MovingLayers, rules: *const Rules) bool {
    return moving.count() >= moving.limits.pairs or rules.painted.items.len + rules.images.items.len >= moving.limits.painted;
}

/// Starts a sweep. The caller then calls `name` for each decor of the window,
/// and ends it with `forgetUnnamed`.
pub fn beginSweep(moving: *MovingLayers, rules: *Rules) void {
    for (moving.pairs.items) |*pair| pair.is_named = false;
    for (rules.painted.items) |*kept| kept.is_named = false;
    for (rules.images.items) |*kept| kept.is_named = false;
}

/// Says that an element paints `effect`.
pub fn name(moving: *MovingLayers, rules: *Rules, effect: *const Tape.Effect) void {
    moving.nameList(rules, effect.backgrounds);
    const images = effect.images orelse return;
    moving.nameList(rules, images.mask);
    for (rules.images.items) |*kept| {
        if (kept.group == images) kept.is_named = true;
    }
}

fn nameList(moving: *MovingLayers, rules: *Rules, layers: []const Background) void {
    if (layers.len == 0) return;
    if (moving.pairOf(@intFromPtr(layers.ptr))) |pair| {
        moving.pairs.items[pair].is_named = true;
        return;
    }
    for (rules.painted.items) |*kept| {
        if (kept.layers.ptr == layers.ptr) kept.is_named = true;
    }
}

/// Ends a sweep: hands back each pair and frees each list that no decor
/// named, and lets twice what is left come before the next sweep.
pub fn forgetUnnamed(moving: *MovingLayers, gpa: Allocator, rules: *Rules) void {
    // `take` left room for each pair.
    moving.free.clearRetainingCapacity();
    for (moving.pairs.items, 0..) |*pair, index| {
        if (!pair.is_named) moving.free.appendAssumeCapacity(@intCast(index));
    }
    var i: usize = 0;
    while (i < rules.painted.items.len) {
        if (rules.painted.items[i].is_named) {
            i += 1;
            continue;
        }
        gpa.free(rules.painted.swapRemove(i).room);
    }
    i = 0;
    while (i < rules.images.items.len) {
        if (rules.images.items[i].is_named) {
            i += 1;
            continue;
        }
        const freed = rules.images.swapRemove(i);
        rules.spare_images.ensureUnusedCapacity(gpa, 1) catch {
            freed.deinit(gpa);
            continue;
        };
        var arena = freed.arena.promote(gpa);
        _ = arena.reset(.retain_capacity);
        rules.spare_images.appendAssumeCapacity(arena.state);
    }
    const least: Limits = .{};
    moving.limits = .{ .pairs = @max(least.pairs, 2 * moving.count()), .painted = @max(least.painted, 2 * (rules.painted.items.len + rules.images.items.len)) };
    while (rules.spare_images.items.len > moving.limits.painted) rules.spare_images.pop().?.promote(gpa).deinit();
}
