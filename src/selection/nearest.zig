//! Finds the text that a press or a drag takes: from the innermost element
//! under the pointer that shows any text a person can select, the text in it
//! nearest to the pointer, as browsers find one for a point beside a text.

const std = @import("std");
const geometry = @import("../geometry.zig");
const hit = @import("../hit.zig");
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

/// Which sources a search looks at.
pub const Wanted = struct {
    /// The layer they are in, or null for every layer.
    layer: ?u32,
    /// Whether a picture that stands in no line is one of them.
    takes_pictures: bool,
};

/// The source for `point`, in window coordinates, among those of `wanted`, or
/// null for none.
pub fn find(core: *const Core, point: Point, wanted: Wanted) ?Found {
    const first, const end = around(core, point, wanted);
    var best: ?Found = null;
    var best_along = std.math.inf(f32);
    var best_across = std.math.inf(f32);
    for (core.selection.sources.items[first..end], first..) |source, i| {
        if (!isShown(source, wanted)) continue;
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

/// Whether `source` is one of `wanted` that shows and can be selected.
fn isShown(source: Source, wanted: Wanted) bool {
    if (source.used == .none or (wanted.layer != null and source.layer != wanted.layer.?)) return false;
    if (source.is_picture and !wanted.takes_pictures) return false;
    return source.is_turned or (source.visible.w > 0 and source.visible.h > 0);
}

/// The sources inside the innermost element under `point` that shows one of
/// `wanted`, from the first up to the end, or all of them where none is under
/// the point.
fn around(core: *const Core, point: Point, wanted: Wanted) [2]usize {
    const sources = core.selection.sources.items;
    var innermost: ?hit.Element = null;
    var first: usize = 0;
    var before: ?Before = null;
    for (sources, 0..) |source, i| {
        if (!isShown(source, wanted)) continue;
        const holder = holderUnder(core, source, before, point);
        if (holder) |found| {
            if (innermost == null or !innermost.?.isOver(core, found)) {
                innermost = found;
                first = i;
            }
        }
        const last_holder = holder orelse if (before) |other| other.holder else null;
        before = .{ .element = .{ .view = source.view, .node = source.node }, .holder = last_holder };
    }
    const holder = innermost orelse return .{ 0, sources.len };
    while (first > 0 and holder.holds(core, .{ .view = sources[first - 1].view, .node = sources[first - 1].node })) first -= 1;
    var end = first + 1;
    while (end < sources.len and holder.holds(core, .{ .view = sources[end].view, .node = sources[end].node })) end += 1;
    return .{ first, end };
}

/// A source that `around` looked at, and the last element it found under the
/// point.
const Before = struct {
    element: hit.Element,
    holder: ?hit.Element,

    /// Whether that search looked at `element`, or found one inside it that
    /// it stopped at.
    fn isPast(before: Before, core: *const Core, element: hit.Element) bool {
        if (!element.holds(core, before.element)) return false;
        const holder = before.holder orelse return true;
        return std.meta.eql(holder, element) or !element.holds(core, holder);
    }
};

/// Whether `point`, in window coordinates, is on what the clips around
/// `source` show of its element.
pub fn isUnder(core: *const Core, source: Source, point: Point) bool {
    const found = holderUnder(core, source, null, point) orelse return false;
    return found.view == source.view and found.node == source.node;
}

/// The innermost element around `source`, itself included, that is under
/// `point`, or null for none and for one that the search for `before` looked
/// at.
fn holderUnder(core: *const Core, source: Source, before: ?Before, point: Point) ?hit.Element {
    const views = core.columns;
    var found: ?hit.Element = null;
    var at: hit.Element = .{ .view = source.view, .node = source.node };
    var inside: hit.PointIn = .of(core, at.view, point);
    while (true) {
        if (found == null) {
            if (before) |other| if (other.isPast(core, at)) return null;
            if (inside.isOnBox(at.node)) {
                found = at;
            } else {
                // What is around an annotation in its paragraph holds the base as
                // well, which is the paragraph's.
                if (source.annotated != null) return null;
                const parent = views.items(.tape)[at.view].nodes.items(.parent)[at.node];
                if (parent != at.node) {
                    at.node = parent;
                    continue;
                }
            }
        }
        const mounted = at.view;
        if (mounted == Core.root) return found;
        at = .{ .view = views.items(.parent)[mounted], .node = views.items(.slot)[mounted] };
        inside = .of(core, at.view, point);
        // What the clips around the view cut away is not under the point.
        if (found != null and !inside.isInSlot(at.node)) {
            if (source.annotated != null) return null;
            found = null;
        }
    }
}

/// The box of `source`, in window coordinates, or where columns broke it, the
/// part of it nearest to `point`, whose column goes in `column`.
fn boxAt(core: *const Core, source: Source, point: Point, column: *?u32) Rect {
    const whole = source.box();
    const tape = &core.columns.items(.tape)[source.view];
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
