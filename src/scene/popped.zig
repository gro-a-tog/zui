//! What the pop-ups of a window show of it: the runs in `scene.popped`.
//! `compose` passes over them, so `scene.shownRecord` finds no place in the
//! window for what they hold.

const geometry = @import("../geometry.zig");
const scenes = @import("../scene.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;
const Scene = scenes.Scene;
const Segment = scenes.Segment;

/// Whether a pop-up shows record `record` of segment `index`, which no clip in
/// the pop-up hides. What a 3D context draws shows where the context does, and in
/// a view that a plane mounts it counts as shown.
pub fn isShown(scene: *const Scene, index: u32, record: u32) bool {
    if (scene.popped.items.len == 0) return false;
    var sought: Sought = .{ .segment = index, .record = record };
    if (scene.isMounted(index)) {
        const view = scene.segments.items[index].planes_of;
        if (view == scenes.Plane.none) return true;
        const spatial = &scene.spatial.items[view];
        sought = for (spatial.contexts.items) |context| {
            const run = spatial.runs.items[spatial.planes.items[context.root].run];
            if (record >= run.first and record < run.end) break .{ .segment = view, .record = context.record };
        } else return false;
    }
    return for (scene.popped.items) |top| {
        const clips = scene.segments.items[top.segment].clips.items;
        // A paint that failed may have left the run out.
        if (top.run >= clips.len) continue;
        if (sought.isIn(scene, top.segment, clips[top.run], top.run + 1, .{ .offset = clips[top.run].origin, .clip = scenes.everywhere })) break true;
    } else false;
}

/// The rectangle around all that top run `top` draws inside `within`, or null
/// where it draws nothing there. Both are in window coordinates.
pub fn reachOf(scene: *const Scene, top: scenes.Top, within: Rect) ?Rect {
    const clips = scene.segments.items[top.segment].clips.items;
    // A paint that failed may have left the run out.
    if (top.run >= clips.len) return null;
    const run = clips[top.run];
    var reach: Reach = .{ .scene = scene };
    reach.addRun(top.segment, run, top.run + 1, .{ .offset = .{ .x = top.offset.x + run.origin.x, .y = top.offset.y + run.origin.y }, .clip = within });
    return reach.held;
}

const Reach = struct {
    scene: *const Scene,
    held: ?Rect = null,

    /// Adds what `run` of segment `index` draws at `place`, whose inner runs start
    /// at `first_clip`.
    fn addRun(reach: *Reach, index: u32, run: Segment.Clip, first_clip: u32, place: Place) void {
        if (!(place.clip.w > 0 and place.clip.h > 0)) return;
        const segment = &reach.scene.segments.items[index];
        var record = run.first;
        var child = run.first_child;
        var at = first_clip;
        while (at < run.end_clip) {
            const inner = segment.clips.items[at];
            reach.addRecords(index, record, inner.first, place);
            reach.addChildren(index, child, inner.first_child, place);
            reach.addRun(index, inner, at + 1, .{ .offset = place.moved(inner.origin), .clip = place.cut(inner.rect) });
            record = inner.end;
            child = inner.end_child;
            at = inner.end_clip;
        }
        reach.addRecords(index, record, run.end, place);
        reach.addChildren(index, child, run.end_child, place);
    }

    fn addRecords(reach: *Reach, index: u32, first: u32, end: u32, place: Place) void {
        for (reach.scene.segments.items[index].records.items[first..end]) |record| {
            // The mark of a group says how far its filter carries what it holds,
            // and holds what a clip inside it cuts without one.
            if (record.groupOf()) |mark| {
                if (mark.part != .open or reach.scene.effects.items[index].groups.items[mark.index].filter.len == 0) continue;
            } else if (record.isCurve()) continue;
            reach.add(place.cut(scenes.drawnRect(record)));
        }
    }

    fn addChildren(reach: *Reach, index: u32, first: u32, end: u32, place: Place) void {
        for (reach.scene.segments.items[index].children.items[first..end]) |child| {
            const held = &reach.scene.segments.items[child.segment];
            reach.addRun(child.segment, wholeOf(held), 0, .{ .offset = place.moved(child.origin), .clip = place.clip });
        }
    }

    fn add(reach: *Reach, shown: Rect) void {
        if (!(shown.w > 0 and shown.h > 0)) return;
        reach.held = if (reach.held) |held| scenes.hull(held, shown) else shown;
    }
};

/// All of `segment` as one run.
fn wholeOf(segment: *const Segment) Segment.Clip {
    return .{
        .first = 0,
        .end = @intCast(segment.records.items.len),
        .first_child = 0,
        .end_child = @intCast(segment.children.items.len),
        .end_clip = @intCast(segment.clips.items.len),
        .origin = .{},
        .rect = scenes.everywhere,
    };
}

/// Where a run draws.
const Place = struct {
    offset: Point,
    clip: Rect,

    fn moved(place: Place, by: Point) Point {
        return .{ .x = place.offset.x + by.x, .y = place.offset.y + by.y };
    }

    fn cut(place: Place, rect: Rect) Rect {
        return scenes.intersect(place.clip, .{ .x = place.offset.x + rect.x, .y = place.offset.y + rect.y, .w = rect.w, .h = rect.h });
    }
};

const Sought = struct {
    segment: u32,
    record: u32,

    /// Whether the record shows in `run` of segment `index`, whose inner runs
    /// start at `first_clip` and which draws in `around`, or in a view there.
    fn isIn(sought: Sought, scene: *const Scene, index: u32, run: Segment.Clip, first_clip: u32, around: Place) bool {
        const segment = &scene.segments.items[index];
        var place = around;
        if (index == sought.segment) {
            if (sought.record < run.first or sought.record >= run.end) return false;
            for (segment.clips.items[first_clip..run.end_clip]) |inner| {
                if (sought.record >= inner.first and sought.record < inner.end) place = .{ .clip = place.cut(inner.rect), .offset = place.moved(inner.origin) };
            }
            const shown = place.cut(scenes.drawnRect(segment.records.items[sought.record]));
            return shown.w > 0 and shown.h > 0;
        }
        return for (segment.children.items[run.first_child..run.end_child], run.first_child..) |child, at| {
            place = around;
            for (segment.clips.items[first_clip..run.end_clip]) |inner| {
                if (at >= inner.first_child and at < inner.end_child) place = .{ .clip = place.cut(inner.rect), .offset = place.moved(inner.origin) };
            }
            if (sought.isIn(scene, child.segment, wholeOf(&scene.segments.items[child.segment]), 0, .{ .offset = place.moved(child.origin), .clip = place.clip })) break true;
        } else false;
    }
};
