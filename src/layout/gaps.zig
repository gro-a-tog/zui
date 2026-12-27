//! Where the lines in the gaps of a grid, a flex container or columns start
//! and end (css-gaps-1 §3.1). Paint asks for a container's lines, and they
//! are worked out from what its layout left, so that no layout pays for them.

const std = @import("std");
const assert = std.safety.assert;
const Allocator = std.mem.Allocator;
const css_columns = @import("columns.zig");
const css_grid = @import("grid.zig");
const geometry = @import("../geometry.zig");
const inline_layout = @import("inline.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const gap_rules = style.gap_rules;
const Axis = gap_rules.Axis;
const Rect = geometry.Rect;
const Rule = gap_rules.Rule;
const Rules = gap_rules.Rules;

/// One line, from the start of its container's content box in the inline
/// direction and in the block direction.
pub const Line = struct {
    axis: Axis,
    /// The two edges of the gap it is in, across it.
    across: [2]f32,
    /// Where it starts and ends along the gap.
    along: [2]f32,
    /// Which gap of its axis that is, and how many there are.
    index: u32,
    count: u32,
};

/// A stretch of a gap that no other gap crosses (§3.1.2).
const Part = struct {
    start: End,
    end: End,
    /// Whether an item spans the gap here.
    is_crossed: bool = false,
    /// Whether the items beside it let it show (§3.4).
    is_shown: bool = true,
    /// Whether spanning items stand on both sides of the junction before it.
    is_joined: bool = false,

    fn isPainted(part: *const Part, breaks: gap_rules.Break) bool {
        return part.is_shown and (breaks == .none or !part.is_crossed);
    }
};

/// An end of a part.
const End = struct {
    at: f32,
    /// How wide the gap that crosses there is.
    crossing: f32 = 0,
    /// How wide the lines are that meet the part there, or null for a cap,
    /// which none meets (§3.3).
    line: ?f32 = null,
};

/// What paint keeps to find the lines of a container, and what layout keeps
/// of the containers that have some.
pub const Scratch = struct {
    /// The lines of the container that `find` was last asked for.
    lines: std.ArrayList(Line) = .empty,
    /// The parts of the gap that `join` reads.
    parts: std.ArrayList(Part) = .empty,
    /// The columns and the rows of a grid that did not collapse, and for each
    /// track of it how many of those are before it.
    tracks: [2]std.ArrayList([2]f32) = @splat(.empty),
    ordinals: [2]std.ArrayList(u32) = @splat(.empty),
    cells: std.ArrayList(Cell) = .empty,
    /// The items of a flex container in the order it places them, and the gaps
    /// between those of a line.
    items: std.ArrayList(u32) = .empty,
    between: std.ArrayList(Between) = .empty,
    /// Written by layout: the lines of the flex containers that wrap, and which
    /// of them are those of each container, by the index of its lengths.
    flex_lines: std.ArrayList(FlexLine) = .empty,
    flex_runs: std.ArrayList(FlexRun) = .empty,

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.lines.deinit(gpa);
        scratch.parts.deinit(gpa);
        for (&scratch.tracks) |*list| list.deinit(gpa);
        for (&scratch.ordinals) |*list| list.deinit(gpa);
        scratch.cells.deinit(gpa);
        scratch.items.deinit(gpa);
        scratch.between.deinit(gpa);
        scratch.flex_lines.deinit(gpa);
        scratch.flex_runs.deinit(gpa);
        scratch.* = undefined;
    }

    /// Appends the lines of a gap whose parts are `parts` (§3.1.3).
    fn join(scratch: *Scratch, gpa: Allocator, rule: *const Rule, breaks: gap_rules.Break, gap: Line) Allocator.Error!void {
        const parts = scratch.parts.items;
        var i: usize = 0;
        while (i < parts.len) {
            const first = &parts[i];
            i += 1;
            if (!first.isPainted(breaks)) continue;
            while (i < parts.len and parts[i].isPainted(breaks) and (breaks != .intersection or parts[i].is_joined)) i += 1;
            const start = first.start;
            const end = parts[i - 1].end;
            const insets = &rule.insets;
            const from = start.at + (if (start.line == null) insets.cap_start else insets.junction_start).resolve(start.crossing, start.line);
            const to = end.at - (if (end.line == null) insets.cap_end else insets.junction_end).resolve(end.crossing, end.line);
            if (to <= from) continue;
            var line = gap;
            line.along = .{ from, to };
            try scratch.lines.append(gpa, line);
        }
    }
};

/// What an area of a grid holds.
const Cell = bitpack struct(u8) {
    is_occupied: bool = false,
    /// Whether an item in it goes on in the next column, and in the next row.
    spans_column: bool = false,
    spans_row: bool = false,
    _: u5 = 0,

    fn spans(cell: Cell, axis: Axis) bool {
        return switch (axis) {
            .column => cell.spans_column,
            .row => cell.spans_row,
        };
    }
};

/// A gap between two items of a line of a flex container.
const Between = struct { across: [2]f32, index: u32 };

/// A line of a flex container across it, from the start of its content box,
/// and how many items it has.
pub const FlexLine = struct { start: f32, size: f32, count: u32 };

/// Which of `Scratch.flex_lines` a container has, and whether the first is the
/// last across it.
const FlexRun = struct { first: u32 = 0, len: u32 = 0 };

/// How the lines of a container stand on its tape.
pub const Frame = struct {
    mode: style.WritingMode,
    /// The content box in the flow of `mode`, and whether its columns run from
    /// its right and its rows from its bottom.
    content: Rect,
    is_reversed: [2]bool = @splat(false),

    /// Where a line stands that is `width` wide in the middle of `line.across`.
    pub fn rectOf(frame: *const Frame, line: *const Line, width: f32) Rect {
        const from = (line.across[0] + line.across[1] - width) / 2;
        const long = line.along[1] - line.along[0];
        var rect: Rect = switch (line.axis) {
            .column => .{ .x = from, .y = line.along[0], .w = width, .h = long },
            .row => .{ .x = line.along[0], .y = from, .w = long, .h = width },
        };
        if (frame.is_reversed[0]) rect.x = frame.content.w - rect.x - rect.w;
        if (frame.is_reversed[1]) rect.y = frame.content.h - rect.y - rect.h;
        rect.x += frame.content.x;
        rect.y += frame.content.y;
        return frame.mode.rectOf(rect, .{});
    }
};

/// Finds the lines that the container of `record` has by `rules`, on a screen
/// of `scale`, writes them to the `lines` of its tape's scratch, those between
/// columns first, and returns how they stand. Null for an element that is no
/// container of a layout with gaps.
pub noinline fn find(tape: *const Tape, record: *const Tape.RareLayout, rules: *const Rules, scale: f32) Allocator.Error!?Frame {
    const kept = tape.layout_scratch.?;
    const scratch = kept.gaps.?;
    scratch.lines.clearRetainingCapacity();
    const finder: Finder = .{ .gpa = kept.gpa, .tape = tape, .scratch = scratch, .record = record, .rules = rules, .scale = scale };
    if (tape.columnScratch()) |columns| if (columns.containerAt(record.node)) |m| return try finder.ofColumns(columns, m);
    if (std.sort.binarySearch(Tape.Grid, tape.grids.items, record.node, orderGrid)) |found| {
        const own = &tape.grids.items[found];
        if (own.role == .root) return try finder.ofGrid(&kept.grid_layouts.items[own.layout]);
    }
    return if (record.display == .flex or record.display == .inline_flex) try finder.ofFlex() else null;
}

fn orderGrid(node: u32, record: Tape.Grid) std.math.Order {
    return std.math.order(node, record.node);
}

const Finder = struct {
    gpa: Allocator,
    tape: *const Tape,
    scratch: *Scratch,
    record: *const Tape.RareLayout,
    rules: *const Rules,
    scale: f32,

    /// The content box of the container in the flow of `mode`.
    fn contentOf(finder: *const Finder, mode: style.WritingMode) Rect {
        const nodes = finder.tape.nodes.slice();
        const box = mode.flowRect(nodes.items(.rect)[finder.record.node], .{});
        const padding = mode.flowEdges(nodes.items(.layout)[finder.record.node].padding);
        return .{
            .x = box.x + padding.left,
            .y = box.y + padding.top,
            .w = @max(box.w - padding.left - padding.right, 0),
            .h = @max(box.h - padding.top - padding.bottom, 0),
        };
    }

    fn ofGrid(finder: *const Finder, layout: *const css_grid.Layout) Allocator.Error!Frame {
        const gpa = finder.gpa;
        const scratch = finder.scratch;
        const mode = finder.tape.modeOf(finder.record.node);
        var frame: Frame = .{ .mode = mode, .content = finder.contentOf(mode), .is_reversed = layout.is_reversed };
        frame.content.w = layout.size[0];
        frame.content.h = layout.size[1];
        for ([_]css_grid.Axis{ .horizontal, .vertical }, &scratch.tracks, &scratch.ordinals, layout.size, layout.is_reversed) |axis, *tracks, *ordinals, size, is_reversed| {
            tracks.clearRetainingCapacity();
            ordinals.clearRetainingCapacity();
            const count = layout.trackCount(axis);
            try tracks.ensureTotalCapacity(gpa, count);
            try ordinals.ensureTotalCapacity(gpa, count + 1);
            for (0..count) |i| {
                ordinals.appendAssumeCapacity(@intCast(tracks.items.len));
                if (layout.tracks[@backingInt(axis)].items[i].is_collapsed) continue;
                const base = layout.trackSize(axis, i);
                const offset = layout.trackOffset(axis, i);
                const start = if (is_reversed) size - offset - base else offset;
                tracks.appendAssumeCapacity(.{ start, start + base });
            }
            ordinals.appendAssumeCapacity(@intCast(tracks.items.len));
        }
        const width = scratch.tracks[0].items.len;
        const cells = &scratch.cells;
        try cells.resize(gpa, width * scratch.tracks[1].items.len);
        @memset(cells.items, .{});
        for (layout.view, 0..) |*placed, i| {
            // An item of a subgrid is none of the grid's.
            if (placed.owner != layout.self) continue;
            const across = layout.itemTracks(.horizontal, i);
            const down = layout.itemTracks(.vertical, i);
            const columns = .{ scratch.ordinals[0].items[across.start], scratch.ordinals[0].items[across.end] };
            const rows = .{ scratch.ordinals[1].items[down.start], scratch.ordinals[1].items[down.end] };
            for (rows[0]..rows[1]) |r| for (columns[0]..columns[1]) |c| {
                const cell = &cells.items[r * width + c];
                cell.is_occupied = true;
                if (c + 1 < columns[1]) cell.spans_column = true;
                if (r + 1 < rows[1]) cell.spans_row = true;
            };
        }
        const areas: Areas = .{ .finder = finder, .tracks = .{ scratch.tracks[0].items, scratch.tracks[1].items }, .cells = cells.items };
        inline for (.{ Axis.column, Axis.row }) |axis| try areas.gather(axis);
        return frame;
    }

    fn ofFlex(finder: *const Finder) Allocator.Error!?Frame {
        _ = finder;
        return null;
    }

    fn ofColumns(finder: *const Finder, columns: *const css_columns.Scratch, m: u32) Allocator.Error!Frame {
        const container = &columns.all()[m];
        const count: u32 = @intCast(container.columns.items.len);
        for (container.columns.items, 0..) |column, k| {
            const row = container.rows.items[column.row];
            if (k == row.first or row.shown <= 0 or column.is_hidden) continue;
            if (columns.cut.shown) |spot| if (!spot.holds(columns, m, @intCast(k))) continue;
            try finder.scratch.lines.append(finder.gpa, .{
                .axis = .column,
                .across = .{ column.at.x - container.gap, column.at.x },
                .along = .{ column.at.y, column.at.y + row.shown },
                .index = @intCast(k - 1),
                .count = count,
            });
        }
        return .{ .mode = container.mode, .content = .{} };
    }
};

/// The areas of a grid, whose tracks that did not collapse start and end where
/// `tracks` says.
const Areas = struct {
    finder: *const Finder,
    tracks: [2][]const [2]f32,
    cells: []const Cell,

    fn tracksOf(areas: *const Areas, axis: Axis) []const [2]f32 {
        return areas.tracks[@backingInt(axis)];
    }

    /// What the area holds that is in track `along` of the axis across `axis`,
    /// before gap `gap` of `axis` or, where `side` is 1, after it.
    fn cellOf(areas: *const Areas, axis: Axis, gap: usize, along: usize, side: usize) Cell {
        const width = areas.tracks[0].len;
        return switch (axis) {
            .column => areas.cells[along * width + gap + side],
            .row => areas.cells[(gap + side) * width + along],
        };
    }

    fn isCrossed(areas: *const Areas, axis: Axis, gap: usize, along: usize) bool {
        return areas.cellOf(axis, gap, along, 0).spans(axis);
    }

    fn isShown(areas: *const Areas, axis: Axis, gap: usize, along: usize) bool {
        const before = areas.cellOf(axis, gap, along, 0).is_occupied;
        const after = areas.cellOf(axis, gap, along, 1).is_occupied;
        return switch (areas.finder.rules.of(axis).visibility) {
            .all, .normal => true,
            .around => before or after,
            .between => before and after,
        };
    }

    fn isPainted(areas: *const Areas, axis: Axis, gap: usize, along: usize) bool {
        return areas.isShown(axis, gap, along) and !areas.isCrossed(axis, gap, along);
    }

    /// The end at `at` of a part of gap `gap` of `axis` that gap `crossing` of
    /// the other axis ends, beyond which lies part `beyond`.
    fn endAt(areas: *const Areas, axis: Axis, gap: usize, crossing: usize, beyond: usize, at: f32) End {
        const other = axis.other();
        const tracks = areas.tracksOf(other);
        const is_met = areas.isPainted(axis, gap, beyond) or areas.isPainted(other, crossing, gap) or areas.isPainted(other, crossing, gap + 1);
        return .{
            .at = at,
            .crossing = tracks[crossing + 1][0] - tracks[crossing][1],
            .line = if (is_met) areas.finder.rules.of(other).widthAt(crossing, tracks.len - 1, areas.finder.scale) else null,
        };
    }

    /// Appends the lines in the gaps of `axis`.
    fn gather(areas: *const Areas, axis: Axis) Allocator.Error!void {
        const finder = areas.finder;
        const rule = finder.rules.of(axis);
        const tracks = areas.tracksOf(axis);
        if (!rule.isShown() or tracks.len < 2) return;
        const other = axis.other();
        const parts = &finder.scratch.parts;
        for (0..tracks.len - 1) |gap| {
            parts.clearRetainingCapacity();
            const along = areas.tracksOf(other);
            for (along, 0..) |track, p| {
                try parts.append(finder.gpa, .{
                    .start = if (p == 0) .{ .at = track[0] } else areas.endAt(axis, gap, p - 1, p - 1, track[0]),
                    .end = if (p + 1 == along.len) .{ .at = track[1] } else areas.endAt(axis, gap, p, p + 1, track[1]),
                    .is_crossed = areas.isCrossed(axis, gap, p),
                    .is_shown = areas.isShown(axis, gap, p),
                    .is_joined = p != 0 and areas.isCrossed(other, p - 1, gap) and areas.isCrossed(other, p - 1, gap + 1),
                });
            }
            try finder.scratch.join(finder.gpa, rule, rule.breaks, .{
                .axis = axis,
                .across = .{ tracks[gap][1], tracks[gap + 1][0] },
                .along = undefined,
                .index = @intCast(gap),
                .count = @intCast(tracks.len - 1),
            });
        }
    }
};
