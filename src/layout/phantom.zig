//! Paragraphs whose line boxes are all phantoms (css-inline-3 §2.1): with no
//! text, no atomic inline and no inline box that takes room along the line,
//! they have no height, and margins collapse through them.

const std = @import("std");
const block = @import("block.zig");
const inline_layout = @import("inline.zig");
const Tape = @import("../Tape.zig");

/// Whether `shaped` holds nothing that makes a line box.
pub fn isPhantom(shaped: *const inline_layout.Shaped) bool {
    for (shaped.units.items) |unit| {
        if (unit.is_atomic) {
            if (unit.float == .none) return false;
        } else if (unit.text_start != unit.text_end) return false;
    }
    for (shaped.boxes.items[1..]) |box| {
        if (takesRoom(box)) return false;
    }
    return true;
}

/// Whether the last line of `shaped`, which holds floats, holds them alone
/// after a forced break, and so has no height (CSS 2.2 §9.4.2). A line that
/// a forced break ends holds the break.
pub noinline fn endsInFloats(shaped: *const inline_layout.Shaped) bool {
    const breaks = shaped.breaks.items;
    if (breaks.len < 2 or !breaks[breaks.len - 2].mandatory) return false;
    if (std.mem.endsWith(u8, shaped.text.items, "\n")) return false;
    const first = breaks[breaks.len - 2].glyph;
    for (shaped.units.items) |unit| {
        if (unit.end > @max(unit.first, first) and unit.float == .none) return false;
    }
    for (shaped.boxes.items[1..]) |box| {
        if (takesRoom(box) and (box.end > first or box.first >= first)) return false;
    }
    return true;
}

/// Whether an edge of `box` takes room along its line.
fn takesRoom(box: inline_layout.Box) bool {
    return box.padding.left != 0 or box.padding.right != 0 or box.margin_left != 0 or box.margin_right != 0;
}

/// Notes in the entry of `scratch` for the paragraph at `node` of `copy`, all
/// of whose lines are phantoms, that margins collapse through it, where
/// CSS 2.2 §8.3.1 lets them: it is a block in flow that `isOpen`. Out of line,
/// as few paragraphs are empty.
pub noinline fn markThrough(copy: *const Tape, scratch: *block.Scratch, node: u32) void {
    const layout = copy.nodes.items(.layout)[node];
    for (copy.rare_layouts.items) |*record| {
        if (record.node == node and !isOpen(layout, record)) return;
    }
    if (!isOpen(layout, &.{ .node = node, .display = .block })) return;
    const at = entryOf(copy, scratch, node) orelse return;
    if (!scratch.entries.items[at].is_in_flow) return;
    scratch.entries.items[at].margins = .{ .is_through = true };
}

/// Whether nothing that a paragraph with `layout` and `record` declares holds
/// the margins at its top and at its bottom apart: it is a plain block with no
/// padding, border or height of its own.
pub fn isOpen(layout: Tape.Layout, record: *const Tape.RareLayout) bool {
    if (layout.padding.top != 0 or layout.padding.bottom != 0 or layout.scroll != .none) return false;
    if (!record.display.isPlainBlock() or record.aspect_ratio > 0) return false;
    if (!(record.min_height == .auto or record.min_height.isZero())) return false;
    return switch (layout.height) {
        .fit => |fit| fit.min <= 0,
        .grow, .min_content, .max_content, .fit_content => true,
        .fixed => |length| length <= 0,
        .percent => false,
    };
}

/// The index of the entry in `scratch` of element `node` of `copy`, or null for
/// a tape that has none. Layout lays out a tape of the elements that make a box
/// where one makes none, and keeps its entries by that tape's indexes.
pub fn entryOf(copy: *const Tape, scratch: *const block.Scratch, node: u32) ?u32 {
    const at = for (copy.rare_layouts.items) |*record| {
        if (record.display == .contents or record.display == .none) break scratch.before.items[node];
    } else node;
    return if (at < scratch.entries.items.len) at else null;
}
