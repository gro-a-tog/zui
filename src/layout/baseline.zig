//! Which child of a laid-out flex or grid container gives it its baselines
//! (css-flexbox-1 §8.5, css-grid-2 §10.7).

const std = @import("std");
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const css_position = @import("position.zig");

/// Whether element `n` of `tape` lays out its children as flex or grid
/// items.
pub fn hasItems(tape: *const Tape, n: u32) bool {
    if (tape.nodes.items(.end)[n] == n + 1) return false;
    return switch (css_position.rareLayoutOf(tape, n).display) {
        .flex, .inline_flex => true,
        else => false,
    };
}

fn isGrid(tape: *const Tape, n: u32) bool {
    const found = std.sort.binarySearch(Tape.Grid, tape.grids.items, n, orderGrid) orelse return false;
    return tape.grids.items[found].template != null;
}

/// The item of `container`, which `hasItems`, of laid-out `tape` that has its
/// first baseline, or its last where `is_first` is false: of the top line or
/// the bottom one, an item that aligns by a baseline, or else the one the
/// line starts or ends with, of a column the item at its top or its bottom,
/// and of a grid the first or the last. Null when none is in flow. `rects`
/// holds where the elements from `base` on lie. Out of line, since only a
/// box that a line or a row aligns by its baseline asks.
pub noinline fn edgeItem(tape: *const Tape, rects: []const geometry.Rect, base: u32, container: u32, is_first: bool) ?u32 {
    const layout = tape.nodes.items(.layout)[container];
    const parent = css_position.rareLayoutOf(tape, container);
    const is_lined = layout.direction == .row and !isGrid(tape, container);
    const is_leftward = parent.reverse != parent.is_rtl;
    const takes_first_line = is_first != (parent.wrap == .wrap_reverse);
    const takes_first = is_first != parent.reverse;
    const wanted: style.AlignCross = if (is_first) .baseline else .last_baseline;
    var children: Children = .init(tape, container);
    var previous: ?u32 = null;
    // The two of the line that the walk is in.
    var edge: ?u32 = null;
    var aligned: ?u32 = null;
    while (children.next()) |c| : (previous = c) {
        if (!is_lined) {
            if (takes_first) return c;
            edge = c;
            continue;
        }
        const is_back = if (previous) |p| isBack(rects[p - base], rects[c - base], is_leftward) else false;
        if (is_back and parent.wrap != .nowrap) {
            if (takes_first_line) break;
            edge = null;
            aligned = null;
        }
        if (edge == null or !takes_first) edge = c;
        const alignment = css_position.rareLayoutOf(tape, c).align_self.over(layout.align_cross);
        // The baseline that is asked for goes before the other one.
        if (alignment == wanted or (aligned == null and (alignment == .baseline or alignment == .last_baseline))) aligned = c;
    }
    return aligned orelse edge;
}

/// Whether an item at `rect` starts a line after one at `previous`: it does
/// not lie further along, as an item with no size need not.
fn isBack(previous: geometry.Rect, rect: geometry.Rect, is_leftward: bool) bool {
    if (previous.w == 0) return false;
    return if (is_leftward) rect.x + rect.w >= previous.x + previous.w else rect.x <= previous.x;
}

/// The children of an element that are in flow, in order-modified document
/// order (css-flexbox-1 §5.4), modelled on `std.mem.TokenIterator`.
const Children = struct {
    tape: *const Tape,
    first: u32,
    end: u32,
    current: ?u32 = null,
    /// Whether a child declares an `order`, without which the walk is in
    /// declaration order.
    is_ordered: bool,

    fn init(tape: *const Tape, container: u32) Children {
        const end = tape.nodes.items(.end)[container];
        return .{
            .tape = tape,
            .first = container + 1,
            .end = end,
            .is_ordered = for (tape.rare_layouts.items) |record| {
                if (record.node > container and record.node < end and record.order != 0) break true;
            } else false,
        };
    }

    /// Returns the next child, or null after the last.
    fn next(children: *Children) ?u32 {
        const ends = children.tape.nodes.items(.end);
        var c = if (children.is_ordered) children.first else if (children.current) |current| ends[current] else children.first;
        var best: ?u32 = null;
        while (c < children.end) : (c = ends[c]) {
            if (!children.isInFlow(c)) continue;
            if (!children.is_ordered) {
                best = c;
                break;
            }
            if (children.current) |current| if (!children.isBefore(current, c)) continue;
            if (best == null or children.isBefore(c, best.?)) best = c;
        }
        if (best) |found| children.current = found;
        return best;
    }

    fn isBefore(children: *const Children, a: u32, b: u32) bool {
        const order_a = css_position.rareLayoutOf(children.tape, a).order;
        const order_b = css_position.rareLayoutOf(children.tape, b).order;
        return order_a < order_b or (order_a == order_b and a < b);
    }

    fn isInFlow(children: *const Children, c: u32) bool {
        if (css_position.rareLayoutOf(children.tape, c).display == .none) return false;
        const positions = children.tape.declaredPositions();
        const found = std.sort.binarySearch(Tape.Position, positions, c, orderPosition) orelse return true;
        return !positions[found].position.isOutOfFlow();
    }
};

fn orderGrid(node: u32, record: Tape.Grid) std.math.Order {
    return std.math.order(node, record.node);
}

fn orderPosition(node: u32, record: Tape.Position) std.math.Order {
    return std.math.order(node, record.node);
}
