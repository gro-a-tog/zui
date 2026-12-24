//! The rounded clips inside the planes of a 3D rendering context. A curve
//! record cuts by a shape that stands square to the window, which a plane
//! turns away from. What such a clip holds draws into an effect group whose
//! clip path is the curve, and `PlaneGroups` maps it with the plane.

const std = @import("std");
const Allocator = std.mem.Allocator;
const contour = @import("contour.zig");
const geometry = @import("../geometry.zig");
const scenes = @import("../scene.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Record = scenes.Record;
const Rect = geometry.Rect;
const Scene = scenes.Scene;
const Segment = scenes.Segment;

/// The group of a clip that its rectangle alone cuts.
pub const none = std.math.maxInt(u32);

/// Opens the group that cuts by the curve of `clip` what comes next in
/// `held`, the plane segment `index` of the view that `tape` declares, and
/// returns its index for `close`, or `none` for a clip that does not curve.
/// With `is_slot`, the clip holds the child just added to `held`. Out of
/// line, so that the walk over a plane's elements keeps its registers.
pub noinline fn open(target: *Scene, gpa: Allocator, tape: *const Tape, held: *Segment, index: u32, clip: *const Tape.Clip, is_slot: bool) Allocator.Error!u32 {
    const shape: scenes.ClipShape = .of(tape, clip);
    if (shape.edge == null and !scenes.hasPaddingCurve(shape.radii, shape.widths)) return none;
    if (scenes.inlineBoxOf(tape, clip.node) != null or readsBehind(tape, clip.node)) return none;
    const box, const path = try pathOf(target, gpa, index, shape);
    if (target.effects.items.len <= index) try scenes.growEffects(target, gpa, index);
    const groups = &target.effects.items[index].groups;
    try groups.append(gpa, .{ .box = box, .radii = .{}, .clip_path = path, .bounds = box });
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

/// The curve of `shape` as a clip path, and the box that it is measured in.
fn pathOf(target: *Scene, gpa: Allocator, index: u32, shape: scenes.ClipShape) Allocator.Error!struct { Rect, *const style.ClipPath } {
    const contours = &target.contours;
    if (contours.items.len <= index) try contours.appendNTimes(gpa, .{}, index + 1 - contours.items.len);
    const traces = &contours.items[index];
    const path = try traces.path(gpa);
    const curve: scenes.PaddingCurve = .ofBox(shape.rect, shape.radii, shape.widths);
    if (shape.edge == null and std.meta.eql(curve.across, curve.down)) {
        const top_left, const top_right, const bottom_right, const bottom_left = curve.across;
        path.shape = .{ .inset = .{ .radius = .{ .top_left = top_left, .top_right = top_right, .bottom_right = bottom_right, .bottom_left = bottom_left } } };
        return .{ curve.box, &path.shape };
    }
    const edge: contour.Edge = shape.edge orelse .{ .corners = .init(shape.rect, .{}, shape.radii), .widths = shape.widths };
    const traced = try edge.corners.trace(gpa, &traces.points, edge.widths, target.scale);
    path.points.clearRetainingCapacity();
    for (traced.cuts, 0..) |cut, corner| {
        const line: []const [2]f32 = if (cut.len == 0) &.{.{ 0, 0 }} else traces.points.items[cut.first..][0..cut.len];
        try path.points.ensureUnusedCapacity(gpa, line.len);
        // Each line runs from the left or the right side to the top or the
        // bottom, and the points of the path go clockwise.
        for (0..line.len) |i| {
            const across, const down = line[if (corner % 2 == 0) i else line.len - 1 - i];
            path.points.appendAssumeCapacity(.{
                .x = .pixels(if (corner == 0 or corner == 3) @max(across, 0) else traced.rect.w - @max(across, 0)),
                .y = .pixels(if (corner < 2) @max(down, 0) else traced.rect.h - @max(down, 0)),
            });
        }
    }
    path.shape = .{ .polygon = path.points.items };
    return .{ traced.rect, &path.shape };
}
