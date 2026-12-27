//! Paints the lines in the gaps of grids, flex containers and columns, where
//! `layout/gaps.zig` finds them: over the background and the borders of their
//! container and under what is in it (css-gaps-1 §3).

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const logical = @import("../css/logical.zig");
const position = @import("../layout/position.zig");
const scene = @import("../scene.zig");
const scene_fragments = @import("fragments.zig");
const style = @import("../style.zig");
const layout_gaps = @import("../layout/gaps.zig");
const Tape = @import("../Tape.zig");
const visibility = @import("../visibility.zig");
const Axis = style.gap_rules.Axis;
const Rect = geometry.Rect;
const Record = scene.Record;
const Step = position.Step;

/// Gives each container with lines in its gaps a step of its own among those
/// that `position.plan` wrote: right after its own paint, and inside its clip
/// where it has one, so that they scroll with what is in it.
pub noinline fn addSteps(scratch: *position.Scratch, tape: *const Tape) Allocator.Error!void {
    const steps = &scratch.steps;
    var added: usize = 0;
    for (steps.items) |step| added += @intFromBool(step.kind == .own and rulesOf(tape, step.index) != null);
    if (added == 0) return;
    const planned = steps.items.len;
    try steps.ensureUnusedCapacity(scratch.gpa, added);
    steps.items.len += added;
    // From the end, so that each step moves once and over none that is left.
    var from = planned;
    var to = steps.items.len;
    while (from != 0) {
        from -= 1;
        const step = steps.items[from];
        const is_clipped = step.kind == .open and from != 0 and steps.items[from - 1].kind == .own and steps.items[from - 1].index == step.index;
        const own: ?Step = if (is_clipped) steps.items[from - 1] else if (step.kind == .own and !(to < steps.items.len and isClipOf(steps.items[to..], step.index))) step else null;
        if (own) |found| if (rulesOf(tape, found.index) != null) {
            to -= 1;
            steps.items[to] = .{ .kind = .rules, .index = found.index, .alpha = found.alpha };
        };
        to -= 1;
        steps.items[to] = step;
    }
    std.safety.assert(to == 0);
}

/// Whether `steps` start with the clip of element `n`.
fn isClipOf(steps: []const Step, n: u32) bool {
    return steps[0].kind == .open and steps[0].index == n;
}

/// The rare layout record of element `n` and the lines that it draws in its
/// gaps, or null for none.
fn rulesOf(tape: *const Tape, n: u32) ?struct { *const Tape.RareLayout, *const style.gap_rules.Rules } {
    const records = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, records, n, orderRecord) orelse return null;
    const lengths = tape.lengthsOf(&records[found]) orelse return null;
    const rules = lengths.gap_rules orelse return null;
    return if (rules.isShown()) .{ &records[found], rules } else null;
}

fn orderRecord(n: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(n, record.node);
}

/// Draws the lines in the gaps of element `n`, faded by `alpha`, into
/// `segment`, which keeps room for the elements after it, and returns a
/// rectangle that holds them.
pub noinline fn paint(gpa: Allocator, tape: *const Tape, segment: *scene.Segment, n: u32, alpha: f32, scale: f32) Allocator.Error!?Rect {
    const record, const rules = rulesOf(tape, n).?;
    if (visibility.isHidden(tape, n)) return null;
    const frame = try layout_gaps.find(tape, record, rules, scale) orelse return null;
    const lines = tape.layout_scratch.?.gaps.?.lines.items;
    try segment.records.ensureUnusedCapacity(gpa, lines.len);
    const first = segment.records.items.len;
    var drawn: ?Rect = null;
    const order: [2]Axis = switch (rules.overlap) {
        .row_over_column => .{ .column, .row },
        .column_over_row => .{ .row, .column },
    };
    for (order) |axis| {
        const rule = rules.of(axis);
        const side = scene_fragments.sideOf(frame.mode, if (axis == .column) .left else .top);
        for (lines) |*line| {
            if (line.axis != axis) continue;
            const width = rule.widthAt(line.index, line.count, scale);
            const color = rule.colors.at(line.index, line.count) orelse rules.ink;
            if (width == 0 or color.a == 0) continue;
            const rect = snapped(frame.rectOf(line, width), width, side == .left or side == .right, scale);
            if (rect.w <= 0 or rect.h <= 0) continue;
            segment.records.appendAssumeCapacity(recordOf(rect, color, rule.styles.at(line.index, line.count), side).faded(alpha));
            drawn = if (drawn) |inside| scene.hull(inside, rect) else rect;
        }
    }
    if (drawn) |rect| if (tape.columnScratch()) |columns| if (columns.cut.repeats.items.len != 0 and columns.cut.shown == null) {
        drawn = try scene_fragments.drawAgain(gpa, tape, segment, n, first, rect);
    };
    try scene.reserveAll(gpa, tape, segment);
    return drawn;
}

/// `rect`, a line `width` wide, with its edges on device pixels. `is_upright`
/// says that it runs down the screen.
fn snapped(rect: Rect, width: f32, is_upright: bool, scale: f32) Rect {
    const left = @round(rect.x * scale) / scale;
    const top = @round(rect.y * scale) / scale;
    return if (is_upright)
        .{ .x = left, .y = top, .w = width, .h = @round((rect.y + rect.h) * scale) / scale - top }
    else
        .{ .x = left, .y = top, .w = @round((rect.x + rect.w) * scale) / scale - left, .h = width };
}

/// The record of a line at `rect`: a quad, or, of another style than
/// `solid`, side `side` of a box as wide as that side.
fn recordOf(rect: Rect, color: geometry.Color, drawn: style.BorderStyle, side: logical.Side) Record {
    if (drawn == .solid) return .quad(.{ .rect = rect, .background = color });
    var styles: style.BorderStyles = .all(.hidden);
    var widths: geometry.Edges = .{};
    var box = rect;
    switch (side) {
        inline else => |name| {
            const is_across = name == .left or name == .right;
            // The values mean what they do for the borders of a table that
            // collapse (css-gaps-1 §4.2).
            @field(styles, @tagName(name)) = switch (drawn) {
                .inset => .ridge,
                .outset => .groove,
                else => drawn,
            };
            @field(widths, @tagName(name)) = if (is_across) rect.w else rect.h;
            // Wide enough that no pixel of the side is nearer to the other.
            const extent = if (is_across) "w" else "h";
            @field(box, extent) = 4 * @field(rect, extent);
            if (name == .right) box.x -= 3 * rect.w;
            if (name == .bottom) box.y -= 3 * rect.h;
        },
    }
    return .styledQuad(.{ .rect = box, .border_color = color, .border_widths = widths }, styles);
}
