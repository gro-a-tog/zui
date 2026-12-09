//! gpui's debug mode for zui: every element of a window outlined after the
//! frame, colored by how it lays out what it holds, and the element a
//! person points at or picked filled over.
//!
//! The outlines are records that `Session` draws over the window's scene,
//! read from the last layout as `inspect.rectOf` reads it. Nothing here
//! runs while no inspector looks, so outlines cost a window nothing when
//! they are off. The records go into a list the caller keeps, which keeps
//! its capacity, as the unmanaged list of std/array_list.zig does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const Tape = @import("../Tape.zig");
const css_tree = @import("../css/tree.zig");
const inspect = @import("../inspect.zig");
const Core = @import("../Window.zig");
const Color = geometry.Color;
const Rect = geometry.Rect;

/// How an element lays out what it holds, which picks its outline's color.
pub const Mode = enum {
    /// A flex container whose children go across.
    row,
    /// A flex container whose children go down, zui's default.
    column,
    /// A grid container.
    grid,
    /// A block, inline or table container, which CSS's flow lays out.
    flow,
    text,
    /// An icon, a picture or a path.
    leaf,
    /// The slot of a mounted view.
    view,

    /// The color of the outline, one for each mode, as gpui's debug mode
    /// gives each kind of box its own.
    pub fn color(mode: Mode) Color {
        return switch (mode) {
            .row => .rgb(0x3b82f6),
            .column => .rgb(0x06b6d4),
            .grid => .rgb(0xf97316),
            .flow => .rgb(0xa855f7),
            .text => .rgb(0x22c55e),
            .leaf => .rgb(0xeab308),
            .view => .rgb(0xec4899),
        };
    }
};

/// How element `n` of `tape` lays out what it holds.
pub fn modeOf(tape: *const Tape, n: u32) Mode {
    const nodes = tape.nodes.slice();
    switch (nodes.items(.kind)[n]) {
        .text => return .text,
        .icon => return .leaf,
        .slot => return .view,
        .box => {},
    }
    if (findNode(Tape.Grid, tape.grids.items, n)) |found| {
        if (tape.grids.items[found].template != null) return .grid;
    }
    if (findNode(Tape.RareLayout, tape.rare_layouts.items, n)) |found| switch (tape.rare_layouts.items[found].display) {
        .flex, .inline_flex => {},
        else => return .flow,
    };
    return switch (nodes.items(.layout)[n].direction) {
        .row => .row,
        .column => .column,
    };
}

/// The record of `T`, a list sorted by element as the tape declares them,
/// for element `n`, or null.
pub fn findNode(comptime T: type, records: []const T, n: u32) ?usize {
    return std.sort.binarySearch(T, records, n, struct {
        fn order(node: u32, record: T) std.math.Order {
            return std.math.order(node, record.node);
        }
    }.order);
}

/// Appends to `records` an outline of every element of every view `core`
/// holds, in window coordinates, in the order the bodies declared them.
pub fn appendAll(gpa: Allocator, core: *const Core, records: *std.ArrayList(scene.Record)) Allocator.Error!void {
    const views = core.views.slice();
    for (0..views.len) |i| {
        const index: u32 = @intCast(i);
        if (core.by_key.get(views.items(.key)[index]) != index) continue;
        const tape = &views.items(.tape)[index];
        try records.ensureUnusedCapacity(gpa, tape.nodes.len);
        for (0..tape.nodes.len) |n| {
            const element: css_tree.Element = .{ .view = index, .node = @intCast(n) };
            const rect = inspect.rectOf(core, element);
            if (rect.w <= 0 and rect.h <= 0) continue;
            records.appendAssumeCapacity(outline(rect, modeOf(tape, element.node).color(), 1));
        }
    }
}

/// Appends to `records` the fill and the outline that mark `element`, as a
/// browser's tools mark the element under the pointer.
pub fn appendMark(gpa: Allocator, core: *const Core, element: css_tree.Element, color: Color, records: *std.ArrayList(scene.Record)) Allocator.Error!void {
    const rect = inspect.rectOf(core, element);
    var fill = color;
    fill.a = 0x40;
    try records.append(gpa, .quad(.{ .rect = rect, .background = fill, .border_color = color, .border_widths = .all(2) }));
}

/// A quad that draws only its border, `width` wide, inside `rect`.
fn outline(rect: Rect, color: Color, width: f32) scene.Record {
    return .quad(.{ .rect = rect, .border_color = color, .border_widths = .all(width) });
}
