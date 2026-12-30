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
/// is most of the segment, where the damage has most of it already, or where a
/// run that came, went or changed holds records that stay. The segment shows the
/// part `covered` of the window.
pub noinline fn damage(scene: *Scene, index: u32, covered: Rect) bool {
    // The look of an element that fills the view, such as a row under the
    // pointer, damaged it before.
    if (isMostDamaged(scene, covered)) return false;
    const segment = &scene.segments.items[index];
    const drawn = &scene.drawn.items[index];
    const records = segment.records.items;
    const before = drawn.records.items;
    const shared: u32 = @intCast(@min(records.len, before.len));
    const start: u32 = @intCast(scenes.findChanged(records[0..shared], before[0..shared], 0) orelse shared);
    // A background that came or went is under the rest of the segment, which
    // then needs no look.
    if (records.len > shared) {
        if (isMostOf(records[start], covered)) return false;
    } else if (start < before.len and isMostOf(before[start], drawn.covered)) return false;
    // A top run is known by its index, which the drawn one may not have had.
    for (scene.top_layer.items) |top| if (top.segment == index) return false;
    if (drawn.origins.items.len != drawn.clips.items.len) return false;

    var splice: Splice = .{ .start = start, .was = @intCast(before.len - shared), .now = @intCast(records.len - shared) };
    const end = shared - countSameAtEnd(records[start + splice.now ..], before[start + splice.was ..]);
    // The records that differ though they stay, counted without those that came
    // and went, which stand before them or after them, whichever leaves fewer.
    var changed: []const u32 = &.{};
    var rooms: [2][scenes.max_damaged_records]u32 = undefined;
    if (start != end) {
        const later = findAllChanged(records[start + splice.now .. end + splice.now], before[start + splice.was .. end + splice.was], start, &rooms[0]);
        const earlier = findAllChanged(records[start..end], before[start..end], start, &rooms[1]);
        if (earlier != null and (later == null or earlier.?.len < later.?.len)) {
            splice.start = end;
            changed = earlier.?;
        } else if (later) |found| {
            changed = found;
        } else {
            splice.was += end - start;
            splice.now += end - start;
        }
    }
    if (splice.was + splice.now > max_records) return false;

    var paired: [max_runs]u32 = undefined;
    if (segment.clips.items.len > paired.len or drawn.clips.items.len > paired.len) return false;
    const runs = paired[0..segment.clips.items.len];
    if (!pairRuns(segment.clips.items, drawn.clips.items, splice, drawn.has_order, runs)) {
        // A record that differs may stand in a run that came or went, so then
        // none of them stays.
        if (changed.len == 0) return false;
        changed = &.{};
        splice = .{ .start = start, .was = @as(u32, @intCast(before.len - shared)) + end - start, .now = @as(u32, @intCast(records.len - shared)) + end - start };
        if (splice.was + splice.now > max_records or !pairRuns(segment.clips.items, drawn.clips.items, splice, drawn.has_order, runs)) return false;
    }

    for (changed) |record| damageRecord(scene, index, covered, if (record < splice.start) record else record + splice.now);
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
        for (changed) |record| damageRecord(scene, index, drawn.covered, if (record < splice.start) record else record + splice.was);
        damageRange(scene, index, drawn.covered, splice.start, splice.was);
        // The lists say where a scroll moved a run, not where it was drawn.
        for (segment.clips.items, drawn.origins.items, 0..) |run, origin, at| {
            if (!std.meta.eql(run.origin, origin)) scene.damageRect(scenes.shownClip(scene, index, @intCast(at)));
        }
    }
    if (index < scene.effects.items.len) damageRegrouped(scene, index, covered, splice, changed);
    scenes.keepOrigins(segment, drawn);
    if (drawn.has_order) damageReordered(scene, index, .{ .splice = splice, .runs = runs });
    return true;
}

/// Adds to the damage what stands in each effect group of painted segment `index`
/// that came or went around records that stay: a clip path or a mask of the group
/// leaves out of the group's own rectangle what it cuts. `changed` are the records
/// that differ though they stay, as `damage` counts them. Out of line, as a
/// segment whose elements never opened a group pays one comparison.
pub noinline fn damageRegrouped(scene: *Scene, index: u32, covered: Rect, splice: Splice, changed: []const u32) void {
    const segment = &scene.segments.items[index];
    const drawn = &scene.drawn.items[index];
    const records = segment.records.items;
    const before = drawn.records.items;
    damageMarked(scene, index, covered, records, before, splice, changed);
    swapLists(segment, drawn);
    defer swapLists(segment, drawn);
    damageMarked(scene, index, drawn.covered, before, records, .{ .start = splice.start, .was = splice.now, .now = splice.was }, changed);
}

/// `damageRegrouped` for the groups that `records` mark, those of segment `index`,
/// where `splice` brought their marks or `others` have no such mark in the place.
fn damageMarked(scene: *Scene, index: u32, covered: Rect, records: []const Record, others: []const Record, splice: Splice, changed: []const u32) void {
    for (records[splice.start..][0..splice.now], splice.start..) |record, at| {
        if (record.groupOf()) |mark| damageGroup(scene, index, covered, records, mark, at);
    }
    for (changed) |record| {
        const is_before = record < splice.start;
        const at = if (is_before) record else record + splice.now;
        const mark = records[at].groupOf() orelse continue;
        if (others[if (is_before) record else record + splice.was].groupOf()) |other| if (other.part == mark.part) continue;
        damageGroup(scene, index, covered, records, mark, at);
    }
}

/// Adds to the damage what stands between the records that open and close the
/// group of `mark`, which is record `at` of `records`, without what cuts it.
fn damageGroup(scene: *Scene, index: u32, covered: Rect, records: []const Record, mark: Record.GroupMark, at: usize) void {
    var first = at;
    while (!isMark(records[first], mark.index, .open)) : (first -= 1) if (first == 0) return;
    var end = at;
    while (!isMark(records[end], mark.index, .close)) : (end += 1) if (end + 1 == records.len) return;
    scene.damageRect(scenes.intersect(covered, scenes.shownRecords(scene, index, @intCast(first + 1), @intCast(end))));
}

fn isMark(record: Record, group: u32, part: @FieldType(Record.GroupMark, "part")) bool {
    const mark = record.groupOf() orelse return false;
    return mark.index == group and mark.part == part;
}

fn swapLists(segment: *Segment, drawn: *scenes.Drawn) void {
    std.mem.swap(std.ArrayList(Record), &segment.records, &drawn.records);
    std.mem.swap(std.ArrayList(Segment.Clip), &segment.clips, &drawn.clips);
}

/// Whether the damage holds half or more of `covered`.
fn isMostDamaged(scene: *const Scene, covered: Rect) bool {
    const scale = scene.scale;
    const left = covered.x * scale;
    const top = covered.y * scale;
    const right = left + (covered.w * scale);
    const bottom = top + (covered.h * scale);
    var rest = covered.w * scale * covered.h * scale / 2;
    // The rectangles share no pixel.
    for (scene.damage.rects()) |rect| {
        // An `i32` turns into a float in one instruction, a `u32` in several,
        // and a comparison is one where `@min` asks for a NaN as well.
        const x: f32 = @floatFromInt(@as(i32, @bitCast(rect.x)));
        const y: f32 = @floatFromInt(@as(i32, @bitCast(rect.y)));
        const x_end = x + @as(f32, @floatFromInt(@as(i32, @bitCast(rect.w))));
        const y_end = y + @as(f32, @floatFromInt(@as(i32, @bitCast(rect.h))));
        const w = (if (right < x_end) right else x_end) - (if (left > x) left else x);
        const h = (if (bottom < y_end) bottom else y_end) - (if (top > y) top else y);
        if (w <= 0 or h <= 0) continue;
        rest -= w * h;
        if (rest <= 0) return true;
    }
    return false;
}

/// Whether `record` draws over half or more of `covered`, by its size alone.
fn isMostOf(record: Record, covered: Rect) bool {
    const rect = scenes.drawnRect(record);
    return 2 * rect.w * rect.h >= covered.w * covered.h;
}

/// The records where `a` and `b`, which are as long, differ, each counted from
/// `first` on and written to `changed`. Null when that has no room for them.
fn findAllChanged(a: []const Record, b: []const Record, first: u32, changed: []u32) ?[]const u32 {
    var len: usize = 0;
    var next: usize = 0;
    while (scenes.findChanged(a, b, next)) |record| : (len += 1) {
        if (len == changed.len) return null;
        changed[len] = first + @as(u32, @intCast(record));
        next = record + 1;
    }
    return changed[0..len];
}

/// How many records at the end of `a` and `b`, which are as long, are the same.
/// Compares runs of records as bytes, as `findChanged` does.
fn countSameAtEnd(a: []const Record, b: []const Record) u32 {
    const run = 16;
    var end = a.len;
    while (end != 0) {
        const start = end -| run;
        if (!std.mem.eql(u8, std.mem.sliceAsBytes(a[start..end]), std.mem.sliceAsBytes(b[start..end]))) {
            while (std.mem.eql(u8, std.mem.asBytes(&a[end - 1]), std.mem.asBytes(&b[end - 1]))) end -= 1;
            break;
        }
        end = start;
    }
    return @intCast(a.len - end);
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
