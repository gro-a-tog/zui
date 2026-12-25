//! `margin-trim`: a block container cuts the block-axis margins of its
//! children that adjoin its own edges (css-box-4 §margin-trim). `apply` cuts
//! them out of a copy of the tape before the passes of layout run on it.

const std = @import("std");
const Tape = @import("../Tape.zig");

/// Sets to zero each margin in the records of `tape` that `margin-trim`
/// discards. `index` gives the record of each element, or
/// `Tape.RareLayout.none`.
pub fn apply(tape: *Tape, index: []const u32) void {
    const nodes = tape.nodes.slice();
    const boxes: Boxes = .{
        .kind = nodes.items(.kind),
        .end = nodes.items(.end),
        .parent = nodes.items(.parent),
        .layout = nodes.items(.layout),
        .records = tape.rare_layouts.items,
        .index = index,
        .grids = tape.grids.items,
    };
    for (boxes.records) |*record| {
        if (!boxes.isBlock(record.node)) continue;
        if (record.contain.trims_start) boxes.trimStart(record.node);
        if (record.contain.trims_end) boxes.trimEnd(record.node);
    }
}

const Side = enum { top, bottom };

const Boxes = struct {
    kind: []const Tape.Kind,
    end: []const u32,
    parent: []const u32,
    layout: []const Tape.Layout,
    records: []Tape.RareLayout,
    index: []const u32,
    grids: []const Tape.Grid,

    const plain: Tape.RareLayout = .{ .node = 0 };

    fn recordOf(boxes: Boxes, n: u32) *const Tape.RareLayout {
        return if (boxes.index[n] == Tape.RareLayout.none) &plain else &boxes.records[boxes.index[n]];
    }

    /// Whether element `n` lays out its children as blocks.
    fn isBlock(boxes: Boxes, n: u32) bool {
        if (boxes.kind[n] != .box or !boxes.recordOf(n).display.isBlockOrPart()) return false;
        const found = std.sort.binarySearch(Tape.Grid, boxes.grids, n, orderGrid) orelse return true;
        return boxes.grids[found].template == null;
    }

    fn orderGrid(n: u32, record: Tape.Grid) std.math.Order {
        return std.math.order(n, record.node);
    }

    /// Whether the margins of the children of `n` may collapse with its own.
    fn isOpen(boxes: Boxes, n: u32) bool {
        return boxes.isBlock(n) and boxes.recordOf(n).isInContext(boxes.layout[n].scroll);
    }

    /// Whether the margins of element `n` collapse through it (CSS 2.2
    /// §8.3.1): it has no height, no border and no padding, and all it holds in
    /// flow is such a box.
    fn isEmpty(boxes: Boxes, n: u32) bool {
        const layout = &boxes.layout[n];
        const record = boxes.recordOf(n);
        if (!boxes.isOpen(n) or layout.padding.top != 0 or layout.padding.bottom != 0) return false;
        if (!(record.min_height == .auto or record.min_height.isZero()) or record.aspect_ratio > 0) return false;
        const is_flat = switch (layout.height) {
            .fit => |fit| fit.min <= 0,
            .grow, .min_content, .max_content, .fit_content => true,
            .fixed => |length| length <= 0,
            .percent => |fraction| fraction <= 0 or boxes.layout[boxes.parent[n]].height != .fixed,
        };
        if (!is_flat) return false;
        var c = n + 1;
        while (c < boxes.end[n]) : (c = boxes.end[c]) {
            if (boxes.recordOf(c).float == .none and !boxes.isEmpty(c)) return false;
        }
        return true;
    }

    /// Cuts the margins that adjoin the top of what `n` holds.
    fn trimStart(boxes: Boxes, n: u32) void {
        var c = n + 1;
        while (c < boxes.end[n]) : (c = boxes.end[c]) {
            if (boxes.recordOf(c).float != .none) continue;
            if (boxes.isEmpty(c)) {
                boxes.trimAll(c);
                continue;
            }
            boxes.cut(c, .top);
            if (boxes.isOpen(c) and boxes.layout[c].padding.top == 0) boxes.trimStart(c);
            if (boxes.kind[c] != .box) boxes.markLines(c, .top);
            return;
        }
    }

    /// Cuts the margins that adjoin the bottom of what `n` holds.
    fn trimEnd(boxes: Boxes, n: u32) void {
        // The last child that margins do not collapse through.
        var last: ?u32 = null;
        var c = n + 1;
        while (c < boxes.end[n]) : (c = boxes.end[c]) {
            if (boxes.recordOf(c).float == .none and !boxes.isEmpty(c)) last = c;
        }
        c = if (last) |found| boxes.end[found] else n + 1;
        while (c < boxes.end[n]) : (c = boxes.end[c]) {
            if (boxes.recordOf(c).float == .none) boxes.trimAll(c);
        }
        const found = last orelse return;
        boxes.cut(found, .bottom);
        if (boxes.kind[found] != .box) boxes.markLines(found, .bottom);
        const layout = &boxes.layout[found];
        if (boxes.isOpen(found) and layout.padding.bottom == 0 and layout.height != .fixed and boxes.recordOf(found).contain.size != .size) boxes.trimEnd(found);
    }

    /// Cuts the margins of empty box `n` and of the boxes in flow inside it.
    fn trimAll(boxes: Boxes, n: u32) void {
        boxes.cut(n, .top);
        boxes.cut(n, .bottom);
        var c = n + 1;
        while (c < boxes.end[n]) : (c = boxes.end[c]) {
            if (boxes.recordOf(c).float == .none) boxes.trimAll(c);
        }
    }

    /// Has the lines of paragraph `n`, a leaf of the tape, cut the margins of
    /// the block-level boxes among its runs that collapse with its own.
    fn markLines(boxes: Boxes, n: u32, comptime side: Side) void {
        if (boxes.index[n] == Tape.RareLayout.none) return;
        const marks = &boxes.records[boxes.index[n]].marks;
        switch (side) {
            .top => marks.trims_lines_start = true,
            .bottom => marks.trims_lines_end = true,
        }
    }

    fn cut(boxes: Boxes, n: u32, comptime side: Side) void {
        if (boxes.index[n] == Tape.RareLayout.none) return;
        @field(boxes.records[boxes.index[n]].margin, @tagName(side)) = .{ .fixed = 0 };
    }
};
