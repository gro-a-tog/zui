//! The rounded clips inside the planes of a 3D rendering context. A curve
//! record cuts by a shape that stands square to the window, which a plane
//! turns away from. What such a clip holds draws into an effect group whose
//! clip path is the curve, or for the edge of a contour into a run that it
//! cuts, and `PlaneGroups` maps either with the plane.

const std = @import("std");
const Allocator = std.mem.Allocator;
const contoured = @import("contoured.zig");
const scenes = @import("../scene.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Record = scenes.Record;
const Scene = scenes.Scene;
const Segment = scenes.Segment;

/// The group of a clip that its rectangle alone cuts.
pub const none = std.math.maxInt(u32);

/// The group of a clip whose run stands in one that a contour cuts.
const in_curve = none - 1;

/// Opens the group that cuts by the curve of `clip` what comes next in
/// `held`, the plane segment `index`, and returns its index, or opens a run
/// for the next run to stand in. The next run keeps what this returns for
/// `close`, where it is not `none`. With `is_slot`, the clip holds the child
/// just added to `held`.
pub noinline fn open(target: *Scene, gpa: Allocator, tape: *const Tape, held: *Segment, index: u32, clip: *const Tape.Clip, is_slot: bool) Allocator.Error!u32 {
    const shape: scenes.ClipShape = .of(tape, clip);
    if (shape.edge == null and !scenes.hasPaddingCurve(shape.radii, shape.widths)) return none;
    if (scenes.inlineBoxOf(tape, clip.node) != null) return none;
    if (shape.edge) |*edge| {
        var run: scenes.PlaneRun = .ofCurve(held, scenes.everywhere);
        run.first_child -= @intFromBool(is_slot);
        try target.spatial.items[held.planes_of].runs.append(gpa, run);
        try appendMark(gpa, tape, held, try contoured.cut(target, gpa, index, edge, .{}, false, contoured.inside(shape.rect, shape.widths)));
        if (is_slot) held.children.items[held.children.items.len - 1].before = @intCast(held.records.items.len);
        return in_curve;
    }
    if (readsBehind(tape, clip.node)) return none;
    const figure: style.shape.Figure = .ofCorners(.init(shape.rect, .{}, shape.radii), shape.widths);
    const box = figure.bounds();
    if (target.effects.items.len <= index) try scenes.growEffects(target, gpa, index);
    const groups = &target.effects.items[index].groups;
    try groups.append(gpa, .{ .box = box, .radii = .{}, .clip_path = figure, .bounds = box });
    const group: u32 = @intCast(groups.items.len - 1);
    try appendMark(gpa, tape, held, .group(group, box, .open));
    if (is_slot) held.children.items[held.children.items.len - 1].before = @intCast(held.records.items.len);
    return group;
}

/// Closes `group`, which `open` returned and which is not `none`, after
/// everything its clip, plane run `run`, holds. Out of line, as `open` is.
pub noinline fn close(target: *Scene, gpa: Allocator, tape: *const Tape, held: *Segment, index: u32, run: u32, group: u32) Allocator.Error!void {
    if (group == in_curve) return contoured.closeRun(target, held, run - 1);
    try appendMark(gpa, tape, held, .group(group, target.effects.items[index].groups.items[group].box, .close));
}

/// Appends `mark` and leaves the room that paint keeps for the elements
/// after it.
fn appendMark(gpa: Allocator, tape: *const Tape, held: *Segment, mark: Record) Allocator.Error!void {
    try held.records.ensureTotalCapacity(gpa, held.records.items.len + 1 + tape.nodes.len + tape.decors.items.len);
    held.records.appendAssumeCapacity(mark);
}

/// Whether an element inside element `n` of `tape` mixes with what is
/// behind the clip, which the clip's group would keep from it.
fn readsBehind(tape: *const Tape, n: u32) bool {
    const end = tape.nodes.items(.end)[n];
    for (tape.decors.items) |*decor| {
        if (decor.node <= n or decor.node >= end) continue;
        if (decor.effect.backdrop_filter.len != 0 or decor.effect.blend.mixes()) return true;
    }
    return false;
}
