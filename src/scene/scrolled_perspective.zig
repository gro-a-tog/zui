//! The perspective of an element that scrolls. css-transforms-2 sets a
//! perspective origin in the element's own box, which a scroll does not move,
//! while what the element holds moves past it. A plane draws inside the run of
//! that scroll, so the plane's perspective moves against the run.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const space = @import("../space.zig");
const Tape = @import("../Tape.zig");
const scene = @import("../scene.zig");
const Scene = scene.Scene;
const Segment = scene.Segment;
const Spatial = scene.Spatial;

/// A plane whose perspective its parent sets, which clips what it holds.
pub const Seen = struct {
    /// Index into `Spatial.planes`.
    plane: u32,
    /// The parent's clip, as an index into the tape's `clips`.
    clip: u32,
    /// The perspective before a scroll moved anything.
    base: space.Mat4,
    /// The scroll that the plane's perspective is right for.
    scrolled: geometry.Point,

    fn perspective(seen: *const Seen) space.Mat4 {
        return seen.base.about(.{ .x = seen.scrolled.x, .y = seen.scrolled.y, .z = 0 });
    }
};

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
/// paint of `tape` just made, to where the scroll of the plane's parent puts it,
/// and keeps the plane for `follow`. Before the view's contexts are sorted.
pub noinline fn note(gpa: Allocator, target: *Scene, tape: *const Tape, index: u32) Allocator.Error!void {
    @branchHint(.cold);
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    const ends = nodes.items(.end);
    const transforms = tape.declaredTransforms();
    const spatial = &target.spatial.items[index];
    const planes = spatial.planes.items;
    for (tape.clips.items, 0..) |*clip, i| {
        const holder = tape.transformOf(clip.node) orelse continue;
        if (transforms[holder].perspective == null) continue;
        for (transforms[holder + 1 ..]) |*declared| {
            if (declared.node >= ends[clip.node]) break;
            // An element that clips flattens what it holds, so its scroll moves
            // no participant of a context around it.
            if (parents[declared.node] != clip.node or declared.role == .participant) continue;
            var fragments = scene.PlaneFragment.of(spatial.fragments.items, declared.plane);
            while (fragments.next()) |plane| {
                const seen = try spatial.seen.addOne(gpa);
                seen.* = .{
                    .plane = plane,
                    .clip = @intCast(i),
                    .base = planes[plane].perspective,
                    .scrolled = scrolledBy(&target.segments.items[index], @intCast(i)) orelse .{},
                };
                planes[plane].perspective = seen.perspective();
                target.extras.perspectives = true;
            }
        }
    }
}

/// Takes the perspective that plane `plane` of `spatial` has now as the
/// unscrolled one, and moves it by the scroll that `note` or `follow` last saw.
pub fn renew(spatial: *Spatial, plane: u32) void {
    for (spatial.seen.items) |*seen| {
        if (seen.plane != plane) continue;
        seen.base = spatial.planes.items[plane].perspective;
        spatial.planes.items[plane].perspective = seen.perspective();
    }
}

/// Moves the perspective of each plane whose parent scrolled since the last
/// frame, and sorts the planes of its view again. Before `compose` places
/// anything.
pub fn follow(target: *Scene) Allocator.Error!void {
    for (target.spatial.items, 0..) |*spatial, index| {
        var is_moved = false;
        for (spatial.seen.items) |*seen| {
            const scrolled = scrolledBy(&target.segments.items[index], seen.clip) orelse continue;
            if (std.meta.eql(scrolled, seen.scrolled) or seen.plane >= spatial.planes.items.len) continue;
            seen.scrolled = scrolled;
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
