//! Which child of a laid-out flex or grid container gives it its baselines
//! (css-flexbox-1 §8.5, css-grid-2 §10.7).

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const css_grid = @import("grid.zig");
const css_position = @import("position.zig");
const css_table = @import("table.zig");
const inline_layout = @import("inline.zig");

/// The items that give the grids of a tape their baselines. Layout notes them
/// while it has the rows of each grid, since where a laid-out item stands does
/// not tell its row.
pub const GridEdges = struct {
    /// Whether something takes a baseline of a laid-out grid of the tape: a
    /// line that holds an atomic inline, or the parent of its view.
    is_asked: bool = false,
    /// One for each of the tape's grids, named by `Tape.Grid.edges`.
    edges: std.ArrayList(Edge) = .empty,

    /// The items that give a grid container its first and its last baseline.
    pub const Edge = struct {
        first: Item = .{},
        last: Item = .{},
        /// How far its tracks reach past its content box, on a tape with
        /// `flows.Scratch.scrolls`.
        tracks: geometry.Edges = .{},
    };

    /// The place of an item among the children in flow of its container, and
    /// whether the item's first baseline is the one it gives, or its last.
    pub const Item = struct { place: u32 = none, takes_first: bool = true };

    pub const none = std.math.maxInt(u32);

    pub fn deinit(edges: *GridEdges, gpa: Allocator) void {
        edges.edges.deinit(gpa);
        edges.* = undefined;
    }

    /// Gives each grid of `tape` a place for its items, where something may
    /// ask for them, before a layout of the whole tape. Out of line, so that
    /// a tape with no grid pays one test for it.
    pub noinline fn prepare(tape: *Tape) Allocator.Error!void {
        const scratch = tape.layout_scratch.?;
        const edges = &scratch.grid_edges;
        if (!edges.is_asked and tape.declaredParagraphs().len == 0) return;
        edges.is_asked = true;
        edges.edges.clearRetainingCapacity();
        for (tape.grids.items) |*record| {
            record.edges = none;
            if (record.template == null) continue;
            record.edges = @intCast(edges.edges.items.len);
            try edges.edges.append(scratch.gpa, .{});
        }
    }

    /// Notes at `index` the items of the grid container that is item
    /// `subgrid` of `items`, or that `layout` lays out for null, once its
    /// rows are placed.
    pub fn mark(edges: *GridEdges, index: u32, layout: *const css_grid.Layout, template: *const css_grid.Template, items: []const css_grid.Item, subgrid: ?usize) void {
        if (index >= edges.edges.items.len) return;
        const first = layout.baselineItem(template, items, subgrid, true) orelse return;
        const last = layout.baselineItem(template, items, subgrid, false) orelse return;
        const edge = &edges.edges.items[index];
        edge.first = .{ .place = layout.placeOf(first.index, subgrid), .takes_first = first.takes_first };
        edge.last = .{ .place = layout.placeOf(last.index, subgrid), .takes_first = last.takes_first };
    }
};

/// Whether element `n` of `tape` lays out its children as flex or grid
/// items.
pub fn hasItems(tape: *const Tape, n: u32) bool {
    if (tape.nodes.items(.end)[n] == n + 1) return false;
    return switch (css_position.rareLayoutOf(tape, n).display) {
        .flex, .inline_flex => true,
        else => false,
    };
}

/// Whether element `n` of `tape` is a scroll container, which keeps the
/// baselines of what it holds inside its border edges (css-align-3 §9.1).
pub fn isScroller(tape: *const Tape, n: u32) bool {
    return tape.nodes.items(.layout)[n].scroll != .none or css_position.rareLayoutOf(tape, n).context == .scroll_container;
}

/// The grid that element `n` is the container of, or null.
pub fn gridOf(tape: *const Tape, n: u32) ?*const Tape.Grid {
    const found = std.sort.binarySearch(Tape.Grid, tape.grids.items, n, orderGrid) orelse return null;
    const record = &tape.grids.items[found];
    return if (record.template != null) record else null;
}

/// The item of grid `record` of laid-out `tape` that has its first baseline,
/// or its last, as layout noted it, or null where it noted none.
fn notedItem(tape: *const Tape, record: *const Tape.Grid, is_first: bool) ?EdgeItem {
    const scratch = tape.layout_scratch orelse return null;
    const edges = scratch.grid_edges.edges.items;
    if (record.edges >= edges.len) return null;
    const item = if (is_first) edges[record.edges].first else edges[record.edges].last;
    var place = item.place;
    // Layout numbers them as they are declared.
    var children: Children = .declared(tape, record.node);
    while (children.next()) |c| : (place -= 1) {
        if (place == 0) return .{ .node = c, .takes_first = item.takes_first };
    }
    return null;
}

/// An item that gives its container a baseline, and whether it is the item's
/// first baseline, or its last.
pub const EdgeItem = struct { node: u32, takes_first: bool };

/// The item of `container`, which `hasItems`, of laid-out `tape` that has its
/// first baseline, or its last where `is_first` is false: of the line at the
/// start or the one at the end, an item of a row that aligns by a baseline,
/// or else the item the line starts or ends with, and of a grid the one that
/// `GridEdges` holds. Null when none is in flow. `rects` holds where the
/// elements from `base` on lie. Out of line, since only a box that a line or a
/// row aligns by its baseline asks.
pub noinline fn edgeItem(tape: *const Tape, rects: []const geometry.Rect, base: u32, container: u32, is_first: bool) ?EdgeItem {
    const grid = gridOf(tape, container);
    if (grid) |record| if (notedItem(tape, record, is_first)) |item| return item;
    const layout = tape.nodes.items(.layout)[container];
    const parent = css_position.rareLayoutOf(tape, container);
    const is_row = layout.direction == .row;
    const is_backward = if (is_row) parent.reverse != parent.is_rtl else parent.reverse;
    const takes_first_line = is_first != parent.wrap.isReversed();
    const takes_first = is_first != parent.reverse;
    const wanted: style.AlignCross = if (is_first) .baseline else .last_baseline;
    var children: Children = .init(tape, container);
    var previous: ?u32 = null;
    // The two of the line that the walk is in.
    var edge: ?u32 = null;
    var aligned: ?u32 = null;
    var is_aligned_wanted = false;
    while (children.next()) |c| : (previous = c) {
        if (grid != null) {
            if (takes_first) return .{ .node = c, .takes_first = is_first };
            edge = c;
            continue;
        }
        const is_back = if (previous) |p| isBack(rects[p - base], rects[c - base], is_row, is_backward) else false;
        if (is_back and parent.wrap != .nowrap) {
            if (takes_first_line) break;
            edge = null;
            aligned = null;
        }
        if (edge == null or !takes_first) edge = c;
        if (!is_row) continue;
        const alignment = css_position.rareLayoutOf(tape, c).align_self.over(layout.align_cross);
        if (alignment != .baseline and alignment != .last_baseline) continue;
        // The baseline that is asked for goes before the other one, and of
        // the items that share it, the one that reaches the edge of the
        // line, which no device pixel moved.
        const is_wanted = alignment == wanted;
        if (aligned) |other| {
            if (!is_wanted) continue;
            const best = rects[other - base];
            const rect = rects[c - base];
            const reaches_further = if (is_first) rect.y < best.y else rect.y + rect.h > best.y + best.h;
            if (is_aligned_wanted and !reaches_further) continue;
        }
        aligned = c;
        is_aligned_wanted = is_wanted;
    }
    if (aligned) |c| return .{ .node = c, .takes_first = is_aligned_wanted == is_first };
    return .{ .node = edge orelse return null, .takes_first = is_first };
}

/// The cells of the first row of a laid-out table, or those that start in its
/// last where `is_first` is false, in declaration order. The first is the highest
/// and not always the first declared. `rects` and `base` are as in `edgeItem`.
/// The cells aligned by their baselines give the row its own, and where none
/// has one the lowest content edge of a cell does (CSS 2.2 §17.5.3).
pub const EdgeRow = struct {
    tape: *const Tape,
    rects: []const geometry.Rect,
    /// What the paragraph around the table keeps of its parts, or empty for a tape
    /// whose padding layout has written.
    parts: []const inline_layout.PartSize,
    base: u32,
    end: u32,
    index: u32,
    top: f32,
    /// The cell that ends first of those `nextAligned` has passed, which spans no
    /// row below.
    shortest: ?u32 = null,
    /// The least that the padding and the border of one of those take below its
    /// content.
    inset: f32 = std.math.inf(f32),

    pub fn init(tape: *const Tape, rects: []const geometry.Rect, parts: []const inline_layout.PartSize, base: u32, table: u32, is_first: bool) EdgeRow {
        const end = @min(tape.nodes.items(.end)[table], base + @as(u32, @intCast(rects.len)));
        var cells: EdgeRow = .{ .tape = tape, .rects = rects, .parts = parts, .base = base, .end = end, .index = table + 1, .top = if (is_first) std.math.inf(f32) else -std.math.inf(f32) };
        var top = cells.top;
        while (cells.nextCell()) |cell| {
            const y = rects[cell - base].y;
            top = if (is_first) @min(top, y) else @max(top, y);
        }
        cells.index = table + 1;
        cells.top = top;
        return cells;
    }

    /// Returns the next cell that is aligned by its baseline, or null after the
    /// last.
    pub fn nextAligned(cells: *EdgeRow) ?u32 {
        while (cells.nextCell()) |cell| {
            const rect = cells.rectOf(cell);
            if (rect.y != cells.top) continue;
            cells.inset = @min(cells.inset, if (cells.parts.len != 0) cells.parts[cell - cells.base].h else cells.tape.nodes.items(.layout)[cell].padding.bottom);
            if (cells.shortest == null or rect.h < cells.rectOf(cells.shortest.?).h) cells.shortest = cell;
            if (css_table.alignOf(&css_position.rareLayoutOf(cells.tape, cell)) == .baseline) return cell;
        }
        return null;
    }

    /// The bottom of what `cell` holds in flow, which is its baseline where it
    /// has no line, or null where it holds nothing.
    pub fn contentBottom(cells: *const EdgeRow, cell: u32) ?f32 {
        var bottom: ?f32 = null;
        var children: Children = .declared(cells.tape, cell);
        while (children.next()) |c| {
            if (c - cells.base >= cells.rects.len) break;
            if (css_position.rareLayoutOf(cells.tape, c).float != .none) continue;
            const rect = cells.rectOf(c);
            bottom = @max(bottom orelse rect.y, rect.y + rect.h);
        }
        return bottom;
    }

    /// The baseline of the row where no cell gives it one, once `nextAligned`
    /// returned null, or null for a table without a cell.
    pub fn contentEdge(cells: *const EdgeRow) ?f32 {
        const rect = cells.rectOf(cells.shortest orelse return null);
        return rect.y + @max(rect.h - cells.inset, 0);
    }

    fn rectOf(cells: *const EdgeRow, n: u32) geometry.Rect {
        return cells.rects[n - cells.base];
    }

    fn nextCell(cells: *EdgeRow) ?u32 {
        while (cells.index < cells.end) {
            const c = cells.index;
            if (css_position.rareLayoutOf(cells.tape, c).display == .table_cell) {
                cells.index = cells.tape.nodes.items(.end)[c];
                return c;
            }
            cells.index += 1;
        }
        return null;
    }
};

/// Whether an item at `rect` starts a line after one at `previous`: it does
/// not lie further along, as an item with no size need not.
fn isBack(previous: geometry.Rect, rect: geometry.Rect, is_row: bool, is_backward: bool) bool {
    const before, const before_size, const start, const size = if (is_row) .{ previous.x, previous.w, rect.x, rect.w } else .{ previous.y, previous.h, rect.y, rect.h };
    if (before_size == 0) return false;
    return if (is_backward) start + size >= before + before_size else start <= before;
}

/// The children of an element that are in flow, in order-modified document
/// order (css-flexbox-1 §5.4), modelled on `std.mem.TokenIterator`.
pub const Children = struct {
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

    /// The children of `container` in declaration order, as a block container
    /// lays them out.
    pub fn declared(tape: *const Tape, container: u32) Children {
        return .{ .tape = tape, .first = container + 1, .end = tape.nodes.items(.end)[container], .is_ordered = false };
    }

    /// Returns the next child, or null after the last.
    pub fn next(children: *Children) ?u32 {
        const ends = children.tape.nodes.items(.end);
        var c = if (children.is_ordered) children.first else if (children.current) |current| ends[current] else children.first;
        var best: ?u32 = null;
        while (c < children.end) : (c = if (css_position.rareLayoutOf(children.tape, c).display == .contents) c + 1 else ends[c]) {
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
        switch (css_position.rareLayoutOf(children.tape, c).display) {
            // The children of one that makes no box are children in its place.
            .none, .contents => return false,
            else => {},
        }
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
