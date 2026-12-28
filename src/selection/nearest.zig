//! Finds the text that a press or a drag takes: the one under the pointer, or
//! the nearest to it.

const std = @import("std");
const css_fragments = @import("../layout/fragments.zig");
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const Core = @import("../Window.zig");
const Source = @import("../selection.zig").Source;
const Point = geometry.Point;
const Rect = geometry.Rect;

pub const Found = struct {
    /// The source, and its column where columns broke it.
    index: usize,
    column: ?u32,
    /// The point where the source would be with no transform around it.
    at: Point,
};

/// The source for `point`, in window coordinates, among those of `layer`, or
/// of every layer for null. Null for none.
pub fn find(core: *const Core, point: Point, layer: ?u32) ?Found {
    var best: ?Found = null;
    var best_along = std.math.inf(f32);
    var best_across = std.math.inf(f32);
    for (core.selection.sources.items, 0..) |source, i| {
        if (!isShown(source, layer)) continue;
        const at = source.pointOf(core, point) orelse continue;
        var column: ?u32 = null;
        const box = source.shownPart(boxAt(core, source, at, &column));
        if (!(box.w > 0 and box.h > 0)) continue;
        const dx = @max(box.x - at.x, at.x - box.x - box.w, 0);
        const dy = @max(box.y - at.y, at.y - box.y - box.h, 0);
        const along, const across = if (source.mode.isVertical()) .{ dy, dx } else .{ dx, dy };
        // The text whose lines are level with the point takes it before
        // one that is nearer and before or after them, so that a pointer
        // under the last line of a page stands at that line's end, as in a
        // browser. Of two boxes that hold the point, the one declared later
        // is inside the other or over it.
        if (across > best_across or (across == best_across and along > best_along)) continue;
        best = .{ .index = i, .column = column, .at = at };
        best_along = along;
        best_across = across;
    }
    return best;
}

/// Whether `source` is one of `layer` that a press could find.
fn isShown(source: Source, layer: ?u32) bool {
    if (source.used == .none or (layer != null and source.layer != layer.?)) return false;
    return source.is_turned or (source.visible.w > 0 and source.visible.h > 0);
}

/// The box of `source`, in window coordinates, or where columns broke it, the
/// part of it nearest to `point`, whose column goes in `column`.
fn boxAt(core: *const Core, source: Source, point: Point, column: *?u32) Rect {
    const whole = source.box();
    const tape = &core.views.items(.tape)[source.view];
    const columns = tape.columnScratch() orelse return whole;
    const own = tape.nodes.items(.rect)[source.node];
    var nearest = whole;
    var least_along = std.math.inf(f32);
    var least_across = std.math.inf(f32);
    for (columns.cut.fragmentsOf(source.node)) |fragment| {
        const part: Rect = .{ .x = fragment.rect.x + whole.x - own.x, .y = fragment.rect.y + whole.y - own.y, .w = fragment.rect.w, .h = fragment.rect.h };
        const dx = @max(part.x - point.x, point.x - part.x - part.w, 0);
        const dy = @max(part.y - point.y, point.y - part.y - part.h, 0);
        const along, const across = if (source.mode.isVertical()) .{ dy, dx } else .{ dx, dy };
        // The column whose lines the point is level with comes first.
        if (along > least_along or (along == least_along and across >= least_across)) continue;
        least_along = along;
        least_across = across;
        nearest = part;
        column.* = fragment.column;
    }
    return nearest;
}
