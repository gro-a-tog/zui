//! The writing modes of the elements of a tape (css-writing-modes-4 §3.2).

const std = @import("std");
const Allocator = std.mem.Allocator;
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const WritingMode = style.WritingMode;

/// What layout keeps for a tape with a vertical element.
pub const Scratch = struct {
    /// The mode of each element, while `noteModes` finds them.
    modes: std.ArrayList(WritingMode) = .empty,

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.modes.deinit(gpa);
        scratch.* = undefined;
    }
};

/// Gives each element of `tape` the writing mode that it declares for what is
/// inside it or that it inherits: `base` where no element around it declares
/// one. Out of line, as few windows have a vertical text.
pub noinline fn noteModes(tape: *Tape, gpa: Allocator, base: WritingMode) Allocator.Error!void {
    const records = tape.inherited.items;
    const has_modes = base.isVertical() or for (records) |record| {
        if (declaredMode(record)) |mode| {
            if (mode.isVertical()) break true;
        }
    } else false;
    if (tape.layout_scratch) |scratch| {
        scratch.mode = base;
        scratch.has_modes = has_modes;
    }
    if (!has_modes) {
        for (tape.rare_layouts.items) |*record| record.marks.mode = .horizontal_tb;
        return;
    }
    const flows = try tape.ensureFlows(gpa);
    tape.layout_scratch.?.mode = base;
    tape.layout_scratch.?.has_modes = true;
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const parents = nodes.items(.parent);
    try flows.modes.resize(gpa, nodes.len);
    const modes = flows.modes.items;
    const recorded = tape.rare_layouts.items.len;
    var next: usize = 0;
    var next_record: usize = 0;
    for (modes, kinds, parents, 0..) |*mode, kind, parent, i| {
        const n: u32 = @intCast(i);
        mode.* = if (parent == n) base else modes[parent];
        if (next < records.len and records[next].node == n) {
            mode.* = declaredMode(records[next]) orelse mode.*;
            next += 1;
        }
        if (next_record < recorded and tape.rare_layouts.items[next_record].node == n) {
            tape.rare_layouts.items[next_record].marks.mode = mode.*;
            next_record += 1;
        } else if (mode.isVertical() and kind != .text) {
            var record: Tape.RareLayout = .bare(nodes, n);
            record.marks.mode = mode.*;
            try tape.appendRareLayout(gpa, record, null);
        }
    }
    if (tape.rare_layouts.items.len != recorded) std.sort.pdq(Tape.RareLayout, tape.rare_layouts.items, {}, isBefore);
}

/// The writing mode that `record` declares for what is inside its element.
fn declaredMode(record: Tape.Inherited) ?WritingMode {
    const spacing = record.declared.spacing orelse return null;
    return spacing.writing.mode;
}

fn isBefore(_: void, a: Tape.RareLayout, b: Tape.RareLayout) bool {
    return a.node < b.node;
}
