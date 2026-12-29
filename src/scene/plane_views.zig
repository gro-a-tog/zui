//! The views mounted inside the planes of a 3D rendering context. `compose`
//! never reaches them, since a renderer draws them where their context
//! stands, so this says what of the window they cover and damages it when
//! one of them changes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const PlaneGroups = @import("PlaneGroups.zig");
const scenes = @import("../scene.zig");
const Rect = geometry.Rect;
const Scene = scenes.Scene;

/// Measures what the planes of each view of `scene` hold of other views, and
/// damages what covers a view in one that changed since the last `compose`.
/// Call it before `compose` reads the bounds of a view, and `place` after.
pub noinline fn measure(scene: *Scene, gpa: Allocator) Allocator.Error!void {
    scene.plane_pass +%= 1;
    for (0..scene.spatial.items.len) |index| _ = try measureView(scene, gpa, @intCast(index));
}

/// `measure` for the view whose segment is `index`, once in a pass and after
/// the views in its planes. Returns whether what its planes draw changed.
fn measureView(scene: *Scene, gpa: Allocator, index: u32) Allocator.Error!bool {
    const spatial = &scene.spatial.items[index];
    if (spatial.gpa == null) return false;
    const children = scene.segments.items[spatial.segment].children.items;
    if (spatial.pass == scene.plane_pass) return spatial.is_changed;
    spatial.pass = scene.plane_pass;
    spatial.is_changed = spatial.is_sorted;
    spatial.is_sorted = false;
    if (children.len == 0) return spatial.is_changed;
    var is_changed = false;
    for (spatial.contexts.items) |*context| {
        context.is_changed = false;
        const run = spatial.runs.items[spatial.planes.items[context.root].run];
        for (children[run.first_child..run.end_child]) |child| {
            if (try hasChanged(scene, gpa, child.segment)) context.is_changed = true;
        }
        is_changed = is_changed or context.is_changed;
    }
    if (is_changed or spatial.is_changed) {
        spatial.is_changed = true;
        if (reachOut(scene, spatial, index)) {
            if (scene.has_damage) scenes.damageContexts(scene, index);
            try scenes.sortContexts(scene, index);
            if (scene.has_damage) scenes.damageContexts(scene, index);
            spatial.is_sorted = false;
            // The bounds of the view changed after the groups held them.
            if (scene.has_view_groups) scene.extras.view_groups = true;
        }
    }
    return spatial.is_changed;
}

/// Whether view segment `index`, or a view in it, was painted or scrolled
/// since the last `compose`, or was not in this plane then. Damages what it
/// covered.
fn hasChanged(scene: *Scene, gpa: Allocator, index: u32) Allocator.Error!bool {
    const segment = &scene.segments.items[index];
    // A window that keeps no damage remembers nothing of the last frame.
    var is_changed = !scene.has_damage;
    if (scene.has_damage and index < scene.drawn.items.len) {
        const drawn = &scene.drawn.items[index];
        is_changed = drawn.state != .held or segment.generation != drawn.generation or hasScrolled(segment, drawn);
        if (is_changed) scene.damageRect(drawn.covered);
    }
    for (segment.children.items) |child| {
        if (try hasChanged(scene, gpa, child.segment)) is_changed = true;
    }
    if (index < scene.spatial.items.len and try measureView(scene, gpa, index)) is_changed = true;
    return is_changed;
}

fn hasScrolled(segment: *const scenes.Segment, drawn: *const scenes.Drawn) bool {
    if (segment.clips.items.len != drawn.origins.items.len) return true;
    for (segment.clips.items, drawn.origins.items) |run, origin| {
        if (!std.meta.eql(run.origin, origin)) return true;
    }
    return false;
}

/// Notes for each plane of the view whose segment is `index` what the views
/// in it draw past its outline. Returns whether one changed.
fn reachOut(scene: *const Scene, spatial: *scenes.Spatial, index: u32) bool {
    var is_changed = false;
    spatial.reaches_out = spatial.has_flattened;
    for (spatial.planes.items) |*plane| {
        const run = spatial.runs.items[plane.run];
        if (run.first_child == run.end_child) continue;
        const reach = reachOf(scene, spatial, index, plane.run);
        const mounted: Rect = if (isWithin(reach, plane.outline)) .{} else reach;
        if (mounted.w > 0) spatial.reaches_out = true;
        if (std.meta.eql(mounted, plane.mounted)) continue;
        plane.mounted = mounted;
        is_changed = true;
    }
    return is_changed;
}

/// A rectangle that holds what the views in run `at` draw that no plane
/// inside it holds, or an empty one.
fn reachOf(scene: *const Scene, spatial: *const scenes.Spatial, index: u32, at: u32) Rect {
    const segments = scene.segments.items;
    const children = segments[spatial.segment].children.items;
    const runs = spatial.runs.items;
    const run = runs[at];
    var reach: Rect = .{};
    var child_at = run.first_child;
    var next = at + 1;
    while (true) {
        const is_last = next == run.end_run;
        for (children[child_at..if (is_last) run.end_child else runs[next].first_child]) |child| {
            reach = add(reach, moved(reachOfView(scene, child.segment), child.origin));
        }
        if (is_last) return reach;
        const inner = runs[next];
        switch (inner.kind) {
            .plane => {},
            .clip, .sticky => {
                const origin = segments[index].clips.items[inner.index].origin;
                const held = moved(reachOf(scene, spatial, index, next), origin);
                reach = add(reach, if (inner.kind == .clip) scenes.intersect(held, inner.rect) else held);
            },
            .curve => reach = add(reach, scenes.intersect(reachOf(scene, spatial, index, next), inner.rect)),
        }
        child_at = inner.end_child;
        next = inner.end_run;
    }
}

/// A rectangle that holds what the view whose segment is `index` draws, and
/// what the views inside it do, which its bounds leave out.
fn reachOfView(scene: *const Scene, index: u32) Rect {
    const segment = &scene.segments.items[index];
    if (segment.children.items.len == 0) return segment.bounds;
    return add(segment.bounds, reachOfChildren(scene, segment, .{
        .children = .{ 0, @intCast(segment.children.items.len) },
        .clips = .{ 0, @intCast(segment.clips.items.len) },
    }));
}

/// Children and clips of a segment, each from the first up to the second.
const Span = struct {
    children: [2]u32,
    clips: [2]u32,
};

/// `reachOfView` for the views in `span` of `segment`, where its clips cut
/// and move them.
fn reachOfChildren(scene: *const Scene, segment: *const scenes.Segment, span: Span) Rect {
    var reach: Rect = .{};
    var child_at, const end_child = span.children;
    var next, const end_clip = span.clips;
    while (true) {
        const is_last = next == end_clip;
        for (segment.children.items[child_at..if (is_last) end_child else segment.clips.items[next].first_child]) |child| {
            reach = add(reach, moved(reachOfView(scene, child.segment), child.origin));
        }
        if (is_last) return reach;
        const clip = &segment.clips.items[next];
        const held = reachOfChildren(scene, segment, .{ .children = .{ clip.first_child, clip.end_child }, .clips = .{ next + 1, clip.end_clip } });
        reach = add(reach, scenes.intersect(moved(held, clip.origin), clip.rect));
        child_at = clip.end_child;
        next = clip.end_clip;
    }
}

fn moved(rect: Rect, by: geometry.Point) Rect {
    return .{ .x = rect.x + by.x, .y = rect.y + by.y, .w = rect.w, .h = rect.h };
}

/// A rectangle that holds `a` and `b`, either of which may be empty.
fn add(a: Rect, b: Rect) Rect {
    if (!(b.w > 0 and b.h > 0)) return a;
    if (!(a.w > 0 and a.h > 0)) return b;
    return scenes.hull(a, b);
}

fn isWithin(a: Rect, b: Rect) bool {
    return a.x >= b.x and a.y >= b.y and a.x + a.w <= b.x + b.w and a.y + a.h <= b.y + b.h;
}

/// Says what each view inside a plane covers now that `compose` has placed
/// the view around it: all that its context does.
pub noinline fn place(scene: *Scene) void {
    for (scene.spatial.items, 0..) |*spatial, index| {
        if (spatial.pass != scene.plane_pass or spatial.gpa == null) continue;
        // The walk of the view around this one places what it holds.
        if (index >= scene.drawn.items.len or scene.drawn.items[index].state != .composed) continue;
        const children = scene.segments.items[spatial.segment].children.items;
        if (children.len == 0) continue;
        for (spatial.contexts.items) |*context| {
            const run = spatial.runs.items[spatial.planes.items[context.root].run];
            if (run.first_child == run.end_child) continue;
            const shown = scenes.placeRecord(scene, @intCast(index), context.record, context.box);
            if (context.is_changed) scene.damageRect(shown);
            const first = &scene.drawn.items[children[run.first_child].segment];
            if (!context.is_changed and first.state == .held and std.meta.eql(first.covered, shown)) continue;
            context.is_changed = false;
            for (children[run.first_child..run.end_child]) |child| hold(scene, child.segment, shown);
        }
    }
}

/// Notes that view segment `index` and what is inside it draw in a plane,
/// whose context covers `covered`.
fn hold(scene: *Scene, index: u32, covered: Rect) void {
    const segment = &scene.segments.items[index];
    if (index < scene.drawn.items.len) {
        const drawn = &scene.drawn.items[index];
        drawn.state = .held;
        drawn.paints = 0;
        drawn.generation = segment.generation;
        drawn.covered = covered;
        // No place that `compose` gives a view, so that the first that does
        // after a plane held it damages it.
        drawn.placement = .{ .clip = .{} };
        scenes.keepOrigins(segment, drawn);
    }
    for (segment.children.items) |child| hold(scene, child.segment, covered);
    if (index >= scene.spatial.items.len) return;
    const spatial = &scene.spatial.items[index];
    if (spatial.gpa == null) return;
    for (scene.segments.items[spatial.segment].children.items) |child| hold(scene, child.segment, covered);
}

/// What a plane holds in the segment of its view's planes: one of the
/// records, or one of the children.
const Held = union(enum) {
    record: u32,
    child: u32,

    fn isIn(held: Held, run: scenes.PlaneRun) bool {
        return switch (held) {
            .record => |record| record >= run.first and record < run.end,
            .child => |child| child >= run.first_child and child < run.end_child,
        };
    }
};

/// Where record `record` of segment `index` shows, as `scene.shownRecord`
/// says, but for one inside a plane no more than that plane does. Walks every
/// view in a plane, so it is for what changes once a frame at most, as the
/// picture of a video does.
pub fn shownRecord(scene: *const Scene, index: u32, record: u32) Rect {
    if (!scene.isMounted(index)) return scenes.shownRecord(scene, index, record);
    const view = scene.segments.items[index].planes_of;
    if (view == scenes.Plane.none) return shownView(scene, index);
    return shownHeld(scene, view, .{ .record = record });
}

/// Where the planes around view segment `index` show.
noinline fn shownView(scene: *const Scene, index: u32) Rect {
    for (scene.spatial.items, 0..) |*spatial, view| {
        if (spatial.gpa == null) continue;
        for (scene.segments.items[spatial.segment].children.items, 0..) |child, at| {
            if (isAround(scene, child.segment, index)) return shownHeld(scene, @intCast(view), .{ .child = @intCast(at) });
        }
    }
    return scene.drawn.items[index].covered;
}

/// Whether view segment `index` is `around` or draws inside it, outside any
/// plane of a view there.
fn isAround(scene: *const Scene, around: u32, index: u32) bool {
    if (around == index) return true;
    for (scene.segments.items[around].children.items) |child| {
        if (isAround(scene, child.segment, index)) return true;
    }
    return false;
}

/// Where the plane of view segment `view` that holds `held` shows.
noinline fn shownHeld(scene: *const Scene, view: u32, held: Held) Rect {
    const spatial = &scene.spatial.items[view];
    for (spatial.contexts.items, 0..) |context, which| {
        if (!held.isIn(spatial.runs.items[spatial.planes.items[context.root].run])) continue;
        const box = boxAround(spatial, @intCast(which), held, scene.scale);
        if (!(box.w > 0 and box.h > 0)) return .{};
        if (scene.isMounted(view)) return shownView(scene, view);
        return scenes.placeRecord(scene, view, context.record, box);
    }
    return .{};
}

/// A rectangle that holds what the innermost plane around `held` draws, in
/// the coordinates of the view that context `which` of `spatial` is in, and
/// for a plane drawn flat into another, what that one does too, whose groups
/// may spread it.
fn boxAround(spatial: *const scenes.Spatial, which: u32, held: Held, scale: f32) Rect {
    const planes = spatial.planes.items;
    const runs = spatial.runs.items;
    const root = spatial.contexts.items[which].root;
    const end = runs[planes[root].run].end_run;
    // A plane comes after the one around it.
    var innermost = root;
    for (planes[root..], root..) |plane, at| {
        if (plane.run >= end) break;
        if (held.isIn(runs[plane.run])) innermost = @intCast(at);
    }
    var box: Rect = .{};
    var plane = planes[innermost];
    while (true) : (plane = planes[plane.outer]) {
        const is_sorted = plane.context == which;
        if (plane.is_collapsed or (is_sorted and plane.isHidden())) return .{};
        const reach = PlaneGroups.Map.init(plane.placed, scale).bounds(add(plane.outline, plane.mounted));
        // An edge is smoothed over a pixel on each side.
        if (reach.w > 0 and reach.h > 0) box = add(box, .{ .x = reach.x - 1, .y = reach.y - 1, .w = reach.w + 2, .h = reach.h + 2 });
        if (is_sorted) return box;
    }
}
