//! What a paint changed of a segment that was drawn before: the records, runs
//! and views that came or went among those that stay, and those that changed,
//! so that the damage holds what they show and not all that the segment covers.

const std = @import("std");
const geometry = @import("../geometry.zig");
const scenes = @import("../scene.zig");
const Rect = geometry.Rect;
const Record = scenes.Record;
const Scene = scenes.Scene;
const Segment = scenes.Segment;

/// The most records that came and went together that the damage measures. When
/// more did, the whole segment is damaged.
const max_records = 512;

/// The most runs of a segment that are paired with those it was drawn with
/// when some came or went.
const max_runs = 64;

const none = std.math.maxInt(u32);

/// Where records came and went, as `std.ArrayList.replaceRange` takes it: `now`
/// records from `start` on stand where `was` drawn ones did. The records before
/// and after them stay, each in the place of the drawn one.
pub const Splice = struct {
    start: u32 = 0,
    was: u32 = 0,
    now: u32 = 0,

    /// How many of the records that stay stand before the drawn `record`.
    fn stayBefore(splice: Splice, record: u32) u32 {
        return countBefore(splice.start, splice.was, record);
    }

    /// `stayBefore` for a record of the paint.
    fn stayBeforeNow(splice: Splice, record: u32) u32 {
        return countBefore(splice.start, splice.now, record);
    }

    fn countBefore(start: u32, len: u32, record: u32) u32 {
        return if (record <= start) record else @max(start, record -| len);
    }
};

/// What stays of a segment.
pub const Stay = struct {
    splice: Splice = .{},
    /// For each run of the paint, the drawn run that cuts and moves the same
    /// records in the same way, or `none`. Null where each run has the drawn
    /// one with its index.
    runs: ?[]const u32 = null,
};

/// Adds to the damage what records of painted segment `index` came, went or
/// changed since it was drawn show and showed, and the views in it that draw in
/// another order, and returns true. Returns false and adds nothing where that
/// is most of the segment, or where a run that came, went or changed holds
/// records that stay. The segment shows the part `covered` of the window.
pub noinline fn damage(scene: *Scene, index: u32, covered: Rect) bool {
    const segment = &scene.segments.items[index];
    const drawn = &scene.drawn.items[index];
    // A top run is known by its index, which the drawn one may not have had.
    for (scene.top_layer.items) |top| if (top.segment == index) return false;
    if (drawn.origins.items.len != drawn.clips.items.len) return false;

    const records = segment.records.items;
    const before = drawn.records.items;
    const shared = @min(records.len, before.len);
    const start = scenes.findChanged(records[0..shared], before[0..shared], 0) orelse shared;
    var splice: Splice = .{ .start = @intCast(start), .was = @intCast(before.len - shared), .now = @intCast(records.len - shared) };
    // The records that differ though they stay, counted without those that came
    // and went, which stand before them or, failing that, after them.
    var changed: [scenes.max_damaged_records]u32 = undefined;
    const len = findAllChanged(records[start + splice.now ..], before[start + splice.was ..], start, &changed) orelse len: {
        const end = shared - countSameAtEnd(records[records.len - shared + start ..], before[before.len - shared + start ..]);
        if (splice.was != splice.now) if (findAllChanged(records[start..end], before[start..end], start, &changed)) |len| {
            splice.start = @intCast(end);
            break :len len;
        };
        splice.was += @intCast(end - start);
        splice.now += @intCast(end - start);
        break :len 0;
    };
    if (splice.was + splice.now > max_records) return false;

    var paired: [max_runs]u32 = undefined;
    if (segment.clips.items.len > paired.len or drawn.clips.items.len > paired.len) return false;
    const runs = paired[0..segment.clips.items.len];
    if (!pairRuns(segment.clips.items, drawn.clips.items, splice, drawn.has_order, runs)) return false;

    for (changed[0..len]) |record| damageRecord(scene, index, covered, if (record < splice.start) record else record + splice.now);
    damageRange(scene, index, covered, splice.start, splice.now);
    // A scroll may have moved a run since it was drawn.
    for (segment.clips.items, runs, 0..) |run, was, at| {
        if (was != none and !std.meta.eql(run.origin, drawn.origins.items[was])) scene.damageRect(scenes.shownClip(scene, index, @intCast(at)));
    }
    {
        // What is placed by the segment's lists was placed by those it was
        // drawn with.
        swapLists(segment, drawn);
        defer swapLists(segment, drawn);
        for (changed[0..len]) |record| damageRecord(scene, index, drawn.covered, if (record < splice.start) record else record + splice.was);
        damageRange(scene, index, drawn.covered, splice.start, splice.was);
        // The lists say where a scroll moved a run, not where it was drawn.
        for (segment.clips.items, drawn.origins.items, 0..) |run, origin, at| {
            if (!std.meta.eql(run.origin, origin)) scene.damageRect(scenes.shownClip(scene, index, @intCast(at)));
        }
    }
    scenes.keepOrigins(segment, drawn);
    if (drawn.has_order) damageReordered(scene, index, .{ .splice = splice, .runs = runs });
    return true;
}

fn swapLists(segment: *Segment, drawn: *scenes.Drawn) void {
    std.mem.swap(std.ArrayList(Record), &segment.records, &drawn.records);
    std.mem.swap(std.ArrayList(Segment.Clip), &segment.clips, &drawn.clips);
}

/// The records where `a` and `b`, which are as long, differ, each counted from
/// `first` on, written to `changed`, and how many there are. Null when
/// `changed` has no room for them.
fn findAllChanged(a: []const Record, b: []const Record, first: usize, changed: []u32) ?usize {
    var len: usize = 0;
    var next: usize = 0;
    while (scenes.findChanged(a, b, next)) |record| : (len += 1) {
        if (len == changed.len) return null;
        changed[len] = @intCast(first + record);
        next = record + 1;
    }
    return len;
}

/// How many records at the end of `a` and `b`, which are as long, are the same.
fn countSameAtEnd(a: []const Record, b: []const Record) usize {
    var same: usize = 0;
    while (same < a.len) : (same += 1) {
        if (!std.mem.eql(u8, std.mem.asBytes(&a[a.len - 1 - same]), std.mem.asBytes(&b[b.len - 1 - same]))) break;
    }
    return same;
}

/// Adds to the damage what `record` of segment `index` shows of `covered`.
fn damageRecord(scene: *Scene, index: u32, covered: Rect, record: u32) void {
    scene.damageRect(scenes.intersect(covered, scenes.shownComposed(scene, index, record)));
}

/// `damageRecord` for `len` records from `first` on: each, or the rectangle
/// around them where they are many.
fn damageRange(scene: *Scene, index: u32, covered: Rect, first: u32, len: u32) void {
    if (len > scenes.max_damaged_records) return scene.damageRect(scenes.intersect(covered, scenes.shownRecords(scene, index, first, first + len)));
    for (first..first + len) |record| damageRecord(scene, index, covered, @intCast(record));
}

/// Finds for each of `runs` the run of `drawn` that holds the same records that
/// stay, and cuts and moves them as it does, and writes its index to `paired`,
/// or `none`. Returns false where a run that has none, on either side, holds a
/// record that stays, or a view while no order of the views `has_order`.
fn pairRuns(runs: []const Segment.Clip, drawn: []const Segment.Clip, splice: Splice, has_order: bool, paired: []u32) bool {
    var passed: usize = 0;
    for (runs, paired) |run, *pair| {
        pair.* = for (drawn[passed..], passed..) |was, at| {
            if (splice.stayBeforeNow(run.first) == splice.stayBefore(was.first) and splice.stayBeforeNow(run.end) == splice.stayBefore(was.end) and
                std.meta.eql(run.origin, was.origin) and std.meta.eql(run.rect, was.rect)) break @intCast(at);
        } else none;
        if (pair.* == none) {
            if (splice.stayBeforeNow(run.first) != splice.stayBeforeNow(run.end) or (!has_order and run.end_child != run.first_child)) return false;
            continue;
        }
        if (!holdNoneThatStays(drawn[passed..pair.*], splice, has_order)) return false;
        passed = pair.* + 1;
    }
    return holdNoneThatStays(drawn[passed..], splice, has_order);
}

fn holdNoneThatStays(gone: []const Segment.Clip, splice: Splice, has_order: bool) bool {
    return for (gone) |run| {
        if (splice.stayBefore(run.first) != splice.stayBefore(run.end) or (!has_order and run.end_child != run.first_child)) break false;
    } else true;
}

/// Adds to the damage what each view in painted segment `index` covers, with
/// the views inside it, that draws after another view, after fewer or more of
/// the segment's records that stay, or inside another run than when the segment
/// was last drawn, which neither its records nor its own say. One that was not
/// drawn covers nothing yet. With `stay` at null the segment is damaged whole,
/// so that only the order of its views is left to look at.
pub noinline fn damageReordered(scene: *Scene, index: u32, stay: ?Stay) void {
    const segment = &scene.segments.items[index];
    const drawn = &scene.drawn.items[index];
    const all = scene.drawn_children.items[index].items;
    const holds_same = if (stay) |found| found.runs == null else true;
    if (holds_same and std.mem.eql(u8, std.mem.sliceAsBytes(segment.children.items), std.mem.sliceAsBytes(all))) return;
    // How many views that went are passed over to find one that stays.
    const reach = 32;
    var passed: usize = 0;
    for (segment.children.items, 0..) |child, at| {
        const was = for (all[passed..@min(passed + reach, all.len)], passed..) |other, i| {
            if (other.segment == child.segment) break i;
        } else {
            damageWithin(scene, child.segment);
            continue;
        };
        passed = was + 1;
        const found = stay orelse continue;
        if (found.splice.stayBeforeNow(child.before) != found.splice.stayBefore(all[was].before) or
            !isInSameRuns(segment.clips.items, drawn.clips.items, found.runs, at, was)) damageWithin(scene, child.segment);
    }
}

/// Whether the runs that hold view `child` are those of `drawn` that held it as
/// view `was`, where `paired` pairs them as `Stay.runs` does.
fn isInSameRuns(runs: []const Segment.Clip, drawn: []const Segment.Clip, paired: ?[]const u32, child: usize, was: usize) bool {
    var passed: usize = 0;
    for (runs, 0..) |run, at| {
        const pair = if (paired) |found| found[at] else at;
        const is_inside = holdsChild(run, child);
        if (pair == none) {
            if (is_inside) return false;
            continue;
        }
        for (drawn[passed..pair]) |gone| if (holdsChild(gone, was)) return false;
        if (is_inside != holdsChild(drawn[pair], was)) return false;
        passed = pair + 1;
    }
    return for (drawn[passed..]) |gone| {
        if (holdsChild(gone, was)) break false;
    } else true;
}

fn holdsChild(run: Segment.Clip, child: usize) bool {
    return child >= run.first_child and child < run.end_child;
}

/// Adds to the damage what segment `index` and the views inside it covered when
/// `compose` last placed them.
fn damageWithin(scene: *Scene, index: u32) void {
    scene.damageRect(scene.drawn.items[index].covered);
    for (scene.segments.items[index].children.items) |child| damageWithin(scene, child.segment);
}
