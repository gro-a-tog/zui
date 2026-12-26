//! How boxes lay out in the writing modes of css-writing-modes-4. The passes
//! know one, the horizontal one: x runs along the lines and y across them. So
//! `enter` turns what the elements of a tape declare of their sides and sizes
//! on screen into their flow, the passes lay the tape out, and `leave` puts
//! each rectangle where the flow stands on screen and turns the sides back.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const layout = @import("../layout.zig");
const logical = @import("../css/logical.zig");
const position = @import("position.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const WritingMode = style.WritingMode;

/// What layout keeps for a tape with a vertical element.
pub const Scratch = struct {
    /// The mode of each element: its own, or for a text or an icon that of
    /// the element it is in.
    modes: std.ArrayList(WritingMode) = .empty,
    /// The mode the rectangles of the tape are laid out in: that of the flow
    /// its first element stands in.
    frame: WritingMode = .horizontal_tb,
    /// The aspect ratios that `enter` turned, since a ratio turned twice may
    /// not come back to the bit.
    ratios: std.ArrayList(Ratio) = .empty,
    /// Where the baselines of the tape lay in its last layout, which its
    /// rectangles on screen no longer say, or null where nothing asked.
    baselines: ?layout.Baselines = null,

    const Ratio = struct { record: u32, value: f32 };

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.modes.deinit(gpa);
        scratch.ratios.deinit(gpa);
        scratch.* = undefined;
    }

    /// Reads the mode of each element of `tape` from its record.
    fn readModes(scratch: *Scratch, gpa: Allocator, tape: *const Tape, frame: WritingMode) Allocator.Error!void {
        const nodes = tape.nodes.slice();
        try scratch.modes.resize(gpa, nodes.len);
        const modes = scratch.modes.items;
        @memset(modes, .horizontal_tb);
        for (tape.rare_layouts.items) |*record| modes[record.node] = record.marks.mode;
        for (nodes.items(.kind), nodes.items(.parent), 0..) |kind, parent, n| {
            if (kind == .text or kind == .icon) modes[n] = if (parent == n) frame else modes[parent];
        }
        scratch.frame = frame;
    }
};

/// Turns the sides and the sizes that the elements of `tape` declare into
/// their flow, for a layout whose space is along the lines and across them as
/// `frame` has them. `leave` or `restore` ends it. `is_root` says that the
/// tape is that of a window's root view, whose first element has the mode
/// `frame`, its principal one.
pub fn enter(tape: *Tape, gpa: Allocator, frame: WritingMode, is_root: bool) Allocator.Error!void {
    const flows = try tape.ensureFlows(gpa);
    try flows.readModes(gpa, tape, frame);
    if (is_root and flows.modes.items.len != 0) flows.modes.items[0] = frame;
    flows.ratios.clearRetainingCapacity();
    try flows.ratios.ensureUnusedCapacity(gpa, tape.rare_layouts.items.len);
    turn(tape, flows, .flow);
}

/// Puts the rectangles of `tape`, laid out in a space `box` large in the flow,
/// where they stand on screen, and turns back what `enter` turned.
pub fn leave(tape: *Tape, box: geometry.Size) Allocator.Error!void {
    const flows = tape.layout_scratch.?.flows.?;
    if (flows.frame.isVertical()) for (tape.nodes.items(.rect)) |*rect| {
        rect.* = flows.frame.rectOf(rect.*, box);
    };
    restore(tape);
    const positions = tape.positionScratch() orelse return;
    if (positions.stickies.items.len == 0) return;
    if (positions.anchors) |anchors| return anchors.refreshStickies(positions, tape);
    try position.keepStickies(positions, tape);
}

/// Turns back what `enter` turned, for a layout that failed.
pub fn restore(tape: *Tape) void {
    turn(tape, tape.layout_scratch.?.flows.?, .screen);
}

/// Where `turn` takes the sides of a tape to.
const Way = enum { flow, screen };

fn turn(tape: *Tape, flows: *Scratch, comptime way: Way) void {
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    const modes = flows.modes.items;
    for (nodes.items(.layout), nodes.items(.paint), modes) |*held, *paint, mode| {
        if (!mode.isVertical()) continue;
        std.mem.swap(style.Sizing, &held.width, &held.height);
        held.padding = turned(geometry.Edges, held.padding, mode, way);
        paint.border_widths = turned(geometry.Edges, paint.border_widths, mode, way);
        held.scroll = switch (held.scroll) {
            .horizontal => .vertical,
            .vertical => .horizontal,
            .none, .both => held.scroll,
        };
    }
    for (tape.rare_layouts.items, 0..) |*record, i| {
        const node = record.node;
        const mode = modes[node];
        // A box out of flow is placed by the rectangles of the whole tape.
        const around = if (node == 0 or isOutOfFlow(tape, node)) flows.frame else modes[parents[node]];
        const lengths: ?*style.Lengths = if (record.lengths == Tape.RareLayout.none) null else &tape.layout_scratch.?.lengths.items[record.lengths];
        if (around.isVertical()) {
            record.margin = turned(style.Margin, record.margin, around, way);
            if (lengths) |held| {
                held.margin = turned(geometry.Edges, held.margin, around, way);
                held.calculations.margin = turned(style.CalculatedSides, held.calculations.margin, around, way);
            }
        }
        if (flows.frame.isVertical()) if (lengths) |held| {
            held.inset = turned(geometry.Edges, held.inset, flows.frame, way);
            held.calculations.inset = turned(style.CalculatedSides, held.calculations.inset, flows.frame, way);
        };
        if (!mode.isVertical()) continue;
        swapAxes(record);
        record.padding_added = turned(geometry.Edges, record.padding_added, mode, way);
        if (record.aspect_ratio > 0 and way == .flow) {
            flows.ratios.appendAssumeCapacity(.{ .record = @intCast(i), .value = record.aspect_ratio });
            record.aspect_ratio = 1 / record.aspect_ratio;
        }
        const held = lengths orelse continue;
        swapAxes(held);
        swapAxes(&held.calculations);
        std.mem.swap(?f32, &held.contained.w, &held.contained.h);
        std.mem.swap(bool, &held.is_width_calc_size, &held.is_height_calc_size);
        held.padding = turned(geometry.Edges, held.padding, mode, way);
        held.calculations.padding = turned(style.CalculatedSides, held.calculations.padding, mode, way);
    }
    if (way == .screen) for (flows.ratios.items) |ratio| {
        tape.rare_layouts.items[ratio.record].aspect_ratio = ratio.value;
    };
    if (flows.frame.isVertical()) if (tape.positionScratch()) |declared| for (declared.records.items) |*record| {
        record.inset = turned(style.Inset, record.inset, flows.frame, way);
    };
}

/// Swaps the horizontal and the vertical of each field of `held` that has
/// both.
fn swapAxes(held: anytype) void {
    const T = @typeInfo(@TypeOf(held)).pointer.child;
    inline for (.{ .{ "width", "height" }, .{ "min_width", "min_height" }, .{ "max_width", "max_height" } }) |axes| {
        if (@hasField(T, axes[0])) std.mem.swap(@FieldType(T, axes[0]), &@field(held, axes[0]), &@field(held, axes[1]));
    }
}

/// `sides`, a struct with a field for each side, from the screen to the flow
/// of `mode`, whose left is line-left and whose top is the block's start, or
/// back.
fn turned(comptime Sides: type, sides: Sides, mode: WritingMode, comptime way: Way) Sides {
    const flow: logical.Flow = .{ .mode = mode };
    var result: Sides = undefined;
    inline for (.{ .top, .right, .bottom, .left }) |side| {
        switch (flow.sideOf(side)) {
            inline else => |shown| switch (way) {
                .flow => @field(result, @tagName(side)) = @field(sides, @tagName(shown)),
                .screen => @field(result, @tagName(shown)) = @field(sides, @tagName(side)),
            },
        }
    }
    return result;
}

fn isOutOfFlow(tape: *const Tape, node: u32) bool {
    const records = tape.declaredPositions();
    const found = std.sort.binarySearch(Tape.Position, records, node, orderPosition) orelse return false;
    return records[found].position.isOutOfFlow();
}

fn orderPosition(node: u32, record: Tape.Position) std.math.Order {
    return std.math.order(node, record.node);
}

/// The writing mode of the canvas and of a window whose root view is `tape`:
/// that of its first element, or for an HTML page that of the first `body`
/// in it (css-writing-modes-4 §8). The first element takes it too.
pub fn principalMode(tape: *Tape) WritingMode {
    const nodes = tape.nodes.slice();
    if (nodes.len == 0) return .horizontal_tb;
    const mode = tape.modeOf(0);
    if (tape.declaredBy(0).tag != comptime Tape.Tag.named("html")) return mode;
    const ends = nodes.items(.end);
    var child: u32 = 1;
    while (child < ends[0]) : (child = ends[child]) {
        if (nodes.items(.kind)[child] == .box and tape.declaredBy(child).tag == comptime Tape.Tag.named("body")) return tape.modeOf(child);
    }
    return mode;
}

test turned {
    const edges: geometry.Edges = .{ .top = 1, .right = 2, .bottom = 3, .left = 4 };
    for (std.enums.values(WritingMode)) |mode| {
        const flow = turned(geometry.Edges, edges, mode, .flow);
        try std.testing.expectEqual(mode.flowEdges(edges), flow);
        try std.testing.expectEqual(edges, turned(geometry.Edges, flow, mode, .screen));
    }
}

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
        } else if (mode.isVertical() and (kind == .box or kind == .slot)) {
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
