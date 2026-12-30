//! The effect groups inside the planes of a 3D rendering context, and the
//! contours that cut there. A renderer draws a group from the records
//! between its marks in a segment, and those of a group in a plane stand
//! among the plane's, which draw through a matrix. `spread` puts in place of
//! each context that holds a group the marks of its groups, measured on
//! screen, and between them the parts of the context, each a context record
//! of its own. The parts that a contour cuts go in a placement that the
//! contour cuts where the plane shows it.

const PlaneGroups = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const filter_reach = @import("filter_reach.zig");
const geometry = @import("../geometry.zig");
const contour = @import("contour.zig");
const scenes = @import("../scene.zig");
const space = @import("../space.zig");
const style = @import("../style.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;
const Record = scenes.Record;
const Scene = scenes.Scene;
const Figure = style.shape.Figure;
const Shape = style.Shape;
const Filter = style.Filter;

/// The segment that holds the marks and the records of the parts, which the
/// first spread adds to `Scene.segments`, or `none`. Its groups are in
/// `Scene.effects`, and `Scene.spatial` has a context for each part.
segment: u32 = none,
/// The parts, by the index their context records name.
parts: std.ArrayList(Part) = .empty,
/// What the groups of the last frame point at.
arena: std.heap.ArenaAllocator.State = .init,
/// The items being written, and the half-planes of the context being
/// walked, kept for their capacity.
items: std.ArrayList(scenes.DrawItem) = .empty,
half_planes: std.ArrayList(space.HalfPlane) = .empty,
/// A hash of the records that each pass over the items wrote last, by which
/// the segment keeps its generation while they stay the same.
stamps: [2]u64 = @splat(0),

pub const empty: PlaneGroups = .{};

const none = std.math.maxInt(u32);

/// How deep groups nest in the planes of one context, and how deep contours
/// do. The marks of a group deeper are left out, and its records draw into
/// the group around it. A contour deeper cuts nothing.
const max_depth = 16;

/// What a context draws between two of the marks it hands out.
pub const Part = struct {
    /// The segment of the view whose context it is, and the context.
    segment: u32,
    context: u32,
    /// How many marks the context hands out before the part.
    marks: u32,
};

pub fn deinit(groups: *PlaneGroups, gpa: Allocator) void {
    groups.parts.deinit(gpa);
    groups.arena.promote(gpa).deinit();
    groups.items.deinit(gpa);
    groups.half_planes.deinit(gpa);
    groups.* = undefined;
}

/// Which items a pass spreads: those that `compose` wrote, which it writes
/// over, or those that `composeTop` added.
pub const Pass = enum(u1) { compose, top };

/// Spreads each context with a group that the items of `scene` from
/// `first` on draw.
pub noinline fn spread(scene: *Scene, gpa: Allocator, first: usize, pass: Pass) Allocator.Error!void {
    const self = &scene.inserted.plane_groups;
    if (pass == .compose) self.clear(scene, gpa);
    const start = self.recordsLen(scene);
    self.items.clearRetainingCapacity();
    var has_spread = false;
    for (scene.items.items[first..]) |item| {
        var at = item.first;
        const end = item.first + item.len;
        if (item.segment < scene.spatial.items.len and item.segment != self.segment) {
            for (0..scene.spatial.items[item.segment].contexts.items.len) |which| {
                const record = scene.spatial.items[item.segment].contexts.items[which].record;
                if (record < at or record >= end) continue;
                const before = self.recordsLen(scene);
                if (!try self.addContext(scene, gpa, item.segment, @intCast(which))) continue;
                has_spread = true;
                if (record > at) try self.items.append(gpa, .{ .segment = item.segment, .first = at, .len = record - at, .placement = item.placement });
                try self.addItems(scene, gpa, before, item.placement);
                at = record + 1;
            }
        }
        if (end > at) try self.items.append(gpa, .{ .segment = item.segment, .first = at, .len = end - at, .placement = item.placement });
    }
    if (!has_spread) return;
    scene.extras.group_copies = true;
    scene.items.shrinkRetainingCapacity(first);
    try scene.items.appendSlice(gpa, self.items.items);
    const segment = &scene.segments.items[self.segment];
    const stamp = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(segment.records.items[start..]));
    if (self.stamps[@backingInt(pass)] == stamp) return;
    self.stamps[@backingInt(pass)] = stamp;
    segment.generation +%= 1;
}

/// Adds the items of the records from `first` on, which `addContext` wrote
/// for a context in `placement`. What a filter reads past what shows of it
/// is an item of its own, in a placement that cuts as far outside, and so is
/// what a contour cuts, in a placement with its curve.
fn addItems(self: *PlaneGroups, scene: *Scene, gpa: Allocator, first: u32, placement: u32) Allocator.Error!void {
    const records = scene.segments.items[self.segment].records.items;
    // The placement of what each open group draws and each contour cuts,
    // outermost first.
    var placements: [2 * max_depth + 1]u32 = undefined;
    placements[0] = placement;
    var depth: usize = 0;
    var at = first;
    for (records[first..], first..) |record, index| {
        const i: u32 = @intCast(index);
        if (record.isContour()) {
            if (i > at) try self.items.append(gpa, .{ .segment = self.segment, .first = at, .len = i - at, .placement = placements[depth] });
            at = i + 1;
            if (isEnd(record)) {
                depth -= 1;
                continue;
            }
            const outer = placements[depth];
            depth += 1;
            placements[depth] = @intCast(scene.placements.items.len);
            try scene.curves.ensureUnusedCapacity(gpa, 1);
            try scene.placements.append(gpa, scene.placements.items[outer]);
            try scene.placement_curves.append(gpa, scenes.appendCurve(scene, self.segment, record, .{}, scene.placement_curves.items[outer]));
            continue;
        }
        const mark = record.groupOf() orelse continue;
        if (mark.part == .open) {
            const outer = placements[depth];
            depth += 1;
            placements[depth] = outer;
            const reach = scene.effects.items[self.segment].groups.items[mark.index].reach;
            if (!(reach > 0)) continue;
            try self.items.append(gpa, .{ .segment = self.segment, .first = at, .len = i + 1 - at, .placement = outer });
            at = i + 1;
            var inner = scene.placements.items[outer];
            inner.clip = filter_reach.grown(inner.clip, reach);
            placements[depth] = @intCast(scene.placements.items.len);
            try scene.placements.append(gpa, inner);
            if (scene.extras.curves) try scene.placement_curves.append(gpa, scenes.Curve.none);
            continue;
        }
        if (placements[depth] != placements[depth - 1]) {
            if (i > at) try self.items.append(gpa, .{ .segment = self.segment, .first = at, .len = i - at, .placement = placements[depth] });
            at = i;
            placements[depth] = placements[depth - 1];
        }
        if (mark.part == .close) depth -= 1;
    }
    const end: u32 = @intCast(records.len);
    if (end > at) try self.items.append(gpa, .{ .segment = self.segment, .first = at, .len = end - at, .placement = placement });
}

/// Hands `visitor` the runs of records of part `index`, as
/// `scene.emitContext` hands those of a whole context.
pub fn emitPart(scene: *const Scene, gpa: Allocator, half_planes: *std.ArrayList(space.HalfPlane), index: u32, offset: Point, visitor: anytype) Allocator.Error!void {
    if (index >= scene.inserted.plane_groups.parts.items.len) return;
    const part = scene.inserted.plane_groups.parts.items[index];
    var within: Within(@TypeOf(visitor)) = .{ .scene = scene, .visitor = visitor, .marks = part.marks };
    try scenes.emitPlanes(scene, gpa, half_planes, part.segment, part.context, offset, &within);
}

fn clear(self: *PlaneGroups, scene: *Scene, gpa: Allocator) void {
    scene.extras.group_copies = false;
    self.parts.clearRetainingCapacity();
    var arena = self.arena.promote(gpa);
    _ = arena.reset(.retain_capacity);
    self.arena = arena.state;
    if (self.segment == none) return;
    scene.segments.items[self.segment].records.clearRetainingCapacity();
    if (self.segment < scene.contours.items.len) scene.contours.items[self.segment].clearRetainingCapacity();
    scene.effects.items[self.segment].groups.clearRetainingCapacity();
    scene.spatial.items[self.segment].contexts.clearRetainingCapacity();
}

fn recordsLen(self: *const PlaneGroups, scene: *const Scene) u32 {
    return if (self.segment == none) 0 else @intCast(scene.segments.items[self.segment].records.items.len);
}

/// Writes the marks and the parts of context `context` of the view whose
/// segment is `segment`, and returns whether it holds a group or a contour.
fn addContext(self: *PlaneGroups, scene: *Scene, gpa: Allocator, segment: u32, context: u32) Allocator.Error!bool {
    if (!reachesMark(scene, scene.spatial.items[segment].segment)) return false;
    if (self.segment == none) try self.addSegment(scene, gpa);
    var arena = self.arena.promote(gpa);
    defer self.arena = arena.state;
    var splitter: Splitter = .{
        .spread = self,
        .scene = scene,
        .gpa = gpa,
        .arena = arena.allocator(),
        .part = .{ .segment = segment, .context = context, .marks = 0 },
        .box = scene.spatial.items[segment].contexts.items[context].box,
    };
    try scenes.emitPlanes(scene, gpa, &self.half_planes, segment, context, .{}, &splitter);
    if (splitter.failure) |failure| return failure;
    if (splitter.part.marks == 0) return false;
    try splitter.endPart();
    return true;
}

fn addSegment(self: *PlaneGroups, scene: *Scene, gpa: Allocator) Allocator.Error!void {
    const segment: u32 = @intCast(scene.segments.items.len);
    try scene.segments.ensureUnusedCapacity(gpa, 1);
    try scene.drawn.ensureUnusedCapacity(gpa, 1);
    if (scene.spatial.items.len <= segment) try scene.spatial.appendNTimes(gpa, .{}, segment + 1 - scene.spatial.items.len);
    if (scene.effects.items.len <= segment) try scene.effects.appendNTimes(gpa, .{}, segment + 1 - scene.effects.items.len);
    scene.segments.appendAssumeCapacity(.{});
    // `drawn` keeps one for each segment, as the window keeps it.
    if (scene.drawn.items.len + 1 == scene.segments.items.len) scene.drawn.appendAssumeCapacity(.{});
    self.segment = segment;
}

/// Whether the records of segment `segment` hold effect groups.
pub fn hasGroups(scene: *const Scene, segment: u32) bool {
    return segment < scene.effects.items.len and scene.effects.items[segment].groups.items.len != 0;
}

/// Whether the records of segment `segment` hold effect groups or runs that
/// a contour cuts.
pub fn hasMarks(scene: *const Scene, segment: u32) bool {
    return hasGroups(scene, segment) or (segment < scene.contours.items.len and scene.contours.items[segment].shapes.items.len != 0);
}

/// Whether segment `segment` has marks, or a view mounted in it or in its
/// planes does.
fn reachesMark(scene: *const Scene, segment: u32) bool {
    if (hasMarks(scene, segment)) return true;
    if (segment < scene.spatial.items.len and scene.spatial.items[segment].contexts.items.len != 0 and reachesMark(scene, scene.spatial.items[segment].segment)) return true;
    for (scene.segments.items[segment].children.items) |child| {
        if (reachesMark(scene, child.segment)) return true;
    }
    return false;
}

/// The record that ends what the innermost contour cuts.
const end_record: Record = .contour(.{}, none, 0, false);

fn isEnd(record: Record) bool {
    return std.meta.eql(record, end_record);
}

/// The records of a plane item, cut at each mark among them.
const Cuts = struct {
    records: []const Record,
    /// Whether the item's segment has groups, whose marks to look for.
    has_marks: bool,
    at: u32 = 0,
    is_done: bool = false,

    /// The records from `first` on up to a mark, or up to the item's end.
    const Cut = struct { first: u32, len: u32, mark: ?Record };

    fn init(scene: *const Scene, item: scenes.PlaneItem) Cuts {
        return .{ .records = scene.segments.items[item.segment].records.items[item.first..][0..item.len], .has_marks = hasGroups(scene, item.segment) };
    }

    fn next(cuts: *Cuts) ?Cut {
        if (cuts.is_done) return null;
        const first = cuts.at;
        if (cuts.has_marks) for (cuts.records[first..], first..) |record, i| {
            if (record.groupOf() == null) continue;
            cuts.at = @intCast(i + 1);
            return .{ .first = first, .len = cuts.at - 1 - first, .mark = record };
        };
        cuts.is_done = true;
        return .{ .first = first, .len = @intCast(cuts.records.len - first), .mark = null };
    }
};

/// Passes on to `visitor` the records after the first `marks` marks and
/// before the next one.
fn Within(comptime Visitor: type) type {
    return struct {
        scene: *const Scene,
        visitor: Visitor,
        marks: u32,
        passed: u32 = 0,

        pub fn drawItem(within: *@This(), item: scenes.PlaneItem) void {
            if (within.passed > within.marks) return;
            var cuts: Cuts = .init(within.scene, item);
            while (cuts.next()) |cut| {
                if (within.passed == within.marks and cut.len != 0) {
                    var part = item;
                    part.first += cut.first;
                    part.len = cut.len;
                    within.visitor.drawItem(part);
                }
                within.passed += @intFromBool(cut.mark != null);
            }
        }

        pub fn openCut(within: *@This(), _: u32, _: u32, _: space.Mat4) void {
            within.passed += 1;
        }

        pub fn closeCut(within: *@This()) void {
            within.passed += 1;
        }
    };
}

/// Writes the marks a context hands out, and a record for each part between
/// them that draws anything. `drawItem` returns nothing, so the first
/// allocation that fails waits in `failure`.
const Splitter = struct {
    spread: *PlaneGroups,
    scene: *Scene,
    gpa: Allocator,
    arena: Allocator,
    /// The part under way, and a rectangle that holds what the context
    /// draws.
    part: Part,
    box: Rect,
    /// A hash of what the part draws, by which a renderer finds that a
    /// group's texture is the same as in the last frame, and whether the
    /// part draws nothing yet.
    hasher: std.hash.Wyhash = .init(0),
    is_empty: bool = true,
    /// The groups open, innermost last, and how many deeper ones are.
    open: [max_depth]Open = undefined,
    depth: u32 = 0,
    passed: u32 = 0,
    /// How many contours are open.
    cuts: u32 = 0,
    failure: ?Allocator.Error = null,

    /// A group of the spread segment whose close has not come.
    const Open = struct {
        /// Its index, and its open record's.
        group: u32,
        record: u32,
        /// The map its element's records draw through, in whose coordinates
        /// paint measured what they draw.
        matrix: space.Mat4,
        /// How far past what it filters its filter draws.
        reach: f32,
    };

    pub fn drawItem(splitter: *Splitter, item: scenes.PlaneItem) void {
        if (splitter.failure != null) return;
        splitter.add(item) catch |err| {
            splitter.failure = err;
        };
    }

    fn add(splitter: *Splitter, item: scenes.PlaneItem) Allocator.Error!void {
        var cuts: Cuts = .init(splitter.scene, item);
        while (cuts.next()) |cut| {
            if (cut.len != 0) {
                splitter.is_empty = false;
                splitter.hashItem(item, cut);
                splitter.growGroups(item, cut);
            }
            const mark = cut.mark orelse break;
            try splitter.endPart();
            splitter.part.marks += 1;
            try splitter.addMark(item, mark);
        }
    }

    pub fn openCut(splitter: *Splitter, segment: u32, record: u32, matrix: space.Mat4) void {
        if (splitter.failure != null) return;
        splitter.addCut(segment, splitter.scene.segments.items[segment].records.items[record], matrix) catch |err| {
            splitter.failure = err;
        };
    }

    /// Writes the record of what `given`, a contour of segment `segment`,
    /// is on the screen, where `matrix` takes it.
    fn addCut(splitter: *Splitter, segment: u32, given: Record, matrix: space.Mat4) Allocator.Error!void {
        const scene = splitter.scene;
        const gpa = splitter.gpa;
        try splitter.endPart();
        splitter.part.marks += 1;
        splitter.cuts += 1;
        if (splitter.cuts > max_depth) return;
        const curve: scenes.Curve = .ofContour(segment, given, .{}, scenes.Curve.none);
        const own = splitter.spread.segment;
        if (scene.contours.items.len <= own) try scene.contours.appendNTimes(gpa, .{}, own + 1 - scene.contours.items.len);
        const traces = &scene.contours.items[segment];
        var shape = traces.shapes.items[curve.edge];
        shape.rect = given.rect;
        const map: Map = .init(matrix, scene.scale);
        const is_outside = curve.is_outside != 0;
        try scene.segments.items[own].records.append(gpa, try scene.contours.items[own].add(gpa, if (map.shift()) |by|
            try shape.moved(gpa, traces.points.items, &scene.contours.items[own].points, .{ .x = given.rect.x + by.x, .y = given.rect.y + by.y })
        else
            try shape.through(gpa, traces.points.items, &scene.contours.items[own].points, map.logical(), Lengths.at(map, given.rect).across, scene.scale, is_outside), is_outside));
    }

    pub fn closeCut(splitter: *Splitter) void {
        if (splitter.failure != null) return;
        splitter.endCut() catch |err| {
            splitter.failure = err;
        };
    }

    fn endCut(splitter: *Splitter) Allocator.Error!void {
        try splitter.endPart();
        splitter.part.marks += 1;
        splitter.cuts -= 1;
        if (splitter.cuts >= max_depth) return;
        try splitter.scene.segments.items[splitter.spread.segment].records.append(splitter.gpa, end_record);
    }

    fn hashItem(splitter: *Splitter, item: scenes.PlaneItem, cut: Cuts.Cut) void {
        const hasher = &splitter.hasher;
        hasher.update(std.mem.asBytes(&[_]u32{ item.segment, splitter.scene.segments.items[item.segment].generation, item.first + cut.first, cut.len }));
        hasher.update(std.mem.asBytes(&item.matrix));
        hasher.update(std.mem.asBytes(&item.opacity));
        hasher.update(std.mem.asBytes(&item.letter_shift));
        hasher.update(std.mem.sliceAsBytes(item.half_planes));
    }

    /// Grows the open groups around the records of `cut` that another map
    /// than the group's draws, such as those of an element that a transform
    /// moves inside it.
    fn growGroups(splitter: *Splitter, item: scenes.PlaneItem, cut: Cuts.Cut) void {
        if (splitter.depth == 0 or std.meta.eql(splitter.open[splitter.depth - 1].matrix, item.matrix)) return;
        var inside: ?Rect = null;
        for (splitter.scene.segments.items[item.segment].records.items[item.first + cut.first ..][0..cut.len]) |record| {
            const rect = scenes.drawnRect(record);
            inside = if (inside) |so_far| scenes.hull(so_far, rect) else rect;
        }
        var drawn = Map.init(item.matrix, splitter.scene.scale).boundsWithin(inside.?, item.half_planes);
        if (!(drawn.w > 0 and drawn.h > 0)) return;
        const segment = splitter.spread.segment;
        var i = splitter.depth;
        while (i > 0) {
            i -= 1;
            const around = splitter.open[i];
            if (splitter.scene.effects.items[segment].groups.items[around.group].isBounded()) return;
            drawn = .{ .x = drawn.x - around.reach, .y = drawn.y - around.reach, .w = drawn.w + 2 * around.reach, .h = drawn.h + 2 * around.reach };
            const rect = &splitter.scene.segments.items[segment].records.items[around.record].rect;
            rect.* = scenes.hull(rect.*, drawn);
            const source = &splitter.scene.effects.items[segment].groups.items[around.group].source;
            source.* = scenes.hull(source.*, drawn);
        }
    }

    fn endPart(splitter: *Splitter) Allocator.Error!void {
        const is_empty = splitter.is_empty;
        const stamp: u32 = @truncate(splitter.hasher.final());
        splitter.hasher = .init(0);
        splitter.is_empty = true;
        if (is_empty) return;
        const self = splitter.spread;
        const index: u32 = @intCast(self.parts.items.len);
        const records = &splitter.scene.segments.items[self.segment].records;
        try self.parts.append(splitter.gpa, splitter.part);
        try splitter.scene.spatial.items[self.segment].contexts.append(splitter.gpa, .{ .root = 0, .record = @intCast(records.items.len), .box = splitter.box, .stamp = stamp });
        try records.append(splitter.gpa, .context(index, splitter.box, stamp));
    }

    /// Writes `mark`, a mark of a group of the segment `item` draws, as one
    /// of the spread segment, with the group measured on screen.
    fn addMark(splitter: *Splitter, item: scenes.PlaneItem, mark: Record) Allocator.Error!void {
        const named = mark.groupOf().?;
        const segment = splitter.spread.segment;
        const records = &splitter.scene.segments.items[segment].records;
        if (named.part == .open) {
            if (splitter.depth == max_depth or splitter.passed != 0) {
                splitter.passed += 1;
                return;
            }
            const placed = &splitter.scene.effects.items[segment].groups;
            const map: Map = .init(item.matrix, splitter.scene.scale);
            const index: u32 = @intCast(placed.items.len);
            try placed.append(splitter.gpa, try map.group(splitter.arena, splitter.scene.effects.items[item.segment].groups.items[named.index], splitter.scene.filters));
            placed.items[index].backdrop_alpha *= item.opacity;
            placed.items[index].reach = Filter.reachOf(placed.items[index].filter, splitter.scene.filters);
            splitter.open[splitter.depth] = .{
                .group = index,
                .record = @intCast(records.items.len),
                .matrix = item.matrix,
                .reach = placed.items[index].reach,
            };
            try records.append(splitter.gpa, .group(index, map.bounds(mark.rect), .open));
            splitter.depth += 1;
            return;
        }
        if (splitter.passed != 0) {
            splitter.passed -= @intFromBool(named.part == .close);
            return;
        }
        if (splitter.depth == 0) return;
        const index = splitter.open[splitter.depth - 1].group;
        const box = splitter.scene.effects.items[segment].groups.items[index].box;
        try records.append(splitter.gpa, switch (named.part) {
            .open => unreachable,
            .mask => .maskLayer(index, box, named.mask),
            .close => .group(index, box, .close),
        });
        splitter.depth -= @intFromBool(named.part == .close);
    }
};

/// The map from the coordinates of a plane's records to those of the view
/// around it, in logical pixels.
pub const Map = struct {
    /// Gives a point in device pixels.
    points: space.Homography,
    scale: f32,

    pub fn init(matrix: space.Mat4, scale: f32) Map {
        return .{ .points = .of(matrix), .scale = scale };
    }

    /// How far the map moves a point when it does nothing more, or null.
    pub fn shift(map: Map) ?Point {
        const h = map.points.h;
        const s = map.scale;
        if (h[0][0] != s or h[1][1] != s or h[0][1] != 0 or h[1][0] != 0) return null;
        if (h[2][0] != 0 or h[2][1] != 0 or h[2][2] != 1) return null;
        return .{ .x = h[0][2] / s, .y = h[1][2] / s };
    }

    /// `group` as it shows: its box, the shapes that cut it and the lengths
    /// of its filters, with a blur as wide in every direction as the map's
    /// scale makes it in the middle of the box.
    fn group(map: Map, arena: Allocator, given: scenes.Group, elements: []const style.paint.FilterElement) Allocator.Error!scenes.Group {
        var placed = given;
        placed.picture = null;
        // What the views inside it draw stands among its records.
        placed.first_child = 0;
        placed.end_child = 0;
        if (map.shift()) |by| {
            placed.box.x += by.x;
            placed.box.y += by.y;
            if (given.clip_path) |figure| placed.clip_path = figure.placed(by, 1);
            placed.source.x += by.x;
            placed.source.y += by.y;
            return placed;
        }
        placed.box = map.bounds(given.box);
        placed.source = map.bounds(given.source);
        const lengths: Lengths = .at(map, given.box);
        placed.filter = try lengths.filters(arena, given.filter, elements);
        placed.backdrop_filter = try lengths.filters(arena, given.backdrop_filter, elements);
        const most = lengths.across * map.scale;
        if (given.clip_path) |*figure| placed.clip_path = try map.outline(arena, figure, most);
        if (given.backdrop_filter.len != 0) {
            const made = try arena.create(Figure);
            made.* = try map.outline(arena, &.{ .box = .{ .corners = .init(given.box, .{}, given.radii) } }, most);
            placed.backdrop_path = made;
        }
        return placed;
    }

    /// Whether it moves every place of the plane alike, with no perspective.
    fn isAffine(map: Map) bool {
        return map.points.h[2][0] == 0 and map.points.h[2][1] == 0;
    }

    /// The map that gives a point in logical pixels.
    fn logical(map: Map) space.Homography {
        const s = map.scale;
        const h = map.points.h;
        return .{ .h = .{ .{ h[0][0] / s, h[0][1] / s, h[0][2] / s }, .{ h[1][0] / s, h[1][1] / s, h[1][2] / s }, h[2] } };
    }

    /// Takes a place in the window, in logical pixels, to the one whose
    /// point of the plane is `offset` before the point it shows.
    fn moved(map: Map, offset: Point) space.Homography {
        const points = map.logical();
        const back: space.Homography = .{ .h = .{ .{ 1, 0, -offset.x }, .{ 0, 1, -offset.y }, .{ 0, 0, 1 } } };
        return points.times(back).times(points.inverse());
    }

    /// A rectangle that holds what the map makes of `rect`.
    pub fn bounds(map: Map, rect: Rect) Rect {
        if (map.shift()) |by| return .{ .x = rect.x + by.x, .y = rect.y + by.y, .w = rect.w, .h = rect.h };
        return map.boundsOf(&cornersOf(rect));
    }

    /// `bounds` for the part of `rect` inside every one of `half_planes`, as
    /// far as there is room for its corners.
    fn boundsWithin(map: Map, rect: Rect, half_planes: []const space.HalfPlane) Rect {
        var buffers: [2][32]Point = undefined;
        buffers[0][0..4].* = cornersOf(rect);
        var points: []const Point = buffers[0][0..4];
        for (half_planes, 1..) |half, i| {
            if (points.len + 1 > buffers[0].len) break;
            points = cut(points, half, &buffers[i % 2]);
        }
        return map.boundsOf(points);
    }

    /// The part of the convex polygon `points` inside `half`, in `into`.
    fn cut(points: []const Point, half: space.HalfPlane, into: *[32]Point) []const Point {
        var len: usize = 0;
        for (points, 0..) |a, i| {
            const b = points[(i + 1) % points.len];
            const from = half.a * a.x + half.b * a.y + half.c;
            const to = half.a * b.x + half.b * b.y + half.c;
            if (from >= 0) {
                into[len] = a;
                len += 1;
            }
            if ((from >= 0) == (to >= 0) or len == into.len) continue;
            const t = from / (from - to);
            into[len] = .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
            len += 1;
        }
        return into[0..len];
    }

    fn cornersOf(rect: Rect) [4]Point {
        return .{ .{ .x = rect.x, .y = rect.y }, .{ .x = rect.x + rect.w, .y = rect.y }, .{ .x = rect.x + rect.w, .y = rect.y + rect.h }, .{ .x = rect.x, .y = rect.y + rect.h } };
    }

    fn boundsOf(map: Map, corners: []const Point) Rect {
        var low: @Vector(2, f32) = @splat(std.math.inf(f32));
        var high: @Vector(2, f32) = @splat(-std.math.inf(f32));
        var it: Projection = .{ .map = map, .points = corners };
        while (it.next()) |point| {
            low = @min(low, @Vector(2, f32){ point.x, point.y });
            high = @max(high, @Vector(2, f32){ point.x, point.y });
        }
        if (!(high[0] > low[0] and high[1] > low[1])) return .{};
        return .{ .x = low[0], .y = low[1], .w = high[0] - low[0], .h = high[1] - low[1] };
    }

    /// The lines that the map makes of the outline of `figure`, short enough
    /// where a pixel is `across` of the plane's.
    fn outline(map: Map, arena: Allocator, figure: *const Figure, across: f32) Allocator.Error!Figure {
        var commands: std.ArrayList(Shape.Command) = .empty;
        var contours: Contours = .{ .figure = figure, .walk = figure.lines(.closed, 0.05 / @max(across, 0.01)) };
        var traced: std.ArrayList(Point) = .empty;
        while (try contours.next(&traced, arena, across)) {
            const first = commands.items.len;
            var it: Projection = .{ .map = map, .points = traced.items };
            while (it.next()) |point| {
                const to: style.paint.Position = .{ .x = .pixels(point.x), .y = .pixels(point.y) };
                try commands.append(arena, if (commands.items.len == first) .{ .move = to } else .{ .line = to });
            }
            if (commands.items.len != first) try commands.append(arena, .close);
        }
        return .{ .path = .{ .shape = .{ .commands = commands.items, .rule = figure.rule() }, .on = .{ .origin = .{}, .size = .{} } } };
    }
};

/// The points of a polygon after a map, in logical pixels, with what lies
/// behind the viewer cut away.
const Projection = struct {
    map: Map,
    points: []const Point,
    at: usize = 0,
    /// The crossing of the viewer's plane that comes before the next point.
    crossing: ?Point = null,

    fn next(it: *Projection) ?Point {
        if (it.crossing) |point| {
            it.crossing = null;
            return point;
        }
        const near = space.Bsp.near_w;
        while (it.at < it.points.len) {
            const a = it.placed(it.at);
            const b = it.placed((it.at + 1) % it.points.len);
            it.at += 1;
            if ((a[2] > near) != (b[2] > near)) {
                const t = (near - a[2]) / (b[2] - a[2]);
                it.crossing = it.flat(.{ a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, near });
            }
            if (a[2] > near) return it.flat(a);
            if (it.crossing) |point| {
                it.crossing = null;
                return point;
            }
        }
        return null;
    }

    fn placed(it: *const Projection, i: usize) [3]f32 {
        return it.map.points.apply(it.points[i].x, it.points[i].y);
    }

    fn flat(it: *const Projection, point: [3]f32) Point {
        return .{ .x = point[0] / point[2] / it.map.scale, .y = point[1] / point[2] / it.map.scale };
    }
};

/// How a map changes the lengths near the middle of a box.
const Lengths = struct {
    /// How far a step of one across and of one down the plane goes.
    x: Point,
    y: Point,
    /// The square root of how much larger the map makes an area.
    across: f32,
    map: Map,

    fn at(map: Map, box: Rect) Lengths {
        const h = map.points.h;
        const p = map.points.apply(box.x + box.w / 2, box.y + box.h / 2);
        const w = 1 / (p[2] * map.scale);
        const x: Point = .{ .x = (h[0][0] - p[0] / p[2] * h[2][0]) * w, .y = (h[1][0] - p[1] / p[2] * h[2][0]) * w };
        const y: Point = .{ .x = (h[0][1] - p[0] / p[2] * h[2][1]) * w, .y = (h[1][1] - p[1] / p[2] * h[2][1]) * w };
        return .{ .x = x, .y = y, .across = @sqrt(@abs(x.x * y.y - x.y * y.x)), .map = map };
    }

    /// `filters` with their lengths changed, and with the primitives of each
    /// element that a `url` names in its place.
    fn filters(lengths: Lengths, arena: Allocator, given: []const Filter, elements: []const style.paint.FilterElement) Allocator.Error![]const Filter {
        // A list that names an element the window lacks draws no filter,
        // filter-effects-1 §FilterProperty.
        if (given.len == 0 or !Filter.resolves(given, elements)) return given;
        var changed: std.ArrayList(Filter) = .empty;
        for (given) |filter| switch (filter) {
            .url => |id| for (style.paint.FilterElement.find(elements, id).?.primitives) |primitive| {
                if (primitive != .url) try changed.append(arena, try lengths.filterOf(arena, primitive));
            },
            else => try changed.append(arena, try lengths.filterOf(arena, filter)),
        };
        return changed.items;
    }

    fn filterOf(lengths: Lengths, arena: Allocator, given: Filter) Allocator.Error!Filter {
        return switch (given) {
            .blur => |deviation| .{ .blur = deviation * lengths.across },
            .drop_shadow => |cast| .{ .drop_shadow = .{
                .offset = .{ .x = cast.offset.x * lengths.x.x + cast.offset.y * lengths.y.x, .y = cast.offset.x * lengths.x.y + cast.offset.y * lengths.y.y },
                .blur = cast.blur * lengths.across,
                .color = cast.color,
                .bend = if (lengths.map.isAffine()) null else bend: {
                    const made = try arena.create(space.Homography);
                    made.* = lengths.map.moved(cast.offset);
                    break :bend made;
                },
            } },
            else => given,
        };
    }
};

/// The contours of a figure, each as the points of a polygon.
const Contours = struct {
    figure: *const Figure,
    walk: style.shape.Lines,
    /// The first line of the next contour.
    pending: ?[2]Point = null,
    is_done: bool = false,

    /// Fills `points` with the next contour, where each length is `across`
    /// device pixels long, or says that there is none.
    fn next(contours: *Contours, points: *std.ArrayList(Point), arena: Allocator, across: f32) Allocator.Error!bool {
        points.clearRetainingCapacity();
        if (contours.is_done) return false;
        switch (contours.figure.*) {
            .box => |*box| if (contours.figure.plain() != null) {
                contours.is_done = true;
                try traceBox(points, arena, &box.corners, across);
                return points.items.len != 0;
            },
            .oval => |oval| {
                contours.is_done = true;
                for (0..4) |quarter| try appendArc(points, arena, oval.center, .{ oval.radii.w, oval.radii.h }, @floatFromInt(quarter), across);
                return true;
            },
            .polygon, .path, .calculated_polygon, .calculated_path => {},
        }
        var line = contours.pending orelse contours.walk.next() orelse return false;
        while (true) {
            try points.append(arena, line[0]);
            const following = contours.walk.next() orelse {
                contours.is_done = true;
                break;
            };
            contours.pending = following;
            if (!std.meta.eql(following[0], line[1])) break;
            line = following;
        }
        return true;
    }
};

/// Appends the edge of a box whose corners are round, clockwise from its
/// top left corner.
fn traceBox(points: *std.ArrayList(Point), arena: Allocator, corners: *const contour.Corners, across: f32) Allocator.Error!void {
    const box = corners.rect;
    if (!(box.w > 0 and box.h > 0)) return;
    const radii = corners.plain().?;
    for ([4]f32{ radii.top_left, radii.top_right, radii.bottom_right, radii.bottom_left }, 0..) |r, corner| {
        const center: Point = .{
            .x = if (contour.isLeft(corner)) box.x + r else box.x + box.w - r,
            .y = if (contour.isTop(corner)) box.y + r else box.y + box.h - r,
        };
        try appendArc(points, arena, center, .{ r, r }, @floatFromInt((corner + 2) % 4), across);
    }
}

/// Appends a quarter of an ellipse, clockwise from `quarter` right angles
/// past its right end, with sides that leave the curve by a fortieth of a
/// device pixel at most, on either side of it.
fn appendArc(points: *std.ArrayList(Point), arena: Allocator, center: Point, radii: [2]f32, quarter: f32, across: f32) Allocator.Error!void {
    const reach = @max(radii[0], radii[1]) * across;
    if (!(reach > 0)) return points.append(arena, center);
    const right_angle = std.math.pi / 2.0;
    const widest = 2 * std.math.acos(1 - 0.05 / @max(reach, 1));
    const sides: usize = @ceil(std.math.clamp(right_angle / widest, 2, 40));
    const step = right_angle / @as(f32, @floatFromInt(sides));
    for (0..sides + 1) |i| {
        // A point between the ends stands as far outside the curve as the
        // middle of a side is inside it.
        const out: f32 = if (i == 0 or i == sides) 1 else 2 / (1 + @cos(step / 2));
        const angle = quarter * right_angle + @as(f32, @floatFromInt(i)) * step;
        try points.append(arena, .{ .x = center.x + @cos(angle) * radii[0] * out, .y = center.y + @sin(angle) * radii[1] * out });
    }
}

test Projection {
    const map: Map = .init(space.Mat4.scaling(.{ .x = 2, .y = 2, .z = 2 }).times(.translation(.{ .x = 10, .y = 0, .z = 0 })), 2);
    try std.testing.expectEqual(Point{ .x = 10, .y = 0 }, map.shift().?);
    // Seen from 100 pixels away and turned by 80 degrees, the far half of a
    // wide box lies behind the viewer, and what is left has bounds.
    const turned: Map = .init(space.Mat4.perspective(100).times(.rotationY(80 * std.math.pi / 180.0)), 1);
    const bounds = turned.bounds(.{ .x = -400, .y = -10, .w = 800, .h = 20 });
    try std.testing.expect(bounds.w > 0 and bounds.h > 0 and std.math.isFinite(bounds.w));
}

test Contours {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var points: std.ArrayList(Point) = .empty;
    const circle: Figure = .of(.{ .circle = .{} }, .{ .x = 10, .y = 20, .w = 100, .h = 60 });
    var one: Contours = .{ .figure = &circle, .walk = circle.lines(.closed, 0.05) };
    try std.testing.expect(try one.next(&points, arena.allocator(), 1));
    for (points.items) |point| try std.testing.expectApproxEqAbs(30, std.math.hypot(point.x - 60, point.y - 50), 0.03);
    const box: Figure = .of(.{ .inset = .{} }, .{ .w = 100, .h = 60 });
    one = .{ .figure = &box, .walk = box.lines(.closed, 0.05) };
    try std.testing.expect(try one.next(&points, arena.allocator(), 1));
    try std.testing.expectEqualSlices(Point, &.{ .{}, .{ .x = 100 }, .{ .x = 100, .y = 60 }, .{ .y = 60 } }, points.items);
    try std.testing.expect(!try one.next(&points, arena.allocator(), 1));
    // Two contours of a path stay two, each closed.
    const pair = [_]Shape.Command{
        .{ .move = .{ .x = .{}, .y = .{} } },               .{ .line = .{ .x = .pixels(9), .y = .{} } },
        .{ .line = .{ .x = .pixels(9), .y = .pixels(9) } }, .{ .move = .{ .x = .pixels(20), .y = .{} } },
        .{ .line = .{ .x = .pixels(29), .y = .{} } },       .{ .line = .{ .x = .pixels(29), .y = .pixels(9) } },
        .close,
    };
    const both: Figure = .of(.{ .path = .{ .commands = &pair } }, .{});
    one = .{ .figure = &both, .walk = both.lines(.closed, 0.05) };
    for ([_]f32{ 0, 20 }) |x| {
        try std.testing.expect(try one.next(&points, arena.allocator(), 1));
        try std.testing.expectEqualSlices(Point, &.{ .{ .x = x }, .{ .x = x + 9 }, .{ .x = x + 9, .y = 9 } }, points.items);
    }
    try std.testing.expect(!try one.next(&points, arena.allocator(), 1));
}
