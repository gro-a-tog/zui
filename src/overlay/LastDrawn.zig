//! What a pop-up drew last, kept to find what its next frame draws
//! otherwise. A window learns that from its paints. A pop-up's scene is put
//! together anew for each frame, from the segments of the window, so it compares
//! the records themselves.

const LastDrawn = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const context_stamp = @import("../scene/context_stamp.zig");
const geometry = @import("../geometry.zig");
const group_stamp = @import("../scene/group_stamp.zig");
const scenes = @import("../scene.zig");
const space = @import("../space.zig");
const Stops = @import("../scene/Stops.zig");
const Record = scenes.Record;
const Scene = scenes.Scene;

/// What the last frame drew, and what the next one does, which swap their
/// places.
lists: [2]List = @splat(.empty),
/// Null before the first frame, and after `forget`.
frame: ?Frame = null,
/// What `context_stamp.of` works in.
half_planes: std.ArrayList(space.HalfPlane) = .empty,

pub const empty: LastDrawn = .{};

/// What every pixel depends on.
const Frame = struct {
    viewport: geometry.Size,
    scale: f32,
    background: geometry.Color,
    atlas_generation: u32,
};

const List = struct {
    items: std.ArrayList(Item) = .empty,
    /// The records of the items, one item after the other.
    records: std.ArrayList(Record) = .empty,
    /// The stamps of the records that draw more than they hold, in order.
    marks: std.ArrayList(Mark) = .empty,
    carried: std.ArrayList(Carried) = .empty,

    const empty: List = .{};

    fn deinit(list: *List, gpa: Allocator) void {
        list.items.deinit(gpa);
        list.records.deinit(gpa);
        list.marks.deinit(gpa);
        list.carried.deinit(gpa);
        list.* = undefined;
    }

    fn clear(list: *List) void {
        list.items.clearRetainingCapacity();
        list.records.clearRetainingCapacity();
        list.marks.clearRetainingCapacity();
        list.carried.clearRetainingCapacity();
    }

    fn recordsOf(list: *const List, item: Item) []const Record {
        return list.records.items[item.first..item.end];
    }

    fn marksOf(list: *const List, item: Item) []const Mark {
        return list.marks.items[item.first_mark..item.end_mark];
    }
};

/// A draw item, with its records and marks in the lists.
const Item = struct {
    segment: u32,
    first: u32,
    end: u32,
    first_mark: u32,
    end_mark: u32,
    placement: scenes.Placement,
    /// A hash of the curves that cut it.
    curves: u64,
};

/// An effect group that opens, a 3D context or a video: `record`, counted from
/// the item's first, draws something else once `stamp` changes.
const Mark = struct { record: u32, stamp: u64 };

/// The records of an effect group that shows a change of one elsewhere than
/// where the record draws, as a blur does, with those of the groups in it.
const Carried = struct {
    first: u32,
    end: u32,
    /// What holds all that the group draws, or null where nothing says.
    shown: ?geometry.Rect,
};

pub fn deinit(last: *LastDrawn, gpa: Allocator) void {
    for (&last.lists) |*list| list.deinit(gpa);
    last.half_planes.deinit(gpa);
    last.* = undefined;
}

/// Forgets the last frame, so that the next one draws everything.
pub fn forget(last: *LastDrawn) void {
    last.frame = null;
}

/// Adds to the damage of `scene`, whose items `composeTop` wrote, what it draws
/// otherwise than the scene of the last call did. After `forget` that is
/// everything. The texels of `scene.uploads` are new since the last call, and
/// `atlas_generation` is that of the atlas they go to.
pub fn damage(last: *LastDrawn, gpa: Allocator, scene: *Scene, atlas_generation: u32) Allocator.Error!void {
    const frame: Frame = .{ .viewport = scene.viewport, .scale = scene.scale, .background = scene.background, .atlas_generation = atlas_generation };
    try last.read(gpa, scene);
    const is_known = if (last.frame) |before| std.meta.eql(before, frame) else false;
    if (!is_known or !last.compare(scene)) scene.damageAll();
    last.frame = frame;
    std.mem.swap(List, &last.lists[0], &last.lists[1]);
}

/// Writes what `scene` draws to the second list.
fn read(last: *LastDrawn, gpa: Allocator, scene: *const Scene) Allocator.Error!void {
    const list = &last.lists[1];
    list.clear();
    try list.items.ensureUnusedCapacity(gpa, scene.items.items.len);
    // How many groups are open from the outermost that carries a change on.
    var carrying: u32 = 0;
    for (scene.items.items) |item| {
        const records = scene.segments.items[item.segment].records.items;
        const placement = scene.placements.items[item.placement];
        const first: u32 = @intCast(list.records.items.len);
        const first_mark: u32 = @intCast(list.marks.items.len);
        try list.records.appendSlice(gpa, records[item.first..][0..item.len]);
        var stops: Stops = .init(scene, item, true);
        while (stops.next()) |at| {
            const record = records[at];
            const stamp = if (record.groupOf()) |mark| stamp: {
                const group = &scene.effects.items[item.segment].groups.items[mark.index];
                switch (mark.part) {
                    .open => if (carrying != 0) {
                        carrying += 1;
                    } else if (group.filter.len != 0 or group.picture != null) {
                        carrying = 1;
                        try list.carried.append(gpa, .{
                            .first = first + (at - item.first),
                            .end = std.math.maxInt(u32),
                            .shown = if (group.picture == null) place(placement, record.rect) else null,
                        });
                    },
                    .mask => {},
                    .close => if (carrying != 0) {
                        carrying -= 1;
                        if (carrying == 0) list.carried.items[list.carried.items.len - 1].end = first + (at - item.first) + 1;
                    },
                }
                if (mark.part != .open) continue;
                break :stamp group_stamp.look(group);
            } else if (record.contextIndex() != null)
                try context_stamp.of(scene, gpa, &last.half_planes, item.segment, record)
            else if (record.videoIndex()) |video| stamp: {
                var hasher: std.hash.Wyhash = .init(0);
                group_stamp.hashVideo(&hasher, scene, video);
                break :stamp hasher.final();
            } else continue;
            try list.marks.append(gpa, .{ .record = at - item.first, .stamp = stamp });
        }
        var hasher: std.hash.Wyhash = .init(0);
        group_stamp.hashCurves(&hasher, scene, scene.curveOf(item.placement));
        list.items.appendAssumeCapacity(.{
            .segment = item.segment,
            .first = first,
            .end = @intCast(list.records.items.len),
            .first_mark = first_mark,
            .end_mark = @intCast(list.marks.items.len),
            .placement = placement,
            .curves = hasher.final(),
        });
    }
}

/// Damages where the two lists differ. Returns false where the records do not
/// say where a change shows.
fn compare(last: *const LastDrawn, scene: *Scene) bool {
    const before = &last.lists[0];
    const now = &last.lists[1];
    const was = before.items.items;
    const is = now.items.items;
    // The items at both ends that stay, where some came or went between them.
    const shared = @min(was.len, is.len);
    var start = shared;
    var end: usize = 0;
    if (was.len != is.len) {
        start = 0;
        while (start < shared and was[start].segment == is[start].segment) start += 1;
        while (end < shared - start and was[was.len - 1 - end].segment == is[is.len - 1 - end].segment) end += 1;
    }
    for (was[0..start], is[0..start]) |a, b| if (!last.compareItem(scene, a, b)) return false;
    for (was[was.len - end ..], is[is.len - end ..]) |a, b| if (!last.compareItem(scene, a, b)) return false;
    for (was[start .. was.len - end]) |gone| if (!damageItem(scene, before, gone)) return false;
    for (is[start .. is.len - end]) |come| if (!damageItem(scene, now, come)) return false;
    return damageUploaded(scene, now);
}

/// Damages where `is` of the second list draws otherwise than `was` of the
/// first, which stands in its place. Returns false as `compare` does.
fn compareItem(last: *const LastDrawn, scene: *Scene, was: Item, is: Item) bool {
    const before = &last.lists[0];
    const now = &last.lists[1];
    const old_marks = before.marksOf(was);
    const marks = now.marksOf(is);
    if (was.segment != is.segment or was.curves != is.curves or !std.meta.eql(was.placement, is.placement) or old_marks.len != marks.len)
        return damageItem(scene, before, was) and damageItem(scene, now, is);

    for (old_marks, marks) |a, b| {
        if (a.stamp == b.stamp) continue;
        if (!damageRecords(scene, before, was, a.record, 1) or !damageRecords(scene, now, is, b.record, 1)) return false;
    }
    const old = before.recordsOf(was);
    const records = now.recordsOf(is);
    const shared = @min(old.len, records.len);
    if (old.len != records.len) {
        const start = scenes.findChanged(records[0..shared], old[0..shared], 0) orelse shared;
        var end: usize = 0;
        while (end < shared - start and std.mem.eql(u8, std.mem.asBytes(&old[old.len - 1 - end]), std.mem.asBytes(&records[records.len - 1 - end]))) end += 1;
        return damageRecords(scene, before, was, start, old.len - end - start) and damageRecords(scene, now, is, start, records.len - end - start);
    }
    var next: usize = 0;
    var count: usize = 0;
    while (scenes.findChanged(records, old, next)) |at| : (count += 1) {
        // The rest at once, as where a text moved.
        const len = if (count == scenes.max_damaged_records) shared - at else 1;
        if (!damageRecords(scene, before, was, at, len) or !damageRecords(scene, now, is, at, len)) return false;
        next = at + len;
    }
    return true;
}

fn damageItem(scene: *Scene, list: *const List, item: Item) bool {
    return damageRecords(scene, list, item, 0, item.end - item.first);
}

/// Damages the rectangle around where `len` records of `item` from `start` on
/// show, and all that a group draws which carries one of them elsewhere. Returns
/// false as `compare` does.
fn damageRecords(scene: *Scene, list: *const List, item: Item, start: usize, len: usize) bool {
    if (len == 0) return true;
    const first = item.first + start;
    for (list.carried.items) |carried| {
        if (carried.first < first + len and carried.end > first) scene.damageRect(carried.shown orelse return false);
    }
    var shown: ?geometry.Rect = null;
    for (list.records.items[first..][0..len]) |record| {
        const rect = scenes.drawnRect(record);
        if (!(rect.w > 0 and rect.h > 0)) continue;
        shown = if (shown) |held| scenes.hull(held, rect) else rect;
    }
    if (shown) |rect| scene.damageRect(place(item.placement, rect));
    return true;
}

/// Where `rect` of a segment shows in `placement`.
fn place(placement: scenes.Placement, rect: geometry.Rect) geometry.Rect {
    return scenes.intersect(placement.clip, .{ .x = rect.x + placement.offset.x, .y = rect.y + placement.offset.y, .w = rect.w, .h = rect.h });
}

/// Damages the pictures of `list` whose texels are new, as an animated one's next
/// frame writes over the last.
fn damageUploaded(scene: *Scene, list: *const List) bool {
    const has_pictures = for (scene.uploads.items) |upload| {
        if (upload.format == .rgba8) break true;
    } else false;
    if (!has_pictures) return true;
    for (list.items.items) |item| for (list.recordsOf(item), 0..) |*record, at| {
        if (record.kind == .image and isUploaded(scene, record) and !damageRecords(scene, list, item, at, 1)) return false;
    };
    return true;
}

fn isUploaded(scene: *const Scene, record: *const Record) bool {
    const x, const y, const w, const h = record.a;
    const drawn: scenes.PixelRect = .{ .x = x, .y = y, .w = w, .h = h };
    return for (scene.uploads.items) |upload| {
        if (upload.format != .rgba8 or upload.page != record.page) continue;
        if (drawn.overlaps(.{ .x = upload.rect.x, .y = upload.rect.y, .w = upload.rect.w, .h = upload.rect.h })) break true;
    } else false;
}
