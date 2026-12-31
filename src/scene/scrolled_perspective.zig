//! The perspective of an element whose content moves. css-transforms-2 sets a
//! perspective origin in the element's own box, which neither its scroll nor a
//! sticky offset inside it moves, while a plane draws inside the runs of both.
//! So the plane's perspective moves against those runs.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const space = @import("../space.zig");
const position = @import("../layout/position.zig");
const Tape = @import("../Tape.zig");
const scene = @import("../scene.zig");
const Scene = scene.Scene;
const Segment = scene.Segment;
const Spatial = scene.Spatial;

/// A plane that a scroll or a sticky offset moves under a perspective, or
/// inside its context.
pub const Seen = struct {
    /// Index into `Spatial.planes`.
    plane: u32,
    /// The clip of the plane's parent, as an index into the tape's `clips`, or
    /// `position.none`.
    clip: u32 = position.none,
    /// The nearest sticky element that the plane's is or that is around it
    /// inside `top`, as an index into the view's `StickyRun`s, or
    /// `position.none`.
    stuck: u32 = position.none,
    /// The element that the first perspective belongs to: the parent, or that
    /// of the plane around a participant.
    top: u32,
    /// The nearest element around the plane's that has a perspective, or `top`.
    holder: u32,
    /// Whether the plane joins the context around it, whose sort sees no run.
    is_participant: bool,
    /// The perspective before anything moved.
    base: space.Mat4,
    /// The moves that the plane's perspective is right for.
    moved: Moved = .{},

    const Moved = struct {
        /// How far the runs move the perspective from where layout has it, to
        /// what the plane draws in.
        about: geometry.Point = .{},
        /// How far they move the plane under it, where no run does.
        by: geometry.Point = .{},
    };

    fn perspective(seen: *const Seen) space.Mat4 {
        const moved = &seen.moved;
        const matrix = seen.base.about(.{ .x = moved.about.x, .y = moved.about.y, .z = 0 });
        if (!seen.is_participant) return matrix;
        return matrix.times(.translation(.{ .x = moved.by.x, .y = moved.by.y, .z = 0 }));
    }

    /// How far the runs of `view` move the plane now, or what the plane's
    /// perspective is right for where a run is missing.
    fn movedIn(seen: *const Seen, view: *const Segment) Moved {
        var held: geometry.Point = .{};
        var all: geometry.Point = .{};
        const stickies = view.stacking.stickyRuns();
        var i = seen.stuck;
        while (i < stickies.len) {
            const sticky = &stickies[i];
            const node = sticky.sticky.node;
            if (node <= seen.top) break;
            if (sticky.run >= view.clips.items.len) return seen.moved;
            const origin = view.clips.items[sticky.run].origin;
            all = .{ .x = all.x + origin.x, .y = all.y + origin.y };
            if (node <= seen.holder) held = .{ .x = held.x + origin.x, .y = held.y + origin.y };
            i = outerOf(stickies, i) orelse break;
        }
        if (seen.is_participant) return .{ .about = held, .by = all };
        const scrolled = if (seen.clip == position.none) geometry.Point{} else scrolledBy(view, seen.clip) orelse return seen.moved;
        return .{ .about = .{ .x = scrolled.x - all.x, .y = scrolled.y - all.y } };
    }
};

/// The run before run `i` of `stickies` that moves the sticky element around
/// that of `i`, or null.
fn outerOf(stickies: []const scene.Stacking.StickyRun, i: usize) ?u32 {
    const outer = stickies[i].sticky.outer;
    var at = i;
    while (outer != position.none and at != 0) {
        at -= 1;
        if (stickies[at].sticky.node == outer) return @intCast(at);
    }
    return null;
}

/// Whether an element of `tape` that has a perspective may clip. A paint of
/// planes asks this first, so that a view with none pays for no more.
pub inline fn mayScroll(tape: *const Tape) bool {
    if (tape.clips.items.len == 0) return false;
    for (tape.declaredTransforms()) |*declared| {
        if (declared.perspective != null) return true;
    }
    return false;
}

/// Moves the perspective of each plane of view `index` of `target`, which a
/// paint of `tape` just made, to where the scroll of the plane's parent and the
/// sticky elements inside that put it, and keeps the plane for `follow`, unless
/// it did so since the paint. Before the view's contexts are sorted.
pub noinline fn note(gpa: Allocator, target: *Scene, tape: *const Tape, index: u32) Allocator.Error!void {
    @branchHint(.cold);
    const spatial = &target.spatial.items[index];
    if (spatial.seen.items.len != 0) return;
    const view = &target.segments.items[index];
    const planes = spatial.planes.items;
    for (tape.declaredTransforms()) |*declared| {
        const found = seenOf(view, tape, declared) orelse continue;
        var fragments = scene.PlaneFragment.of(spatial.fragments.items, declared.plane);
        while (fragments.next()) |plane| {
            const seen = try spatial.seen.addOne(gpa);
            seen.* = found;
            seen.plane = plane;
            seen.base = planes[plane].perspective;
            seen.moved = seen.movedIn(view);
            planes[plane].perspective = seen.perspective();
            target.extras.perspectives = true;
        }
    }
}

/// What moves the plane of `declared`, a 3D record of `tape`, that its
/// perspective must follow in `view`, or null where nothing does. The plane and
/// its perspective are the caller's to fill in.
fn seenOf(view: *const Segment, tape: *const Tape, declared: *const Tape.Transform) ?Seen {
    if (declared.role == .none or declared.node == 0) return null;
    const parents = tape.nodes.items(.parent);
    const transforms = tape.declaredTransforms();
    const is_participant = declared.role == .participant;
    const top = if (is_participant) transforms[declared.outer].node else parents[declared.node];
    var seen: Seen = .{ .plane = undefined, .top = top, .holder = top, .is_participant = is_participant, .base = undefined };
    if (is_participant) {
        var at = parents[declared.node];
        while (at > top) : (at = parents[at]) {
            if (hasPerspective(tape, at)) break;
        }
        seen.holder = at;
    } else {
        if (!hasPerspective(tape, top)) return null;
        // An element that clips flattens what it holds, so its scroll moves no
        // participant of a context around it.
        seen.clip = tape.clipOf(top) orelse position.none;
    }
    var at = declared.node;
    const stickies = view.stacking.stickyRuns();
    if (stickies.len != 0) while (at > top) : (at = parents[at]) {
        for (stickies, 0..) |*sticky, i| {
            if (sticky.sticky.node == at) seen.stuck = @intCast(i);
        }
        if (seen.stuck != position.none) break;
    };
    return if (seen.clip != position.none or seen.stuck != position.none) seen else null;
}

fn hasPerspective(tape: *const Tape, n: u32) bool {
    return tape.declaredTransforms()[tape.transformOf(n) orelse return false].perspective != null;
}

/// Takes the perspective that plane `plane` of `spatial` has now as the
/// unscrolled one, and moves it as `note` or `follow` last did.
pub fn renew(spatial: *Spatial, plane: u32) void {
    for (spatial.seen.items) |*seen| {
        if (seen.plane != plane) continue;
        seen.base = spatial.planes.items[plane].perspective;
        spatial.planes.items[plane].perspective = seen.perspective();
    }
}

/// Moves the perspective of each plane that a scroll moved since the last frame,
/// and sorts the planes of its view again. Before `compose` places anything.
pub fn follow(target: *Scene) Allocator.Error!void {
    for (target.spatial.items, 0..) |*spatial, index| {
        var is_moved = false;
        for (spatial.seen.items) |*seen| {
            if (seen.plane >= spatial.planes.items.len) continue;
            const moved = seen.movedIn(&target.segments.items[index]);
            if (std.meta.eql(moved, seen.moved)) continue;
            seen.moved = moved;
            spatial.planes.items[seen.plane].perspective = seen.perspective();
            is_moved = true;
        }
        if (is_moved) try scene.sortPlanes(target, @intCast(index));
    }
}

/// How far clip `clip` of the view that paints `view` has scrolled, or null
/// when no run of the segment is the clip's.
fn scrolledBy(view: *const Segment, clip: u32) ?geometry.Point {
    const sources = view.stacking.sources.items;
    const run = if (sources.len == 0) clip else std.mem.findScalar(u32, sources, clip) orelse return null;
    if (run >= view.clips.items.len) return null;
    const origin = view.clips.items[run].origin;
    return .{ .x = -origin.x, .y = -origin.y };
}
