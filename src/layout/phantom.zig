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
/// CSS 2.2 §8.3.1 lets them: it is a block in flow with no padding, border
/// or height of its own. Out of line, as few paragraphs are empty.
pub noinline fn markThrough(copy: *const Tape, scratch: *block.Scratch, node: u32) void {
    const layout = copy.nodes.items(.layout)[node];
    if (layout.padding.top != 0 or layout.padding.bottom != 0 or layout.scroll != .none) return;
    const is_auto = switch (layout.height) {
        .fit => |fit| fit.min <= 0,
        .grow, .min_content, .max_content, .fit_content => true,
        .fixed => |length| length <= 0,
        .percent => false,
    };
    if (!is_auto) return;
    var is_boxless = false;
    for (copy.rare_layouts.items) |rare| {
        if (rare.display == .contents or rare.display == .none) is_boxless = true;
        if (rare.node != node) continue;
        if (!rare.display.isPlainBlock() or rare.aspect_ratio > 0) return;
        if (!(rare.min_height == .auto or rare.min_height.isZero())) return;
    }
    // Layout lays out a tape of the elements that make a box where one makes
    // none, and keeps its entries by that tape's indexes.
    const at = if (is_boxless) scratch.before.items[node] else node;
    if (at >= scratch.entries.items.len or !scratch.entries.items[at].is_in_flow) return;
    scratch.entries.items[at].margins = .{ .is_through = true };
}
