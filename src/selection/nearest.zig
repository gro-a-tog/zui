//! Finds the text that a press or a drag takes: from the innermost element
//! under the pointer that shows any text a person can select, the text in it
//! nearest to the pointer, as browsers find one for a point beside a text.

const std = @import("std");
const css_fragments = @import("../layout/fragments.zig");
const geometry = @import("../geometry.zig");
const hit = @import("../hit.zig");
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
    const first, const end = around(core, point, layer);
    var best: ?Found = null;
    var best_along = std.math.inf(f32);
    var best_across = std.math.inf(f32);
    for (core.selection.sources.items[first..end], first..) |source, i| {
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

/// An element of a view.
const Holder = struct {
    view: u32,
    node: u32,

    /// Whether `source` is inside it.
    fn holds(holder: Holder, core: *const Core, source: Source) bool {
        const views = core.views.slice();
        var view = source.view;
        var node = source.node;
        while (view != holder.view) {
            if (view == Core.root) return false;
            node = views.items(.slot)[view];
            view = views.items(.parent)[view];
        }
        return node >= holder.node and node < views.items(.tape)[view].nodes.items(.end)[holder.node];
    }
};

/// The sources inside the innermost element under `point` that shows one of
/// `layer`, from the first up to the end, or all of them where none is under
/// the point.
fn around(core: *const Core, point: Point, layer: ?u32) [2]usize {
    const sources = core.selection.sources.items;
    var innermost: ?Holder = null;
    var first: usize = 0;
    var before: ?Source = null;
    for (sources, 0..) |source, i| {
        if (!isShown(source, layer)) continue;
        // An element that holds the source before too was looked at then.
        if (holderUnder(core, source, before, point)) |holder| {
            if (innermost == null or !isOver(core, innermost.?, holder)) {
                innermost = holder;
                first = i;
            }
        }
        before = source;
    }
    const holder = innermost orelse return .{ 0, sources.len };
    var end = first + 1;
    while (end < sources.len and holder.holds(core, sources[end])) end += 1;
    return .{ first, end };
}

/// Whether `a` draws over `b`, which was declared after it and is not inside
/// it: only where the stacking contexts of a view say so.
fn isOver(core: *const Core, a: Holder, b: Holder) bool {
    if (a.view != b.view) return false;
    const tape = &core.views.items(.tape)[a.view];
    const positions = tape.positionScratch() orelse return false;
    const rank = positions.rank.items;
    if (rank.len != tape.nodes.len) return false;
    const none = std.math.maxInt(u32);
    return rank[a.node] != none and rank[b.node] != none and rank[a.node] > rank[b.node];
}

/// The innermost element around `source`, itself included, that is under
/// `point`, or null for none and for one that holds `before` too.
fn holderUnder(core: *const Core, source: Source, before: ?Source, point: Point) ?Holder {
    const views = core.views.slice();
    var found: ?Holder = null;
    var at: Holder = .{ .view = source.view, .node = source.node };
    var inside: hit.PointIn = .of(core, at.view, point);
    while (true) {
        if (found == null) if (before) |other| if (at.holds(core, other)) return null;
        const tape = &views.items(.tape)[at.view];
        const nodes = tape.nodes.slice();
        const rect = nodes.items(.rect)[at.node];
        if (inside.element(at.node)) |local| {
            if (found == null) {
                if (local.x >= 0 and local.x < rect.w and local.y >= 0 and local.y < rect.h) found = at;
            } else if (tape.clipOf(at.node)) |clip| {
                // What it cuts away is not under the point.
                const shown = tape.clips.items[clip].rect;
                const seen: Point = .{ .x = local.x + rect.x, .y = local.y + rect.y };
                if (seen.x < shown.x or seen.x >= shown.x + shown.w or seen.y < shown.y or seen.y >= shown.y + shown.h) found = null;
            }
        }
        // What is around an annotation in its paragraph holds the base as well,
        // which is the paragraph's.
        if (found == null and source.annotated != null) return null;
        const parent = nodes.items(.parent)[at.node];
        if (parent != at.node) {
            at.node = parent;
        } else {
            if (at.view == Core.root) return found;
            at = .{ .view = views.items(.parent)[at.view], .node = views.items(.slot)[at.view] };
            inside = .of(core, at.view, point);
        }
    }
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
