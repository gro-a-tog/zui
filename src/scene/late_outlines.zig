//! Draws the outlines of a tape over what is in flow around them, as step 10
//! of CSS 2.2 Appendix E recommends: `hold` takes each out of its element's
//! decor, `position.plan` writes a step for it after the elements in flow of
//! its stacking context, `paint` draws it there, and `release` puts it back.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const contoured = @import("contoured.zig");
const Edge = @import("contour.zig").Edge;
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const scene_fragments = @import("fragments.zig");
const inline_fragments = @import("inline_fragments.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Rect = geometry.Rect;

/// Moves the outlines of `tape` that `paint` draws from its decors to
/// `scratch.outlines`, until `release`. One of a box that columns break or
/// that has a contour stays, and paints with its element.
pub noinline fn hold(scratch: *position.Scratch, tape: *Tape) Allocator.Error!void {
    // `isBroken` asks for the position of what is around an element.
    if (scratch.records.items.len == 0) try position.forgetLayout(scratch, tape);
    scratch.outlines.clearRetainingCapacity();
    try scratch.outlines.ensureTotalCapacity(scratch.gpa, tape.decors.items.len);
    for (tape.decors.items, 0..) |*decor, i| {
        const outline = decor.effect.outline orelse continue;
        if (!scene.showsOutline(outline)) continue;
        if (decor.effect.images) |images| if (images.contour != null) continue;
        if (boxOf(tape, decor) == null or scene_fragments.isBroken(tape, decor.node)) continue;
        scratch.outlines.appendAssumeCapacity(.{ .decor = @intCast(i), .node = decor.node, .outline = outline });
        decor.effect.outline = null;
    }
}

/// Puts back what `hold` took out of the decors of `tape`.
pub noinline fn release(scratch: *position.Scratch, tape: *Tape) void {
    for (scratch.outlines.items) |held| tape.decors.items[held.decor].effect.outline = held.outline;
    scratch.outlines.clearRetainingCapacity();
}

/// Draws `held`, faded by `alpha`, into `segment`, which keeps room for the
/// elements after it, and returns a rectangle that holds what it draws. The
/// segment is number `index` of the scene's, or null where it takes no runs,
/// and dashes then go straight past round corners.
pub noinline fn paint(target: *scene.Scene, gpa: Allocator, tape: *const Tape, segment: *scene.Segment, index: ?u32, held: position.Outline, alpha: f32) Allocator.Error!?Rect {
    const first = segment.records.items.len;
    const drawn = if (inline_fragments.iterate(tape, held.node, target.scale)) |pieces|
        try paintPieces(gpa, tape, segment, held.node, held.outline, pieces)
    else drawn: {
        const rect = boxOf(tape, &tape.decors.items[held.decor]) orelse break :drawn null;
        const radii = tape.nodes.items(.paint)[held.node].radius;
        if (index) |own| if (!std.meta.eql(radii, .{})) {
            const edge: Edge = .ofBox(rect, .{}, radii, .{});
            if (contoured.isOutlineApart(&edge, held.outline)) break :drawn try contoured.paintOutline(target, gpa, segment, own, &edge, held.outline);
        };
        try segment.records.ensureUnusedCapacity(gpa, 1);
        break :drawn scene.appendOutline(&segment.records, rect, radii, held.outline);
    };
    for (segment.records.items[first..]) |*record| record.* = record.faded(alpha);
    try scene.reserveAll(gpa, tape, segment);
    return drawn;
}

/// Draws `outline` around each of `pieces`, those that lines cut inline box
/// `n` into, closed on every side, as css-ui-4 §outline-props has it fully
/// connected.
pub fn paintPieces(gpa: Allocator, tape: *const Tape, segment: *scene.Segment, n: u32, outline: style.Outline, pieces: inline_fragments.Iterator) Allocator.Error!?Rect {
    const look = tape.nodes.items(.paint)[n];
    var drawn: ?Rect = null;
    var it = pieces;
    while (it.next()) |piece| {
        try segment.records.ensureUnusedCapacity(gpa, 1);
        const outer = scene.appendOutline(&segment.records, piece.rect, piece.slice(look).radius, outline) orelse continue;
        drawn = if (drawn) |inside| scene.hull(inside, outer) else outer;
    }
    return drawn;
}

/// The box that the outline of the element of `decor` goes around, which for
/// a part of a table is where the table paints it, or null for a part that
/// draws none.
fn boxOf(tape: *const Tape, decor: *const Tape.Decor) ?Rect {
    const rect = tape.nodes.items(.rect)[decor.node];
    if (decor.isGroup()) return rect;
    const tables = scene.substitutesOf(tape) orelse return rect;
    const substitute = tables.substituteOf(decor.node) orelse return rect;
    if (substitute.kind == .hidden or substitute.part == .column) return null;
    return substitute.rect;
}
