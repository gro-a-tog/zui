//! The scrollable overflow of the element of a clip (css-overflow-3
//! §scrollable): how far what is inside it reaches right and down, or left
//! and up where a flow starts at the right or at the bottom.

const std = @import("std");
const animation = @import("../animation.zig");
const block = @import("../layout/block.zig");
const css_flows = @import("../layout/flows.zig");
const geometry = @import("../geometry.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const space = @import("../space.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;

/// The corner that a scroll container is measured from, where its content
/// starts. `rect` and `edges` give a box as it stands in a mirror that has
/// that corner at the left and the top.
pub const Corner = struct {
    is_right: bool = false,
    is_bottom: bool = false,

    pub fn rect(corner: Corner, held: Rect) Rect {
        return .{
            .x = if (corner.is_right) -(held.x + held.w) else held.x,
            .y = if (corner.is_bottom) -(held.y + held.h) else held.y,
            .w = held.w,
            .h = held.h,
        };
    }

    pub fn edges(corner: Corner, held: geometry.Edges) geometry.Edges {
        return .{
            .left = if (corner.is_right) held.right else held.left,
            .right = if (corner.is_right) held.left else held.right,
            .top = if (corner.is_bottom) held.bottom else held.top,
            .bottom = if (corner.is_bottom) held.top else held.bottom,
        };
    }
};

/// The left and the top, a `Corner` of no size, as `std.hash_map.AutoContext`
/// is a context, so that what paint measures has no mirror in it.
const Near = struct {
    inline fn rect(_: Near, held: Rect) Rect {
        return held;
    }

    inline fn edges(_: Near, held: geometry.Edges) geometry.Edges {
        return held;
    }
};

/// The size of the scrollable overflow of clip `index` of `tape`, a scroll
/// container whose padding box is `inner`, by the last layout, from the corner
/// of `inner`, which it covers. `scale` is how many device pixels make one
/// pixel of layout.
pub inline fn contentOf(tape: *const Tape, index: u32, inner: Rect, scale: f32) geometry.Size {
    const nodes = tape.nodes.slice();
    const clip = &tape.clips.items[index];
    const n = clip.node;
    const ends = nodes.items(.end);
    const rects = nodes.items(.rect);
    const padding = nodes.items(.layout)[n].padding;
    const widths = nodes.items(.paint)[n].border_widths;
    var laid: Point = .{ .x = inner.x, .y = inner.y };
    var child = n + 1;
    while (child < ends[n]) : (child = ends[child]) {
        // The layout's padding holds the border, which is outside the
        // clip.
        laid.x = @max(laid.x, rects[child].x + rects[child].w + padding.right - widths.right);
        laid.y = @max(laid.y, rects[child].y + rects[child].h + padding.bottom - widths.bottom);
    }
    const port_far: Point = .{ .x = inner.x + inner.w, .y = inner.y + inner.h };
    if (isRare(tape, clip.scroll, laid, port_far)) return rareContentOf(tape, index, inner, scale, laid);
    var far = farther(port_far, laid);
    if (clip.list) |list| {
        far.y = @max(far.y, rowsBottom(list, inner, padding, widths));
    } else if (reachPast(rects[n + 1 .. ends[n]], far)) {
        far = farther(far, farCornerInside(tape, index, .{ .x = inner.x, .y = inner.y }));
    }
    return .{ .w = far.x - inner.x, .h = far.y - inner.y };
}

/// Whether a scroll container of `tape` whose children reach `laid`, with its
/// padding past them, may hold margins that reach past `far` where `scroll`
/// moves them, or positions or transforms.
inline fn isRare(tape: *const Tape, scroll: style.Scroll, laid: Point, far: Point) bool {
    const scratch = tape.layout_scratch orelse return false;
    if (tape.declaredTransforms().len != 0 or scratch.apart.has_modes or scratch.apart.has_origins) return true;
    if (scratch.position) |positions| if (positions.records.items.len != 0) return true;
    return hasMarginPast(tape, scroll, laid, far);
}

/// Whether the margins of what reaches `laid` in `tape` may reach past `far`
/// where `scroll` moves them.
fn hasMarginPast(tape: *const Tape, scroll: style.Scroll, laid: Point, far: Point) bool {
    if (tape.rare_layouts.items.len == 0) return false;
    const longest = tape.layout_scratch.?.end_margin orelse findEndMargin(tape);
    return (scroll.isHorizontal() and laid.x + longest >= far.x + 1) or (scroll.isVertical() and laid.y + longest >= far.y + 1);
}

/// The longest margin to the right of an element of `tape` or below it, zero
/// for a negative one and infinity for one that waits for layout, or minus
/// infinity where no element has one. Keeps it until the next layout.
noinline fn findEndMargin(tape: *const Tape) f32 {
    const scratch = tape.layout_scratch.?;
    var longest = -std.math.inf(f32);
    for (tape.rare_layouts.items) |*record| {
        for ([2]style.Length{ record.margin.right, record.margin.bottom }) |margin| {
            if (margin == .auto or margin.isZero()) continue;
            longest = @max(longest, if (margin == .fixed) @max(margin.fixed, 0) else std.math.inf(f32));
        }
        if (record.lengths != Tape.RareLayout.none and scratch.lengths.items[record.lengths].calculations.margin.isAny()) longest = std.math.inf(f32);
    }
    scratch.end_margin = longest;
    return longest;
}

/// `contentOf` for a scroll container that `isRare`, whose children reach
/// `laid` with its padding past them.
noinline fn rareContentOf(tape: *const Tape, index: u32, inner: Rect, scale: f32, laid: Point) geometry.Size {
    const nodes = tape.nodes.slice();
    const clip = &tape.clips.items[index];
    const n = clip.node;
    const ends = nodes.items(.end);
    const rects = nodes.items(.rect);
    const padding = nodes.items(.layout)[n].padding;
    const widths = nodes.items(.paint)[n].border_widths;
    if (tape.layout_scratch.?.scrolls()) |scrolls| {
        // Layout asks a tape without such a record nothing of its containers.
        if (tape.rare_layouts.items.len == 0) scrolls.forget(clip);
        if (scrolls.contentOf(n)) |held| return .{ .w = @max(held.w, inner.w), .h = @max(held.h, inner.h) };
    }
    const flow: Flow = .init(tape, scale);
    const near: Point = .{ .x = inner.x, .y = inner.y };
    const is_moved = hasMoved(tape, n);
    var far: Point = .{ .x = inner.x + inner.w, .y = inner.y + inner.h };
    if (hasMarginPast(tape, clip.scroll, laid, far) or flow.isPlacedInside(n)) {
        const end = flow.end(n, Near{});
        // Every edge stands on a device pixel, so the margin after one may end
        // less than a pixel past the box that was made to hold it.
        if (end.x + padding.right - widths.right >= far.x + 1) far.x = end.x + padding.right - widths.right;
        if (end.y + padding.bottom - widths.bottom >= far.y + 1) far.y = end.y + padding.bottom - widths.bottom;
    } else {
        far = farther(far, laid);
    }
    if (clip.list) |list| {
        far.y = @max(far.y, rowsBottom(list, inner, padding, widths));
    } else if (is_moved or reachPast(rects[n + 1 .. ends[n]], far)) {
        far = farther(far, farCornerInside(tape, index, near));
    }
    return sizeTo(near, farther(far, farCornerOut(tape, n, near, if (is_moved) nowhere else far, Near{})));
}

fn sizeTo(near: Point, far: Point) geometry.Size {
    return .{ .w = far.x - near.x, .h = far.y - near.y };
}

/// The far corner of the boxes out of flow whose containing block is element
/// `n` or a box inside it, as far as no clip inside `n` cuts them, those left
/// out that end short of `far`.
fn farCornerOut(tape: *const Tape, n: u32, near: Point, far: Point, corner: anytype) Point {
    var reached = near;
    const positions = tape.positionScratch() orelse return reached;
    if (positions.records.items.len == 0) return reached;
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const outs = positions.outs.items;
    for (outs[std.sort.upperBound(u32, outs, n, orderNode)..]) |out| {
        if (out >= ends[n]) break;
        const placed = positions.positionOf(out);
        if (placed != .absolute and placed != .fixed) continue;
        if (!reachPast(nodes.items(.rect)[out..ends[out]], far)) continue;
        const limit = limitOut(tape, positions, n, out, corner) orelse continue;
        if (position.isInContained(tape, out, n)) continue;
        const own = farCorner(tape, n, out, out, near, corner);
        reached = farther(reached, .{ .x = @min(own.x, limit.x), .y = @min(own.y, limit.y) });
    }
    return reached;
}

/// How far from `corner` the clips inside element `n` let what is in `out` be
/// seen, a box out of flow, or null for one that such a clip cuts at its box or
/// that `n` does not hold: one of the containing blocks from `out` up is
/// around `n`.
fn limitOut(tape: *const Tape, positions: *const position.Scratch, n: u32, out: u32, corner: anytype) ?Point {
    const parents = tape.nodes.items(.parent);
    var limit: Point = .{ .x = std.math.inf(f32), .y = std.math.inf(f32) };
    var at = out;
    while (true) {
        const placed = positions.positionOf(at);
        at = if (placed.isOutOfFlow()) position.containerAround(positions, tape, at, placed) orelse return null else parents[at];
        if (at <= n) return if (at == n) limit else null;
        const clip = &tape.clips.items[tape.clipOf(at) orelse continue];
        if (clip.edge.kind != .margin and !clip.edge.isOpen()) return null;
        const own = clipLimit(tape, n, clip, corner) orelse return null;
        limit = .{ .x = @min(limit.x, own.x), .y = @min(limit.y, own.y) };
    }
}

/// How far past its padding box the margin boxes of what element `n` of
/// `tape` holds in flow reach, with its padding around them, away from
/// `corner`, in the flow of `n`, which the tape is in.
pub noinline fn flowPast(tape: *const Tape, n: u32, corner: Corner, scale: f32) Point {
    const nodes = tape.nodes.slice();
    const flow: Flow = .init(tape, scale);
    const inner = position.paddingBoxOf(tape, n);
    const port = corner.rect(inner);
    const padding = corner.edges(nodes.items(.layout)[n].padding);
    const widths = corner.edges(nodes.items(.paint)[n].border_widths);
    var far = flow.end(n, corner);
    far.x += padding.right - widths.right;
    far.y += padding.bottom - widths.bottom;
    if (tape.clipOf(n)) |index| if (tape.clips.items[index].list) |list| {
        if (!corner.is_bottom) far.y = @max(far.y, rowsBottom(list, inner, padding, widths));
    };
    // Every edge stands on a device pixel, as above.
    const past: Point = .{ .x = far.x - port.x - port.w, .y = far.y - port.y - port.h };
    return .{ .x = if (past.x >= 1) past.x else 0, .y = if (past.y >= 1) past.y else 0 };
}

/// How far past the padding box of clip `index` of `tape`, which is on screen,
/// everything inside its element reaches away from `corner`, where transforms
/// draw it. It scrolls `before` past the corner, and to no box that ends short
/// of that.
pub noinline fn insidePast(tape: *const Tape, index: u32, corner: Corner, before: Point) Point {
    const n = tape.clips.items[index].node;
    const port = corner.rect(position.paddingBoxOf(tape, n));
    const near: Point = .{ .x = port.x - before.x, .y = port.y - before.y };
    const far = farther(
        farCorner(tape, n, n + 1, n, near, corner),
        farCornerOut(tape, n, near, nowhere, corner),
    );
    return .{ .x = @max(far.x - port.x - port.w, 0), .y = @max(far.y - port.y - port.h, 0) };
}

/// How far the margin boxes of what element `n` of `tape` holds in flow start
/// before its content box, seen from `corner`, in the flow of `n`, which the
/// tape is in.
pub noinline fn flowBefore(tape: *const Tape, n: u32, corner: Corner, scale: f32) Point {
    const flow: Flow = .init(tape, scale);
    const box = corner.rect(flow.rects[n]);
    const padding = corner.edges(flow.layouts[n].padding);
    const start: Point = .{ .x = box.x + padding.left, .y = box.y + padding.top };
    const width = flow.contentWidth(n);
    const stacks = position.isBlockContainer(tape, n);
    // The margins above the first block that has an edge.
    var pending: block.Strut = .empty;
    var is_below = false;
    var before: Point = .{};
    var children: Children = .of(flow, n);
    while (children.next()) |child| {
        const rect = corner.rect(flow.restRect(child.node));
        const margin = corner.edges(position.marginOf(tape, child.record, width));
        var top = margin.top;
        if (stacks and child.record.float == .none) {
            if (is_below) continue;
            if (flow.collapsesThrough(child)) {
                pending.join(flow.marginsThrough(child.node, width));
                continue;
            }
            is_below = true;
            pending.join(flow.marginsAbove(child, margin.top));
            top = pending.collapsed();
        }
        before = farther(before, .{ .x = start.x - rect.x + margin.left, .y = start.y - rect.y + top });
    }
    return before;
}

/// How much higher the lines of the paragraph at element `n` of `tape` are than
/// its content box, or null for an element that is none.
pub fn linesPast(tape: *const Tape, n: u32) ?f32 {
    const paragraphs = tape.paragraphScratch() orelse return null;
    const kept = &paragraphs.kept.items[paragraphs.paragraphOfNode(n) orelse return null];
    const nodes = tape.nodes.slice();
    const padding = nodes.items(.layout)[n].padding;
    return @max(kept.lines.size.h / kept.shaped.scale - (nodes.items(.rect)[n].h - padding.top - padding.bottom), 0);
}

/// The padding box `inner` of element `n` of `tape`, a scroll container, with
/// the margin boxes of its children in flow where they stand before positions
/// and transforms move them, and its padding around those: what a box that it
/// holds has to stand in where that has a default anchor (css-position-4
/// §scrollable-containing-block).
pub noinline fn flowRectOf(tape: *const Tape, n: u32, inner: Rect, scale: f32) Rect {
    const nodes = tape.nodes.slice();
    const padding = nodes.items(.layout)[n].padding;
    const widths = nodes.items(.paint)[n].border_widths;
    const flow: Flow = .init(tape, scale);
    const width = flow.contentWidth(n);
    var far = flow.end(n, Near{});
    if (tape.clipOf(n)) |index| if (tape.clips.items[index].list) |list| {
        far.y = @max(far.y, rowsBottom(list, inner, padding, widths) - padding.bottom + widths.bottom);
    };
    var near: Point = .{ .x = inner.x - widths.left + padding.left, .y = inner.y - widths.top + padding.top };
    var children: Children = .of(flow, n);
    while (children.next()) |child| {
        const rect = flow.restRect(child.node);
        const margin = position.marginOf(tape, child.record, width);
        near = .{ .x = @min(near.x, rect.x - margin.left), .y = @min(near.y, rect.y - margin.top) };
    }
    return scene.hull(inner, .{
        .x = near.x - padding.left + widths.left,
        .y = near.y - padding.top + widths.top,
        .w = far.x + padding.right - widths.right - near.x + padding.left - widths.left,
        .h = far.y + padding.bottom - widths.bottom - near.y + padding.top - widths.top,
    });
}

/// Where the rows of virtual list `list` end with the padding below them, for
/// a container whose padding box is `inner`. It holds every row, declared or
/// not.
pub fn rowsBottom(list: Tape.List, inner: Rect, padding: geometry.Edges, widths: geometry.Edges) f32 {
    const rows = @as(f32, @floatFromInt(list.count)) * list.row_height;
    return inner.y - widths.top + padding.top + rows + padding.bottom - widths.bottom;
}

fn farther(a: Point, b: Point) Point {
    return .{ .x = @max(a.x, b.x), .y = @max(a.y, b.y) };
}

fn orderNode(key: u32, item: u32) std.math.Order {
    return std.math.order(key, item);
}

/// Whether one of `rects` reaches past `far`. The one pass over what a scroll
/// container holds has no branch in it, so that a long page pays a few
/// instructions for each box.
fn reachPast(rects: []const Rect, far: Point) bool {
    const limit: @Vector(2, f32) = .{ far.x, far.y };
    var is_past: @Vector(2, bool) = @splat(false);
    for (rects) |rect| {
        const corner: @Vector(2, f32) = .{ rect.x, rect.y };
        const size: @Vector(2, f32) = .{ rect.w, rect.h };
        is_past = is_past | (corner + size > limit);
    }
    return @reduce(.Or, is_past);
}

/// The children of a scroll container in flow, whose margin boxes its
/// padding goes around (css-overflow-3 §scrollable).
const Flow = struct {
    tape: *const Tape,
    kinds: []const Tape.Kind,
    ends: []const u32,
    layouts: []const Tape.Layout,
    rects: []const Rect,
    /// What layout keeps of the elements that position themselves, or null
    /// for a tape that declares none now.
    positions: ?*const position.Scratch,
    scale: f32,

    fn init(tape: *const Tape, scale: f32) Flow {
        const nodes = tape.nodes.slice();
        const positions: ?*const position.Scratch = if (tape.positionScratch()) |scratch|
            if (scratch.records.items.len != 0) scratch else null
        else
            null;
        return .{
            .tape = tape,
            .kinds = nodes.items(.kind),
            .ends = nodes.items(.end),
            .layouts = nodes.items(.layout),
            .rects = nodes.items(.rect),
            .positions = positions,
            .scale = scale,
        };
    }

    /// The far corner of the margin boxes of the children of `n` in flow, seen
    /// from `corner`, where they stand before their positions and transforms
    /// move them.
    fn end(flow: Flow, n: u32, corner: anytype) Point {
        const own = position.rareLayoutOf(flow.tape, n);
        const stacks = position.isBlockContainer(flow.tape, n);
        const width = flow.contentWidth(n);
        const box = corner.rect(flow.rects[n]);
        const padding = corner.edges(flow.layouts[n].padding);
        const content_top = box.y + padding.top;
        var far: Point = .{ .x = box.x, .y = content_top };
        // The bottom edge of the last block that has one, and the margins of
        // those after it, which meet its own.
        var edge = content_top;
        var last: ?Child = null;
        var pending: block.Strut = .empty;
        const lines_right: ?f32 = if (linesSpan(flow.tape, n)) |span|
            if (css_flows.Lines.of(flow.tape, n).isPlain()) box.x + padding.left + span.from(corner, width) else box.x
        else
            null;
        if (lines_right) |right| far.x = @max(far.x, right);
        var children: Children = .of(flow, n);
        while (children.next()) |child| {
            const rect = corner.rect(flow.restRect(child.node));
            // The margins of an inline box are in its lines, and make them no
            // higher.
            if (lines_right != null and (flow.kinds[child.node] == .text or child.record.display.isInlineBox())) {
                far.y = @max(far.y, rect.y + rect.h);
                continue;
            }
            const margin = corner.edges(position.marginOf(flow.tape, child.record, width));
            far.x = @max(far.x, rect.x + rect.w + margin.right);
            if (!stacks or child.record.float != .none) {
                far.y = @max(far.y, rect.y + rect.h + margin.bottom);
            } else if (flow.collapsesThrough(child)) {
                pending.join(flow.marginsThrough(child.node, width));
            } else {
                edge = rect.y + rect.h;
                far.y = @max(far.y, edge);
                last = child;
                pending = .empty;
            }
        }
        if (stacks and !own.contain.trims_end) {
            if (last) |lowest| pending.join(flow.marginsBelow(lowest, position.marginOf(flow.tape, lowest.record, width).bottom));
            far.y = @max(far.y, edge + pending.collapsed());
        }
        return far;
    }

    /// Whether an element inside `n` has a position of its own.
    fn isPlacedInside(flow: Flow, n: u32) bool {
        const positions = flow.positions orelse return false;
        const records = positions.records.items;
        const next = std.sort.upperBound(Tape.Position, records, n, orderPosition);
        return next < records.len and records[next].node < flow.ends[n];
    }

    fn contentWidth(flow: Flow, n: u32) f32 {
        const padding = flow.layouts[n].padding;
        return @max(flow.rects[n].w - padding.left - padding.right, 0);
    }

    /// The rectangle of element `n` where layout put it, before a relative
    /// position moved it.
    fn restRect(flow: Flow, n: u32) Rect {
        var rect = flow.rects[n];
        const positions = flow.positions orelse return rect;
        const by = position.insetShiftOf(positions, flow.tape, n, flow.scale);
        rect.x -= by.x;
        rect.y -= by.y;
        return rect;
    }

    /// The margins that meet at the bottom edge of block `child`, whose own
    /// is `margin`: with it, those of its last children, where nothing stands
    /// between them and that edge (CSS 2.2 §8.3.1).
    fn marginsBelow(flow: Flow, child: Child, margin: f32) block.Strut {
        var strut: block.Strut = .of(margin);
        var at = child;
        while (flow.isOpenBelow(at)) {
            const width = flow.contentWidth(at.node);
            var pending: block.Strut = .empty;
            var last: ?Child = null;
            var children: Children = .of(flow, at.node);
            while (children.next()) |inner| {
                if (inner.record.float != .none) continue;
                if (flow.collapsesThrough(inner)) {
                    pending.join(flow.marginsThrough(inner.node, width));
                } else {
                    last = inner;
                    pending = .of(position.marginOf(flow.tape, inner.record, width).bottom);
                }
            }
            const lowest = last orelse break;
            // A minimum that makes the box taller than its content keeps the
            // two apart.
            const rect = flow.restRect(lowest.node);
            if (flow.rects[at.node].y + flow.rects[at.node].h - rect.y - rect.h >= 1) break;
            strut.join(pending);
            at = lowest;
        }
        return strut;
    }

    /// The margins that meet at the top edge of block `child`, whose own is
    /// `margin`: with it, those of its first children, where nothing stands
    /// between them and that edge (CSS 2.2 §8.3.1).
    fn marginsAbove(flow: Flow, child: Child, margin: f32) block.Strut {
        var strut: block.Strut = .of(margin);
        var at = child;
        while (flow.isBlockInContext(at) and flow.layouts[at.node].padding.top == 0) {
            const width = flow.contentWidth(at.node);
            var children: Children = .of(flow, at.node);
            at = while (children.next()) |inner| {
                if (inner.record.float != .none) continue;
                if (!flow.collapsesThrough(inner)) break inner;
                strut.join(flow.marginsThrough(inner.node, width));
            } else break;
            strut.add(position.marginOf(flow.tape, at.record, width).top);
        }
        return strut;
    }

    /// Whether the margins below the last child of `child` may meet its own:
    /// its height is of its content, no padding or border stands below it, and
    /// it starts no formatting context.
    fn isOpenBelow(flow: Flow, child: Child) bool {
        const layout = &flow.layouts[child.node];
        return flow.isBlockInContext(child) and layout.padding.bottom == 0 and layout.height != .fixed;
    }

    /// Whether the margins above and below block `child` meet through it, as
    /// those of an empty box do.
    fn collapsesThrough(flow: Flow, child: Child) bool {
        const layout = &flow.layouts[child.node];
        return flow.rects[child.node].h == 0 and layout.padding.top == 0 and layout.padding.bottom == 0 and flow.isBlockInContext(child);
    }

    fn isBlockInContext(flow: Flow, child: Child) bool {
        const record = child.record;
        return flow.kinds[child.node] == .box and record.isInContext(flow.layouts[child.node].scroll) and
            record.contain.size == .none and !record.isDerived() and position.isBlockContainer(flow.tape, child.node);
    }

    /// The margins of `n` and of everything in flow inside it, which meet
    /// where they all collapse through. `width` is what a percentage of the
    /// margins of `n` is of, and of theirs, since none has padding.
    fn marginsThrough(flow: Flow, n: u32, width: f32) block.Strut {
        var strut: block.Strut = .empty;
        var at = n;
        while (at < flow.ends[n]) {
            const record = position.rareLayoutOf(flow.tape, at);
            const child: Child = .{ .node = at, .record = &record };
            if (!flow.isInFlow(child) or record.float != .none) {
                at = flow.ends[at];
                continue;
            }
            const margin = position.marginOf(flow.tape, &record, width);
            strut.add(margin.top);
            strut.add(margin.bottom);
            at += 1;
        }
        return strut;
    }

    fn isInFlow(flow: Flow, child: Child) bool {
        if (child.record.display == .none) return false;
        const positions = flow.positions orelse return true;
        return !positions.positionOf(child.node).isOutOfFlow();
    }
};

const Child = struct {
    node: u32,
    /// What it declares, or `undeclared`.
    record: *const Tape.RareLayout,
};

const undeclared: Tape.RareLayout = .{ .node = Tape.RareLayout.none };

/// The boxes in flow that `n` holds, past the elements that make none.
const Children = struct {
    flow: Flow,
    index: u32,
    end: u32,
    /// The rare layout records from the first that `index` has not passed.
    records: []const Tape.RareLayout,

    fn of(flow: Flow, n: u32) Children {
        const records = flow.tape.rare_layouts.items;
        return .{ .flow = flow, .index = n + 1, .end = flow.ends[n], .records = records[std.sort.upperBound(Tape.RareLayout, records, n, orderRareLayout)..] };
    }

    fn next(children: *Children) ?Child {
        const flow = children.flow;
        while (children.index < children.end) {
            const n = children.index;
            while (children.records.len != 0 and children.records[0].node < n) children.records = children.records[1..];
            const is_declared = children.records.len != 0 and children.records[0].node == n;
            const child: Child = .{ .node = n, .record = if (is_declared) &children.records[0] else &undeclared };
            if (child.record.display == .contents) {
                children.index += 1;
                continue;
            }
            children.index = flow.ends[n];
            if (flow.isInFlow(child)) return child;
        }
        return null;
    }
};

/// The far corner of the boxes in flow inside the element of clip `index`
/// of `tape`, as far as no clip inside it cuts them, which add to its
/// scrollable overflow. What stands past the edges of a box with layout
/// containment is ink and adds none (css-contain-2 §containment-layout), and
/// neither does a box that ends above or to the left of `near`, the corner of
/// the element's padding box, which no scrolling reaches (css-overflow-3
/// §unreachable-scrollable-overflow-region).
pub noinline fn farCornerInside(tape: *const Tape, index: u32, near: Point) Point {
    const n = tape.clips.items[index].node;
    return farCorner(tape, n, n + 1, n, near, Near{});
}

/// The far corner of element `root` and the boxes in its flow, from element
/// `begin` on, all inside `around`, in whose plane it is, that end past `near`
/// both ways, seen from `corner`.
fn farCorner(tape: *const Tape, around: u32, begin: u32, root: u32, near: Point, corner: anytype) Point {
    return if (hasMoved(tape, around)) farCornerOf(true, tape, around, begin, root, near, corner) else farCornerOf(false, tape, around, begin, root, near, corner);
}

noinline fn farCornerOf(comptime moves: bool, tape: *const Tape, around: u32, begin: u32, root: u32, near: Point, corner: anytype) Point {
    const nodes = tape.nodes.slice();
    const ends = nodes.items(.end);
    const rects = nodes.items(.rect);
    const clips = tape.clips.items;
    const positions = if (tape.positionScratch()) |scratch|
        if (scratch.records.items.len != 0 and scratch.outs.items.len != 0) scratch else null
    else
        null;
    var reach: Reach(@TypeOf(corner)) = .{ .corner = corner, .near = near, .far = if (@TypeOf(corner) == Near) .{} else near };
    var map: ?space.Homography = null;
    var next = std.sort.lowerBound(Tape.Clip, clips, begin, orderClip);
    // A box with containment keeps a record of its transform.
    var transforms: []const Tape.Transform = tape.declaredTransforms();
    // The first text of a paragraph is as high as its lines. The area that
    // the glyphs of each run take on them is ink, and it holds the white space
    // that hangs at the end of one.
    const kinds = nodes.items(.kind);
    var lines_end: u32 = 0;
    // Where what `map` moves ends.
    var map_end: u32 = 0;
    const end = ends[root];
    var at = begin;
    while (at < end) {
        if (positions) |scratch| if (at != root and scratch.positionOf(at).isOutOfFlow()) {
            at = ends[at];
            continue;
        };
        while (transforms.len != 0 and transforms[0].node < at) transforms = transforms[1..];
        const is_declared = transforms.len != 0 and transforms[0].node == at;
        if (moves and (at >= map_end or (is_declared and isMoving(tape, &transforms[0])))) {
            const moved: Moved = .of(tape, around, at);
            map = moved.map;
            map_end = moved.end;
        }
        if (kinds[at] == .text) {
            defer at += 1;
            if (at < lines_end) continue;
            var rect = rects[at];
            if (tape.texts.items[nodes.items(.payload)[at]].max_lines == Tape.paragraph_lines) {
                const paragraph = nodes.items(.parent)[at];
                lines_end = ends[paragraph];
                rect = linesRect(tape, paragraph, rect);
            }
            reach.add(if (moves) map else null, rect);
            continue;
        }
        // A box with no area adds none.
        if (rects[at].w > 0 and rects[at].h > 0) reach.add(if (moves) map else null, rects[at]);
        while (next < clips.len and clips[next].node < at) next += 1;
        const is_cut = next < clips.len and clips[next].node == at;
        if (is_cut and !clips[next].edge.isPlain()) {
            const past = farCornerPast(tape, @intCast(next), if (moves and map != null) nowhere else near, corner);
            const box = corner.rect(rects[at]);
            reach.add(if (moves) map else null, corner.rect(.{ .x = box.x, .y = box.y, .w = past.x - box.x, .h = past.y - box.y }));
        }
        const is_contained = is_declared and transforms[0].is_contained;
        at = if (is_cut or (is_contained and position.isLayoutContained(tape, at))) ends[at] else at + 1;
    }
    return reach.far;
}

/// A corner that every box ends past.
const nowhere: Point = .{ .x = -std.math.inf(f32), .y = -std.math.inf(f32) };

/// How far from `corner` the rectangles that end past `near` reach.
fn Reach(comptime From: type) type {
    return struct {
        corner: From,
        near: Point,
        far: Point,

        /// Adds `rect`, which `map` draws elsewhere, or null where it stands.
        inline fn add(reach: *@This(), map: ?space.Homography, rect: Rect) void {
            const seen = reach.corner.rect(if (map) |moved| rectDrawn(moved, rect) orelse return else rect);
            const drawn: Point = .{ .x = seen.x + seen.w, .y = seen.y + seen.h };
            if (drawn.x > reach.near.x and drawn.y > reach.near.y) reach.far = farther(reach.far, drawn);
        }
    };
}

/// The box around `rect` as `map` draws it, or null where that has no area.
fn rectDrawn(map: space.Homography, rect: Rect) ?Rect {
    const near, const far = cornersDrawn(map, rect);
    return if (far.x > near.x and far.y > near.y) .{ .x = near.x, .y = near.y, .w = far.x - near.x, .h = far.y - near.y } else null;
}

/// The box around `rect` of element `n` of `tape`, as the transforms of that
/// and of the elements around it inside `around` draw it in the plane of
/// `around`.
pub noinline fn drawnRect(tape: *const Tape, around: u32, n: u32, rect: Rect) Rect {
    if (tape.declaredTransforms().len == 0) return rect;
    const moved: Moved = .of(tape, around, n);
    const near, const far = cornersDrawn(moved.map orelse return rect, rect);
    if (far.x < near.x or far.y < near.y) return .{ .x = rect.x, .y = rect.y };
    return .{ .x = near.x, .y = near.y, .w = far.x - near.x, .h = far.y - near.y };
}

/// The near and the far corner of the box around `rect` as `map` draws it. A
/// corner behind the eye of a perspective adds none.
inline fn cornersDrawn(map: space.Homography, rect: Rect) [2]Point {
    var near: Point = .{ .x = std.math.inf(f32), .y = std.math.inf(f32) };
    var far: Point = .{ .x = -std.math.inf(f32), .y = -std.math.inf(f32) };
    for ([4]Point{
        .{ .x = rect.x, .y = rect.y },
        .{ .x = rect.x + rect.w, .y = rect.y },
        .{ .x = rect.x, .y = rect.y + rect.h },
        .{ .x = rect.x + rect.w, .y = rect.y + rect.h },
    }) |corner| {
        const x, const y, const w = map.apply(corner.x, corner.y);
        if (!(w > 0)) continue;
        near = .{ .x = @min(near.x, x / w), .y = @min(near.y, y / w) };
        far = .{ .x = @max(far.x, x / w), .y = @max(far.y, y / w) };
    }
    return .{ near, far };
}

/// What draws an element elsewhere than layout put it, in the plane of an
/// element around it.
const Moved = struct {
    /// Null for an element that no transform moves.
    map: ?space.Homography,
    /// Where what the innermost of its transforms moves ends.
    end: u32,

    /// The transforms of `n` and of the elements around it inside `around`,
    /// each drawn into the plane of its parent (css-transforms-2
    /// §3d-transform-rendering).
    fn of(tape: *const Tape, around: u32, n: u32) Moved {
        const nodes = tape.nodes.slice();
        const parents = nodes.items(.parent);
        const declared = tape.declaredTransforms();
        var matrix: ?space.Mat4 = null;
        var end: u32 = std.math.maxInt(u32);
        var at = n;
        while (at != around) : (at = parents[at]) {
            if (tape.transformOf(at)) |found| if (isMoving(tape, &declared[found])) {
                const pivot = declared[found].origin.in(animation.referenceBox(tape, &declared[found]));
                const own = animation.restOf(tape, &declared[found]).about(pivot);
                if (matrix == null) end = nodes.items(.end)[at];
                matrix = if (matrix) |inside| own.times(inside) else own;
            };
            const inside = matrix orelse continue;
            const holder = if (tape.transformOf(parents[at])) |found| declared[found] else {
                matrix = inside.flattened();
                continue;
            };
            const seen = if (holder.perspective) |distance|
                space.Mat4.perspective(@max(distance, 1)).about(holder.perspective_origin.in(nodes.items(.rect)[holder.node])).times(inside)
            else
                inside;
            matrix = if (holder.style == .preserve_3d) seen else seen.flattened();
        }
        return .{ .map = if (matrix) |total| .of(total) else null, .end = end };
    }
};

/// Whether a transform moves something inside element `n` of `tape`.
fn hasMoved(tape: *const Tape, n: u32) bool {
    const transforms = tape.declaredTransforms();
    if (transforms.len == 0 or css_flows.frameOf(tape).isVertical()) return false;
    const end = tape.nodes.items(.end)[n];
    for (transforms[std.sort.lowerBound(Tape.Transform, transforms, n + 1, orderTransform)..]) |*declared| {
        if (declared.node >= end) return false;
        if (isMoving(tape, declared)) return true;
    }
    return false;
}

/// Whether the element whose 3D record is `declared` declares a transform
/// that applies to it. Where a transition or an animation of one has it for a
/// while adds nothing.
fn isMoving(tape: *const Tape, declared: *const Tape.Transform) bool {
    return (declared.matrix != null or declared.individual.isSet()) and !scene.isUntransformable(tape, declared.node);
}

fn orderPosition(node: u32, placed: Tape.Position) std.math.Order {
    return std.math.order(node, placed.node);
}

fn orderRareLayout(node: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(node, record.node);
}

fn orderTransform(node: u32, transform: Tape.Transform) std.math.Order {
    return std.math.order(node, transform.node);
}

fn orderClip(node: u32, clip: Tape.Clip) std.math.Order {
    return std.math.order(node, clip.node);
}

/// `rect`, that of the first text of the paragraph at element `n` of `tape`,
/// as long as the longest of its lines, which run in their own flow.
pub fn linesRect(tape: *const Tape, n: u32, rect: Rect) Rect {
    const span = linesSpan(tape, n) orelse return .{ .x = rect.x, .y = rect.y, .w = 0, .h = rect.h };
    const nodes = tape.nodes.slice();
    const box = nodes.items(.rect)[n];
    const padding = nodes.items(.layout)[n].padding;
    const lines: css_flows.Lines = .of(tape, n);
    if (lines.isPlain()) return .{ .x = box.x + padding.left + span.start, .y = rect.y, .w = span.end - span.start, .h = rect.h };
    const size = lines.frame.sizeOf(.{ .w = box.w, .h = box.h });
    var own = css_flows.rectBetween(.{ .x = rect.x - box.x, .y = rect.y - box.y, .w = rect.w, .h = rect.h }, lines.frame, lines.mode, size);
    own.x = lines.mode.flowEdges(lines.frame.edgesOf(padding)).left + span.start;
    own.w = span.end - span.start;
    const turned = css_flows.rectBetween(own, lines.mode, lines.frame, size);
    return .{ .x = turned.x + box.x, .y = turned.y + box.y, .w = turned.w, .h = turned.h };
}

/// Where the lines of a paragraph start and end along its content box, from
/// the left of that.
const Span = struct {
    start: f32,
    end: f32,

    /// How far the lines reach from the side of a content box `width` wide that
    /// `corner` has.
    fn from(span: Span, corner: anytype, width: f32) f32 {
        const seen = corner.rect(.{ .x = span.start, .y = 0, .w = span.end - span.start, .h = 0 });
        const box = corner.rect(.{ .x = 0, .y = 0, .w = width, .h = 0 });
        return seen.x + seen.w - box.x;
    }
};

/// The `Span` of the paragraph at element `n` of `tape`, or null for an
/// element that is none.
fn linesSpan(tape: *const Tape, n: u32) ?Span {
    const paragraphs = tape.paragraphScratch() orelse return null;
    const kept = &paragraphs.kept.items[paragraphs.paragraphOfNode(n) orelse return null];
    var span: Span = .{ .start = 0, .end = 0 };
    for (kept.lines.lines.items) |line| {
        span.start = @min(span.start, line.offset);
        span.end = @max(span.end, line.offset + line.width);
    }
    return .{ .start = span.start / kept.shaped.scale, .end = span.end / kept.shaped.scale };
}

/// The far corner, seen from `corner`, that clip `index` of `tape`, whose edge
/// is another than its element's padding edge, leaves of what is inside it, for
/// boxes that end past `near`.
noinline fn farCornerPast(tape: *const Tape, index: u32, near: Point, corner: anytype) Point {
    const clip = &tape.clips.items[index];
    const n = clip.node;
    const limit = clipLimit(tape, n, clip, corner) orelse return if (@TypeOf(corner) == Near) .{} else near;
    const far = farCorner(tape, n, n + 1, n, near, corner);
    return .{ .x = @min(far.x, limit.x), .y = @min(far.y, limit.y) };
}

/// How far from `corner` `clip` lets what is inside it be seen, in the plane of
/// element `around`, or null for one that cuts all of it away.
fn clipLimit(tape: *const Tape, around: u32, clip: *const Tape.Clip, corner: anytype) ?Point {
    if (clip.edge.kind == .nothing) return null;
    const shape: scene.ClipShape = .of(tape, clip);
    const rect = corner.rect(drawnRect(tape, around, clip.node, shape.rect));
    const widths = corner.edges(shape.widths);
    return .{
        .x = if (clip.edge.is_open_across) std.math.inf(f32) else rect.x + rect.w - widths.right,
        .y = if (clip.edge.is_open_down) std.math.inf(f32) else rect.y + rect.h - widths.bottom,
    };
}
