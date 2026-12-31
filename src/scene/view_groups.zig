//! The effect groups around mounted views. A view paints after the elements
//! around it, so what it draws past its slot goes into the rectangle of a
//! group here, once every view has painted.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const filter_reach = @import("filter_reach.zig");
const scenes = @import("../scene.zig");
const style = @import("../style.zig");
const Plane = scenes.Plane;
const Rect = geometry.Rect;
const Scene = scenes.Scene;

/// Where a view may draw with every effect group around it as large as it is.
pub const Reach = struct {
    /// The bounds of the view when `hold` last measured the groups.
    bounds: Rect,
    /// The edges of what the element of the innermost group around the view
    /// covers, in the pixels of the view, or no numbers where the view drew
    /// past it.
    room: Edges,

    const unknown: Reach = .{ .bounds = .{ .x = std.math.nan(f32) }, .room = @splat(std.math.nan(f32)) };
    /// That of a view in no group, or whose slot a clip in the group cuts.
    const free: Reach = .{ .bounds = .{}, .room = @splat(-std.math.inf(f32)) };

    /// That of a view which draws in `bounds`, in a group whose element covers
    /// `room`.
    fn in(bounds: Rect, room: Rect) Reach {
        const edges = edgesOf(room);
        return .{ .bounds = bounds, .room = if (isWithin(edgesOf(bounds), edges)) edges else unknown.room };
    }

    fn holds(reach: *const Reach, bounds: Rect) bool {
        return isWithin(edgesOf(bounds), reach.room) or std.meta.eql(bounds, reach.bounds);
    }
};

/// Where the clip paths and the masks around a view cut it, as a hash, or 0
/// for a view that none cuts.
pub const Cut = struct {
    /// When `hold` last ran.
    last: u32 = 0,
    now: u32 = 0,
};

/// The left and the top edge of a rectangle, and the negated right and bottom
/// one, so that each is larger the further in it is.
const Edges = @Vector(4, f32);

fn edgesOf(rect: Rect) Edges {
    return .{ rect.x, rect.y, -(rect.x + rect.w), -(rect.y + rect.h) };
}

/// Whether nothing inside `edges` leaves `room`.
fn isWithin(edges: Edges, room: Edges) bool {
    return @reduce(.And, edges >= room);
}

/// Notes that the views of `rows` were painted, whose segments `segments` gives
/// by their rows, and asks for `hold` where one may change the size of a group.
pub noinline fn notePaints(scene: *Scene, gpa: Allocator, rows: []const u32, segments: []const u32) Allocator.Error!void {
    const reaches = &scene.reaches;
    const missing = scene.segments.items.len - reaches.items.len;
    if (missing != 0) {
        try scene.view_cuts.appendNTimes(gpa, .{}, scene.segments.items.len - scene.view_cuts.items.len);
        try reaches.appendNTimes(gpa, .unknown, missing);
    }
    if (scene.extras.view_groups) return;
    for (rows) |row| {
        const index = segments[row];
        if (reaches.items[index].holds(scene.segments.items[index].bounds) and !holdsViews(scene, index)) continue;
        scene.extras.view_groups = true;
        return;
    }
}

/// Whether views may stand in the view of segment `index`, which its paint may
/// have moved.
fn holdsViews(scene: *const Scene, index: u32) bool {
    if (scene.segments.items[index].children.items.len != 0) return true;
    if (index < scene.lifted.items.len and scene.lifted.items[index].segments.items.len != 0) return true;
    if (index >= scene.spatial.items.len) return false;
    const spatial = &scene.spatial.items[index];
    return spatial.gpa != null and scene.segments.items[spatial.segment].children.items.len != 0;
}

/// Has each effect group of `scene` hold what the views inside it draw. Call it
/// after every paint and before `compose` reads the bounds of a view.
pub noinline fn hold(scene: *Scene) void {
    scene.extras.view_groups = false;
    @memset(scene.reaches.items, .free);
    for (scene.view_cuts.items) |*cut| cut.now = 0;
    for (scene.effects.items, 0..) |*effects, index| {
        if (effects.groups.items.len == 0) continue;
        if (scene.segments.items[index].planes_of != Plane.none) continue;
        holdIn(scene, @intCast(index));
        if (scene.has_damage) noteCuts(scene, @intCast(index));
    }
    if (scene.has_damage) damageCut(scene);
}

/// The effect groups that segment `index` records. A paint that met no decor
/// leaves those of the paint before it, which no record names.
fn groupsOf(scene: *const Scene, index: u32) []scenes.Group {
    if (index >= scene.effects.items.len) return &.{};
    const groups = scene.effects.items[index].groups.items;
    const records = scene.segments.items[index].records.items;
    for (groups, 0..) |*group, i| {
        if (group.first_child == group.end_child) continue;
        if (group.opened >= records.len) return &.{};
        const mark = records[group.opened].groupOf() orelse return &.{};
        return if (mark.index == i) groups else &.{};
    }
    return groups;
}

/// `hold` for the groups of segment `index`, the inner ones first.
fn holdIn(scene: *Scene, index: u32) void {
    const segment = &scene.segments.items[index];
    const groups = groupsOf(scene, index);
    var is_changed = false;
    var i = groups.len;
    while (i > 0) {
        i -= 1;
        const group = &groups[i];
        if (group.first_child == group.end_child) continue;
        const inside = insideOf(scene, index, groups, i);
        var bounds = filter_reach.grown(inside, style.Filter.reachOf(group.filter, scene.filters));
        if (group.limit) |limit| bounds = scenes.intersect(bounds, limit);
        if (std.meta.eql(@as(?Rect, bounds), group.bounds)) continue;
        group.source = filter_reach.grown(inside, style.Filter.innerReachOf(group.filter, scene.filters));
        group.bounds = bounds;
        // A 3D context in the group adds to its rectangle as well.
        const opened = &segment.records.items[group.opened];
        const has_contexts = index < scene.spatial.items.len and scene.spatial.items[index].gpa != null;
        opened.rect = if (has_contexts) scenes.hull(opened.rect, bounds) else bounds;
        segment.bounds = scenes.hull(segment.bounds, bounds);
        is_changed = true;
    }
    if (is_changed) segment.generation +%= 1;
}

/// A rectangle that holds what group `i` of `groups`, those of segment
/// `index`, draws before its effects.
fn insideOf(scene: *Scene, index: u32, groups: []const scenes.Group, i: usize) Rect {
    const segment = &scene.segments.items[index];
    const group = &groups[i];
    var inside = group.own;
    var child = group.first_child;
    while (child < group.end_child) {
        // An inner group has taken in the views that it holds.
        for (groups[i + 1 ..]) |*inner| {
            if (inner.first_child > child or inner.end_child <= child or inner.opened < group.opened) continue;
            inside = scenes.hull(inside, inner.bounds.?);
            child = inner.end_child;
            break;
        } else {
            if (shownIn(scene, segment, child, group.opened, group.own)) |rect| inside = scenes.hull(inside, rect);
            child += 1;
        }
    }
    return inside;
}

/// Where child `child` of `segment` and the views inside it draw, or null for one
/// that draws nothing. One in a clip counts as all of the clip, which stays the same
/// while what it cuts changes, or as nothing where record `opened` opens a group
/// around the clip, since that group holds the clip's element by itself. `room` is
/// what the element of the group around it covers, in the pixels of `segment`.
fn shownIn(scene: *Scene, segment: *const scenes.Segment, child: u32, opened: ?u32, room: Rect) ?Rect {
    const mounted = segment.children.items[child];
    var moved: geometry.Point = .{};
    for (segment.clips.items) |run| {
        if (child < run.first_child or child >= run.end_child) continue;
        if (opened) |record| if (run.first <= record) continue;
        if (!std.meta.eql(run.rect, scenes.everywhere)) {
            if (opened != null or !(run.rect.w > 0 and run.rect.h > 0)) return null;
            return .{ .x = moved.x + run.rect.x, .y = moved.y + run.rect.y, .w = run.rect.w, .h = run.rect.h };
        }
        moved.x += run.origin.x;
        moved.y += run.origin.y;
    }
    const origin: geometry.Point = .{ .x = mounted.origin.x + moved.x, .y = mounted.origin.y + moved.y };
    const bounds = boundsOf(scene, mounted.segment, .{ .x = room.x - origin.x, .y = room.y - origin.y, .w = room.w, .h = room.h });
    if (!(bounds.w > 0 and bounds.h > 0)) return null;
    return .{ .x = origin.x + bounds.x, .y = origin.y + bounds.y, .w = bounds.w, .h = bounds.h };
}

/// The bounds of segment `index` with the views inside it, for a group whose
/// element covers `room` in the pixels of its view.
fn boundsOf(scene: *Scene, index: u32, room: Rect) Rect {
    const painted = scene.segments.items[index].bounds;
    if (index < scene.reaches.items.len) scene.reaches.items[index] = .in(painted, room);
    const groups = groupsOf(scene, index);
    if (groups.len != 0) holdIn(scene, index);
    const segment = &scene.segments.items[index];
    var bounds = segment.bounds;
    for (0..segment.children.items.len) |child| {
        if (isInGroup(groups, @intCast(child))) continue;
        const rect = shownIn(scene, segment, @intCast(child), null, room) orelse continue;
        bounds = if (bounds.w > 0 and bounds.h > 0) scenes.hull(bounds, rect) else rect;
    }
    return bounds;
}

fn isInGroup(groups: []const scenes.Group, child: u32) bool {
    for (groups) |*group| {
        if (child >= group.first_child and child < group.end_child) return true;
    }
    return false;
}

/// Notes where each clip path and mask of segment `index` cuts the views in it.
fn noteCuts(scene: *Scene, index: u32) void {
    for (groupsOf(scene, index)) |*group| {
        const limit = group.limit orelse continue;
        const hash: u32 = @truncate(std.hash.Wyhash.hash(0, std.mem.asBytes(&[_]f32{ limit.x, limit.y, limit.w, limit.h })));
        for (scene.segments.items[index].children.items[group.first_child..group.end_child]) |child| noteCut(scene, child.segment, hash | 1);
    }
}

/// Adds `hash` to what cuts the view of segment `index` and those inside it.
fn noteCut(scene: *Scene, index: u32, hash: u32) void {
    if (index < scene.view_cuts.items.len) scene.view_cuts.items[index].now +%= hash;
    for (scene.segments.items[index].children.items) |child| noteCut(scene, child.segment, hash);
}

/// Has `compose` damage all that each view covered and covers which a clip path
/// or a mask cuts otherwise than before, since another part of it shows. The
/// segment that the view stood in may be another one now.
fn damageCut(scene: *Scene) void {
    for (scene.view_cuts.items, 0..) |*cut, index| {
        if (cut.now == cut.last) continue;
        cut.last = cut.now;
        // No opacity is equal to this one.
        if (index < scene.drawn.items.len) scene.drawn.items[index].placement.opacity = std.math.nan(f32);
    }
}
