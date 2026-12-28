//! What shows a selection among the records of a scene: the backgrounds under
//! the selected texts, the letters and lines in the color of `::selection` in
//! place of their own, and the wash over a selected picture. The records stand
//! in a segment of the scene's own, each in the coordinates of the segment it
//! goes among, and `splice` cuts the draw items there. So whatever places,
//! cuts and fades a text does so to its highlight.

const Highlight = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const scenes = @import("../scene.zig");
const PlaneGroups = @import("../scene/PlaneGroups.zig");
const Rect = geometry.Rect;
const DrawItem = scenes.DrawItem;
const PlaneItem = scenes.PlaneItem;
const Record = scenes.Record;
const Scene = scenes.Scene;

/// The segment that holds the records, which the first `show` adds to
/// `Scene.segments`, or `none`.
segment: u32 = none,
/// Where the records go, in the order of the segments and of their records.
places: std.ArrayList(Place) = .empty,
/// Where each record shows, by its index in the segment.
shown: std.ArrayList(Shown) = .empty,
/// What the frame under way shows, which `show` takes.
next: Next = .{},
/// The items being written, kept for their capacity.
items: std.ArrayList(DrawItem) = .empty,

pub const none = std.math.maxInt(u32);

/// A run of the highlight's records and where it goes among those of a segment.
pub const Place = struct {
    segment: u32,
    /// The record it goes before, and one past the last record it replaces,
    /// which is `at` where it replaces none.
    at: u32,
    end: u32,
    first: u32,
    len: u32 = 0,
    /// Whether it follows the record before `at`, where a clip or a view that
    /// starts at `at` must not take it.
    is_after: bool = false,
    /// The segment of the view whose planes `segment` holds, or `none`.
    planes_of: u32 = none,
    /// Whether `segment` is that of a view mounted in a plane.
    is_mounted: bool = false,

    fn order(context: [2]u32, place: Place) std.math.Order {
        return std.math.order(context[0], place.segment).differ() orelse std.math.order(context[1], place.at);
    }

    fn lessThan(_: void, a: Place, b: Place) bool {
        return switch (order(.{ a.segment, a.at }, b)) {
            .lt => true,
            .gt => false,
            .eq => a.is_after and !b.is_after,
        };
    }
};

/// Where a record of the highlight shows.
pub const Shown = struct {
    /// The rectangle, in window coordinates, cut by what clips the text.
    rect: Rect,
    /// For a part of a record that keeps its own color, that record, as an
    /// index into the place's segment.
    origin: u32 = none,
};

const Next = struct {
    records: std.ArrayList(Record) = .empty,
    places: std.ArrayList(Place) = .empty,
    shown: std.ArrayList(Shown) = .empty,
};

/// The highlight that `held` points to, made the first time.
pub fn of(gpa: Allocator, held: *?*Highlight) Allocator.Error!*Highlight {
    if (held.*) |highlight| return highlight;
    const highlight = try gpa.create(Highlight);
    highlight.* = .{};
    held.* = highlight;
    return highlight;
}

pub fn deinit(highlight: *Highlight, gpa: Allocator) void {
    highlight.places.deinit(gpa);
    highlight.shown.deinit(gpa);
    highlight.next.records.deinit(gpa);
    highlight.next.places.deinit(gpa);
    highlight.next.shown.deinit(gpa);
    highlight.items.deinit(gpa);
    highlight.* = undefined;
}

/// Starts what the frame under way shows.
pub fn begin(highlight: *Highlight) void {
    highlight.next.records.clearRetainingCapacity();
    highlight.next.places.clearRetainingCapacity();
    highlight.next.shown.clearRetainingCapacity();
}

/// Opens a place, which the records that `append` adds go to.
pub fn open(highlight: *Highlight, gpa: Allocator, place: Place) Allocator.Error!void {
    var opened = place;
    opened.first = @intCast(highlight.next.records.items.len);
    try highlight.next.places.append(gpa, opened);
}

/// Adds `record` to the place opened last.
pub fn append(highlight: *Highlight, gpa: Allocator, record: Record, shown: Shown) Allocator.Error!void {
    const next = &highlight.next;
    try next.records.ensureUnusedCapacity(gpa, 1);
    try next.shown.append(gpa, shown);
    next.records.appendAssumeCapacity(record);
    next.places.items[next.places.items.len - 1].len += 1;
}

/// The place opened last, as long as nothing else was opened.
pub fn last(highlight: *Highlight) *Place {
    return &highlight.next.places.items[highlight.next.places.items.len - 1];
}

/// Shows what was added since `begin`, and damages where it differs from what
/// showed. A frame that changes nothing of it damages and allocates nothing.
pub fn show(highlight: *Highlight, scene: *Scene, gpa: Allocator) Allocator.Error!void {
    const next = &highlight.next;
    if (highlight.segment == none) {
        if (next.records.items.len == 0) return;
        try highlight.addSegment(scene, gpa);
    }
    for (next.places.items) |place| {
        const records = next.records.items[place.first..][0..place.len];
        if (place.planes_of != none) {
            growContext(scene, place, records);
        } else if (place.is_mounted) {
            // The plane around the view asks its bounds how far it reaches.
            const bounds = &scene.segments.items[place.segment].bounds;
            for (records) |record| bounds.* = scenes.hull(bounds.*, record.rect);
        }
    }
    const segment = &scene.segments.items[highlight.segment];
    const before = segment.records.items;
    const now = next.records.items;
    const least = @min(before.len, now.len);
    var same: usize = 0;
    while (same < least and isSame(before[same], highlight.shown.items[same], now[same], next.shown.items[same])) same += 1;
    var tail: usize = 0;
    while (tail < least - same) : (tail += 1) {
        const b = before.len - 1 - tail;
        const n = now.len - 1 - tail;
        if (!isSame(before[b], highlight.shown.items[b], now[n], next.shown.items[n])) break;
    }
    damage(scene, highlight.places.items, before, highlight.shown.items, same, before.len - tail);
    damage(scene, next.places.items, now, next.shown.items, same, now.len - tail);
    std.mem.sort(Place, next.places.items, {}, Place.lessThan);
    // Both lists of each pair get the room the longer one has, so that the
    // frame that swaps them back allocates nothing.
    try segment.records.ensureTotalCapacityPrecise(gpa, next.records.capacity);
    try highlight.places.ensureTotalCapacityPrecise(gpa, next.places.capacity);
    try highlight.shown.ensureTotalCapacityPrecise(gpa, next.shown.capacity);
    std.mem.swap(std.ArrayList(Record), &segment.records, &next.records);
    std.mem.swap(std.ArrayList(Place), &highlight.places, &next.places);
    std.mem.swap(std.ArrayList(Shown), &highlight.shown, &next.shown);
    scene.extras.highlight = highlight.places.items.len != 0;
    if (same + tail == before.len and before.len == now.len) return;
    var bounds: ?Rect = null;
    for (now) |record| bounds = if (bounds) |so_far| scenes.hull(so_far, record.rect) else record.rect;
    segment.bounds = bounds orelse .{};
    highlight.advance(scene);
}

fn isSame(a: Record, a_shown: Shown, b: Record, b_shown: Shown) bool {
    return std.mem.eql(u8, std.mem.asBytes(&a), std.mem.asBytes(&b)) and std.meta.eql(a_shown.rect, b_shown.rect);
}

/// Damages where the records from `first` up to `end` show, which stand at
/// `places`.
fn damage(scene: *Scene, places: []const Place, records: []const Record, shown: []const Shown, first: usize, end: usize) void {
    if (first == end) return;
    for (places) |place| {
        const from = @max(first, place.first);
        const to = @min(end, place.first + place.len);
        if (from >= to) continue;
        if (place.planes_of != none) {
            scenes.damageHeld(scene, place.planes_of, place.segment, place.at -| @intFromBool(place.is_after));
            continue;
        }
        if (place.is_mounted) {
            // `plane_views` damages a view in a plane that has changed.
            scene.segments.items[place.segment].generation +%= 1;
            continue;
        }
        if (!scene.has_damage) continue;
        const is_filtered = place.segment < scene.effects.items.len and scene.effects.items[place.segment].groups.items.len != 0 and place.segment < scene.drawn.items.len;
        for (records[from..to], shown[from..to]) |record, where| {
            scene.damageRect(where.rect);
            // The filter of a group around the text draws past it.
            if (is_filtered) scene.damageRect(scenes.placeRecord(scene, place.segment, place.at -| @intFromBool(place.is_after), record.rect));
        }
    }
}

/// Has the 3D context that draws `place`, which paint measured by what the
/// text draws, reach around `records` too.
fn growContext(scene: *Scene, place: Place, records: []const Record) void {
    const spatial = &scene.spatial.items[place.planes_of];
    const planes = spatial.planes.items;
    const at = place.at -| @intFromBool(place.is_after);
    var holder: ?*const scenes.Plane = null;
    // The planes are in paint order, so the last that holds it is innermost.
    for (planes) |*plane| {
        const run = spatial.runs.items[plane.run];
        if (at >= run.first and at < run.end) holder = plane;
    }
    const plane = holder orelse return;
    if (plane.is_collapsed) return;
    var sorted = plane;
    while (sorted.context == scenes.Plane.none) sorted = &planes[sorted.outer];
    const context = &spatial.contexts.items[sorted.context];
    const view = &scene.segments.items[place.planes_of];
    if (context.record >= view.records.items.len) return;
    const map: PlaneGroups.Map = .init(plane.placed, scene.scale);
    var box = context.box;
    for (records) |record| {
        const reach = map.bounds(record.rect);
        // An edge is smoothed over a pixel on each side.
        box = scenes.hull(box, .{ .x = reach.x - 1, .y = reach.y - 1, .w = reach.w + 2, .h = reach.h + 2 });
    }
    if (std.meta.eql(box, context.box)) return;
    context.box = box;
    view.records.items[context.record] = .context(sorted.context, box, context.stamp);
    view.bounds = scenes.hull(view.bounds, box);
    if (place.planes_of < scene.effects.items.len) {
        if (scenes.growGroups(scene, place.planes_of)) |grown| view.bounds = scenes.hull(view.bounds, grown);
    }
}

/// Moves the generation of the segment on. The damage is added, so whoever
/// compares generations finds the segment as it was drawn.
fn advance(highlight: *const Highlight, scene: *Scene) void {
    const segment = &scene.segments.items[highlight.segment];
    segment.generation +%= 1;
    if (highlight.segment < scene.drawn.items.len) scene.drawn.items[highlight.segment].generation = segment.generation;
}

fn addSegment(highlight: *Highlight, scene: *Scene, gpa: Allocator) Allocator.Error!void {
    try scene.segments.ensureUnusedCapacity(gpa, 1);
    try scene.drawn.ensureUnusedCapacity(gpa, 1);
    highlight.segment = @intCast(scene.segments.items.len);
    scene.segments.appendAssumeCapacity(.{});
    // `drawn` keeps one for each segment, as the window keeps it.
    if (scene.drawn.items.len + 1 == scene.segments.items.len) scene.drawn.appendAssumeCapacity(.{});
}

/// Puts the highlight among the items of `scene` from `first` on, each run
/// with the placement of the item it goes into.
pub noinline fn splice(scene: *Scene, gpa: Allocator, first: usize) Allocator.Error!void {
    const highlight = scene.inserted.highlight orelse return;
    highlight.follow(scene);
    highlight.items.clearRetainingCapacity();
    var from: ?usize = null;
    for (scene.items.items[first..], first..) |item, i| {
        var cuts: Cuts = .init(highlight, item.segment, item.first, item.len);
        if (from == null) {
            if (!cuts.isCut()) continue;
            from = i;
        }
        while (cuts.next()) |run| try highlight.items.append(gpa, .{ .segment = run.segment, .first = run.first, .len = run.len, .placement = item.placement });
    }
    scene.items.shrinkRetainingCapacity(from orelse return);
    try scene.items.appendSlice(gpa, highlight.items.items);
}

/// Gives each part of a record that keeps its own color the color the record
/// has now, which a look may have rewritten since `show`.
fn follow(highlight: *const Highlight, scene: *Scene) void {
    const records = scene.segments.items[highlight.segment].records.items;
    var has_changed = false;
    for (highlight.places.items) |place| {
        const own = scene.segments.items[place.segment].records.items;
        for (records[place.first..][0..place.len], highlight.shown.items[place.first..][0..place.len]) |*record, shown| {
            if (shown.origin >= own.len or std.meta.eql(record.color, own[shown.origin].color)) continue;
            record.color = own[shown.origin].color;
            has_changed = true;
        }
    }
    if (has_changed) highlight.advance(scene);
}

/// A run of records that draws in place of a part of an item.
const Run = struct { segment: u32, first: u32, len: u32 };

/// The runs that draw in place of an item: what the highlight leaves of its
/// records, and what of the highlight goes among them.
const Cuts = struct {
    own: u32,
    places: []const Place,
    segment: u32,
    first: u32,
    at: u32,
    end: u32,
    /// The run of the highlight that follows the one `next` just returned.
    held: ?Run = null,

    fn init(highlight: *const Highlight, segment: u32, first: u32, len: u32) Cuts {
        const places = highlight.places.items;
        return .{
            .own = highlight.segment,
            .places = places[std.sort.lowerBound(Place, places, [2]u32{ segment, first }, Place.order)..],
            .segment = segment,
            .first = first,
            .at = first,
            .end = first + len,
        };
    }

    /// The next place in the item, which is taken from `places`.
    fn take(cuts: *Cuts) ?Place {
        while (cuts.places.len != 0) {
            const place = cuts.places[0];
            if (place.segment != cuts.segment or place.at > cuts.end or (place.at == cuts.end and !place.is_after)) return null;
            cuts.places = cuts.places[1..];
            // It follows a record of the item before.
            if (place.is_after and place.at == cuts.first) continue;
            return place;
        }
        return null;
    }

    fn isCut(cuts: Cuts) bool {
        var rest = cuts;
        return rest.take() != null;
    }

    fn next(cuts: *Cuts) ?Run {
        if (cuts.held) |run| {
            cuts.held = null;
            return run;
        }
        while (cuts.take()) |place| {
            const before: Run = .{ .segment = cuts.segment, .first = cuts.at, .len = place.at -| cuts.at };
            cuts.at = @max(cuts.at, @min(place.end, cuts.end));
            const run: Run = .{ .segment = cuts.own, .first = place.first, .len = place.len };
            if (before.len != 0) {
                if (run.len != 0) cuts.held = run;
                return before;
            }
            if (run.len != 0) return run;
        }
        if (cuts.at == cuts.end) return null;
        defer cuts.at = cuts.end;
        return .{ .segment = cuts.segment, .first = cuts.at, .len = cuts.end - cuts.at };
    }
};

/// A visitor of `scene.emitPlanes` that hands `visitor` each item with the
/// highlight among its records.
pub fn cutter(highlight: *const Highlight, visitor: anytype) Cutter(@TypeOf(visitor)) {
    return .{ .highlight = highlight, .visitor = visitor };
}

fn Cutter(comptime Visitor: type) type {
    return struct {
        highlight: *const Highlight,
        visitor: Visitor,

        const Self = @This();
        const Pointed = @typeInfo(Visitor).pointer.child;

        pub fn drawItem(self: *Self, item: PlaneItem) void {
            var cuts: Cuts = .init(self.highlight, item.segment, item.first, item.len);
            while (cuts.next()) |run| {
                var part = item;
                part.segment = run.segment;
                part.first = run.first;
                part.len = run.len;
                self.visitor.drawItem(part);
            }
        }

        pub fn openCut(self: *Self, segment: u32, record: u32, matrix: @import("../space.zig").Mat4) void {
            if (@hasDecl(Pointed, "openCut")) self.visitor.openCut(segment, record, matrix);
        }

        pub fn closeCut(self: *Self) void {
            if (@hasDecl(Pointed, "closeCut")) self.visitor.closeCut();
        }
    };
}

const testing = std.testing;

/// A highlight in segment 9 with `places`, for the tests of `Cuts`.
fn placed(gpa: Allocator, places: []const Place) !Highlight {
    var highlight: Highlight = .{ .segment = 9 };
    try highlight.places.appendSlice(gpa, places);
    std.mem.sort(Place, highlight.places.items, {}, Place.lessThan);
    return highlight;
}

fn expectRuns(highlight: *const Highlight, segment: u32, first: u32, len: u32, expected: []const Run) !void {
    var cuts: Cuts = .init(highlight, segment, first, len);
    for (expected) |run| try testing.expectEqual(@as(?Run, run), cuts.next());
    try testing.expectEqual(null, cuts.next());
}

test Cuts {
    const gpa = testing.allocator;
    var highlight = try placed(gpa, &.{
        // Under records 4 to 6, and in place of 5 and 6.
        .{ .segment = 1, .at = 5, .end = 7, .first = 1, .len = 3 },
        .{ .segment = 1, .at = 4, .end = 4, .first = 0, .len = 1 },
        // Over record 9, and under record 10.
        .{ .segment = 1, .at = 10, .end = 10, .first = 5, .len = 1 },
        .{ .segment = 1, .at = 10, .end = 10, .first = 4, .len = 1, .is_after = true },
        .{ .segment = 2, .at = 0, .end = 0, .first = 6, .len = 2 },
    });
    defer highlight.deinit(gpa);
    try expectRuns(&highlight, 1, 0, 20, &.{
        .{ .segment = 1, .first = 0, .len = 4 },
        .{ .segment = 9, .first = 0, .len = 1 },
        .{ .segment = 1, .first = 4, .len = 1 },
        .{ .segment = 9, .first = 1, .len = 3 },
        .{ .segment = 1, .first = 7, .len = 3 },
        .{ .segment = 9, .first = 4, .len = 1 },
        .{ .segment = 9, .first = 5, .len = 1 },
        .{ .segment = 1, .first = 10, .len = 10 },
    });
    // What follows record 9 goes with the item that holds it, and what comes
    // before record 10 with the item that holds that one.
    try expectRuns(&highlight, 1, 8, 2, &.{ .{ .segment = 1, .first = 8, .len = 2 }, .{ .segment = 9, .first = 4, .len = 1 } });
    try expectRuns(&highlight, 1, 10, 3, &.{ .{ .segment = 9, .first = 5, .len = 1 }, .{ .segment = 1, .first = 10, .len = 3 } });
    try expectRuns(&highlight, 2, 0, 3, &.{ .{ .segment = 9, .first = 6, .len = 2 }, .{ .segment = 2, .first = 0, .len = 3 } });
    try expectRuns(&highlight, 3, 0, 3, &.{.{ .segment = 3, .first = 0, .len = 3 }});
}
