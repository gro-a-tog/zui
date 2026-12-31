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

/// Sets the perspective of plane `plane`, which paint has just added to
/// `spatial` with an unscrolled one, to where the scroll of its parent puts
/// it, and keeps it for `follow`. Does nothing when the parent does not clip.
/// `view` is the segment that holds the run of that clip.
pub noinline fn note(gpa: Allocator, target: *Scene, tape: *const Tape, view: *const Segment, spatial: *Spatial, plane: u32, node: u32) Allocator.Error!void {
    @branchHint(.cold);
    const held = &spatial.planes.items[plane];
    // An element that clips flattens what it holds, so its scroll moves no
    // participant of a context around it.
    if (held.role == .participant) return;
    const clip = tape.clipOf(tape.nodes.items(.parent)[node]) orelse return;
    if (!spatial.has_seen) spatial.seen.clearRetainingCapacity();
    const seen = try spatial.seen.addOne(gpa);
    seen.* = .{ .plane = plane, .clip = clip, .base = held.perspective, .scrolled = scrolledBy(view, clip) orelse .{} };
    held.perspective = seen.perspective();
    spatial.has_seen = true;
    target.extras.perspectives = true;
}

/// Takes the perspective that plane `plane` of `spatial` has now as the
/// unscrolled one, and moves it by the scroll that `note` or `follow` last saw.
pub fn renew(spatial: *Spatial, plane: u32) void {
    if (!spatial.has_seen) return;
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
        if (!spatial.has_seen) continue;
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
