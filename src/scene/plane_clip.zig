//! The rounded clips inside the planes of a 3D rendering context. A curve
//! record cuts by a shape that stands square to the window, which a plane
//! turns away from. What such a clip holds draws into an effect group whose
//! clip path is the curve, and `PlaneGroups` maps it with the plane.

const std = @import("std");
const Allocator = std.mem.Allocator;
const scenes = @import("../scene.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Record = scenes.Record;
const Scene = scenes.Scene;
const Segment = scenes.Segment;

/// The group of a clip that its rectangle alone cuts.
pub const none = std.math.maxInt(u32);

/// Opens the group that cuts by the curve of `clip` what comes next in
/// `held`, the plane segment `index`, and returns its index for `close`, or
/// `none`. With `is_slot`, the clip holds the child just added to `held`.
pub noinline fn open(target: *Scene, gpa: Allocator, tape: *const Tape, held: *Segment, index: u32, clip: *const Tape.Clip, is_slot: bool) Allocator.Error!u32 {
    const shape: scenes.ClipShape = .of(tape, clip);
    if (shape.edge == null and !scenes.hasPaddingCurve(shape.radii, shape.widths)) return none;
    if (scenes.inlineBoxOf(tape, clip.node) != null or readsBehind(tape, clip.node)) return none;
    const figure = figureOf(shape);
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
/// everything its clip holds. Out of line, as `open` is.
pub noinline fn close(target: *const Scene, gpa: Allocator, tape: *const Tape, held: *Segment, index: u32, group: u32) Allocator.Error!void {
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

/// What `shape` lets through, as what cuts a group.
fn figureOf(shape: scenes.ClipShape) style.shape.Figure {
    const edge = shape.edge orelse return .ofCorners(.init(shape.rect, .{}, shape.radii), shape.widths);
    return switch (edge) {
        .box => |box| .ofCorners(box.corners, box.insets),
        // A group is cut by the shape itself, where the stroke along it has
        // its middle.
        .figure => |drawn| drawn.figure,
    };
}
