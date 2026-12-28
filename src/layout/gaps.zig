//! Where the lines in the gaps of a grid, a flex container or columns start
//! and end (css-gaps-1 §3.1). Layout notes the tracks of such a grid and the
//! lines of such a flex container that wraps, and paint finds the lines in
//! their gaps from that and from where the items went.

const std = @import("std");
const assert = std.safety.assert;
const Allocator = std.mem.Allocator;
const css_baseline = @import("baseline.zig");
const css_columns = @import("columns.zig");
const css_grid = @import("grid.zig");
const css_position = @import("position.zig");
const geometry = @import("../geometry.zig");
const logical = @import("../css/logical.zig");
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

/// What layout notes of the containers with lines in their gaps, and what
/// paint keeps to find those lines.
pub const Scratch = struct {
    /// The lines of the container that `find` was last asked for.
    lines: std.ArrayList(Line) = .empty,
    /// Written by layout: what it noted of each container, by the index of its
    /// lengths, which the copies of a tape that it lays out share.
    noted: std.ArrayList(Noted) = .empty,
    /// The parts of the gap that `join` reads.
    parts: std.ArrayList(Part) = .empty,
    /// For each track of a grid, how many before it did not collapse.
    ordinals: [2]std.ArrayList(u32) = @splat(.empty),
    /// The items of a flex container in the order it places them, and the gaps
    /// between those of each line.
    items: std.ArrayList(Item) = .empty,
    between: std.ArrayList(Between) = .empty,
    /// The gaps that end at the one between two lines, from its start on.
    met: std.ArrayList(Between) = .empty,

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.lines.deinit(gpa);
        for (scratch.noted.items) |*noted| noted.deinit(gpa);
        scratch.noted.deinit(gpa);
        scratch.parts.deinit(gpa);
        for (&scratch.ordinals) |*list| list.deinit(gpa);
        scratch.items.deinit(gpa);
        scratch.between.deinit(gpa);
        scratch.met.deinit(gpa);
        scratch.* = undefined;
    }

    /// Where layout notes the container whose lengths are at `index`.
    fn notedAt(scratch: *Scratch, gpa: Allocator, index: u32) Allocator.Error!*Noted {
        const noted = &scratch.noted;
        if (noted.items.len <= index) try noted.appendNTimes(gpa, .{}, index + 1 - noted.items.len);
        return &noted.items[index];
    }

    /// Notes the grid whose lengths are at `index`, once its rows are placed:
    /// the one that `root` lays out, or item `subgrid` of its `items`, whose
    /// columns are the rows of `root` where `is_turned`.
    pub noinline fn noteGrid(scratch: *Scratch, gpa: Allocator, index: u32, root: *const css_grid.Layout, items: []const css_grid.Item, subgrid: ?usize, is_turned: bool) Allocator.Error!void {
        const noted = try scratch.notedAt(gpa, index);
        const layout = if (subgrid) |item| &root.subgrids.items[root.placed.items[item].child] else root;
        for (&noted.tracks, &scratch.ordinals, 0..) |*tracks, *ordinals, own| {
            const axis: css_grid.Axis = if ((own == 1) != is_turned) .vertical else .horizontal;
            const all: Tracks = .of(root, items, subgrid, axis);
            tracks.clearRetainingCapacity();
            ordinals.clearRetainingCapacity();
            try tracks.ensureTotalCapacity(gpa, all.count);
            try ordinals.ensureTotalCapacity(gpa, all.count + 1);
            for (0..all.count) |i| {
                ordinals.appendAssumeCapacity(@intCast(tracks.items.len));
                if (all.at(i)) |edges| tracks.appendAssumeCapacity(edges);
            }
            ordinals.appendAssumeCapacity(@intCast(tracks.items.len));
        }
        const width = noted.tracks[0].items.len;
        const cells = &noted.cells;
        try cells.resize(gpa, width * noted.tracks[1].items.len);
        @memset(cells.items, .{});
        for (layout.view, 0..) |*placed, i| {
            // An item of a subgrid is none of the grid's.
            if (placed.owner != layout.self) continue;
            const across = layout.itemTracks(if (is_turned) .vertical else .horizontal, i);
            const down = layout.itemTracks(if (is_turned) .horizontal else .vertical, i);
            const columns = .{ scratch.ordinals[0].items[across.start], scratch.ordinals[0].items[across.end] };
            const rows = .{ scratch.ordinals[1].items[down.start], scratch.ordinals[1].items[down.end] };
            for (rows[0]..rows[1]) |r| for (columns[0]..columns[1]) |c| {
                const cell = &cells.items[r * width + c];
                cell.is_occupied = true;
                if (c + 1 < columns[1]) cell.spans_column = true;
                if (r + 1 < rows[1]) cell.spans_row = true;
            };
        }
    }

    /// Notes a line of the flex container whose lengths are at `index`, which
    /// is `size` across it from `at` on and holds `count` items, after those it
    /// placed before, or as the first. Where `mirrored` is the size of the
    /// container across, the lines run from its end.
    pub noinline fn noteLine(scratch: *Scratch, gpa: Allocator, index: u32, is_first: bool, at: f32, size: f32, count: u32, mirrored: ?f32) Allocator.Error!void {
        const lines = &(try scratch.notedAt(gpa, index)).lines;
        if (is_first) lines.clearRetainingCapacity();
        const start = if (mirrored) |inner| inner - at - size else at;
        try lines.append(gpa, .{ .edges = .{ start, start + size }, .count = count });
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

/// The tracks of a grid along an axis, in its own order.
const Tracks = struct {
    layout: *const css_grid.Layout,
    /// The layout that sizes them: its own, or for a subgrid that takes them,
    /// that of a grid around it, whose tracks from `first` on they are.
    sizer: *const css_grid.Layout,
    first: usize = 0,
    count: usize,
    axis: usize,
    /// Where the content box of the sizer starts, from that of the grid.
    base: f32 = 0,
    /// What each track of a subgrid gives a gap of its own beside it
    /// (css-grid-2 §subgrid-gaps).
    half: f32 = 0,
    size: f32,

    fn of(root: *const css_grid.Layout, items: []const css_grid.Item, subgrid: ?usize, axis: css_grid.Axis) Tracks {
        const index = @backingInt(axis);
        const item = subgrid orelse return .{ .layout = root, .sizer = root, .count = root.trackCount(axis), .axis = index, .size = root.size[index] };
        const placed = &root.placed.items[item];
        const layout = &root.subgrids.items[placed.child];
        const declared = items[item].subgrid.?;
        if (!isSubgridded(declared, axis)) return .{ .layout = layout, .sizer = layout, .count = layout.trackCount(axis), .axis = index, .size = layout.size[index] };
        const insets = insetsOf(declared, axis);
        var tracks: Tracks = .{
            .layout = layout,
            .sizer = root,
            .first = placed.outer[index].start,
            .count = layout.trackCount(axis),
            .axis = index,
            .base = -(placed.offset[index] + insets[0]),
            .size = @max(placed.size[index] - insets[0] - insets[1], 0),
        };
        // The nearest grid around it that takes no tracks of its parent.
        var owner = placed.owner;
        while (owner != root.self) : (owner = root.placed.items[owner].owner) {
            const above = &root.placed.items[owner];
            const around = items[owner].subgrid.?;
            if (isSubgridded(around, axis)) continue;
            tracks.sizer = &root.subgrids.items[above.child];
            tracks.base += above.offset[index] + insetsOf(around, axis)[0];
            break;
        }
        tracks.half = (layout.gap[index] - tracks.sizer.gap[index]) / 2;
        return tracks;
    }

    fn isSubgridded(subgrid: *const css_grid.Subgrid, axis: css_grid.Axis) bool {
        return switch (axis) {
            .horizontal => subgrid.columns,
            .vertical => subgrid.rows,
        };
    }

    fn insetsOf(subgrid: *const css_grid.Subgrid, axis: css_grid.Axis) [2]f32 {
        return switch (axis) {
            .horizontal => .{ subgrid.insets.left, subgrid.insets.right },
            .vertical => .{ subgrid.insets.top, subgrid.insets.bottom },
        };
    }

    /// Where track `i` starts and ends from the start of the grid's content
    /// box, or null for one that collapsed.
    fn at(tracks: *const Tracks, i: usize) ?[2]f32 {
        const is_reversed = tracks.layout.is_reversed[tracks.axis];
        const before = if (is_reversed) tracks.count - 1 - i else i;
        const place = if (tracks.sizer.is_reversed[tracks.axis]) tracks.count - 1 - before else before;
        const track = &tracks.sizer.tracks[tracks.axis].items[tracks.first + place];
        if (track.is_collapsed) return null;
        var start = tracks.base + track.offset;
        var end = start + track.base;
        if (tracks.sizer != tracks.layout) {
            start = if (before == 0) 0 else start + tracks.half;
            end = if (before + 1 == tracks.count) tracks.size else end - tracks.half;
        }
        return if (is_reversed) .{ tracks.size - end, tracks.size - start } else .{ start, end };
    }
};

/// What layout notes of a container.
const Noted = struct {
    /// Where the columns and the rows of a grid that did not collapse start and
    /// end, and what each area of it holds, row by row.
    tracks: [2]std.ArrayList([2]f32) = @splat(.empty),
    cells: std.ArrayList(Cell) = .empty,
    /// The lines of a flex container that wraps, in the order it places them.
    lines: std.ArrayList(FlexLine) = .empty,

    fn deinit(noted: *Noted, gpa: Allocator) void {
        for (&noted.tracks) |*list| list.deinit(gpa);
        noted.cells.deinit(gpa);
        noted.lines.deinit(gpa);
        noted.* = undefined;
    }
};

/// A line of a flex container: where it starts and ends across the container,
/// and how many items it has.
const FlexLine = struct { edges: [2]f32, count: u32 };

/// An item of a flex container: its margin box along the container and what
/// its `auto` margins there are.
const Item = struct {
    edges: [2]f32,
    is_auto: [2]bool,
};

/// A gap between two items of a line of a flex container, which is gap `index`
/// of all of them.
const Between = struct {
    edges: [2]f32,
    index: u32,

    fn isBefore(_: void, a: Between, b: Between) bool {
        return a.edges[0] < b.edges[0];
    }
};

/// How the lines of a container stand on its tape.
pub const Frame = struct {
    mode: style.WritingMode,
    /// The content box in the flow of `mode`, and whether its columns run from
    /// its right.
    content: Rect,
    is_rtl: bool = false,

    /// Where a line stands that is `width` wide in the middle of its gap.
    pub fn rectOf(frame: *const Frame, line: *const Line, width: f32) Rect {
        const from = (line.across[0] + line.across[1] - width) / 2;
        const long = line.along[1] - line.along[0];
        var rect: Rect = switch (line.axis) {
            .column => .{ .x = from, .y = line.along[0], .w = width, .h = long },
            .row => .{ .x = line.along[0], .y = from, .w = long, .h = width },
        };
        if (frame.is_rtl) rect.x = frame.content.w - rect.x - rect.w;
        rect.x += frame.content.x;
        rect.y += frame.content.y;
        return frame.mode.rectOf(rect, .{});
    }

    /// Where the box at `rect` starts and ends along `axis` from the start of
    /// the content box, with `margin` around it.
    fn edgesOf(frame: *const Frame, rect: Rect, margin: geometry.Edges, axis: Axis) [2]f32 {
        const box = frame.mode.flowRect(rect, .{});
        const around = frame.mode.flowEdges(margin);
        const content = frame.content;
        return switch (axis) {
            .column => across: {
                const left = box.x - around.left - content.x;
                const right = box.x + box.w + around.right - content.x;
                break :across if (frame.is_rtl) .{ content.w - right, content.w - left } else .{ left, right };
            },
            .row => .{ box.y - around.top - content.y, box.y + box.h + around.bottom - content.y },
        };
    }
};

/// Finds the lines that the container of `record` has by `rules`, on a screen
/// of `scale`, writes them to the `lines` of its tape's scratch, and returns
/// how they stand. Null for an element that is no container with gaps.
pub noinline fn find(tape: *const Tape, record: *const Tape.RareLayout, rules: *const Rules, scale: f32) Allocator.Error!?Frame {
    const kept = tape.layout_scratch.?;
    const scratch = kept.gaps.?;
    scratch.lines.clearRetainingCapacity();
    const finder: Finder = .{ .gpa = kept.gpa, .tape = tape, .scratch = scratch, .record = record, .rules = rules, .scale = scale };
    if (tape.columnScratch()) |columns| if (columns.containerAt(record.node)) |m| return try finder.ofColumns(columns, m);
    if (record.display != .flex and record.display != .inline_flex) return null;
    if (std.sort.binarySearch(Tape.Grid, tape.grids.items, record.node, orderGrid)) |found| {
        if (tape.grids.items[found].template != null) return try finder.ofGrid();
    }
    return try finder.ofFlex();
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

    /// How the content box of the container stands.
    fn frameOf(finder: *const Finder) Frame {
        const tape = finder.tape;
        const n = finder.record.node;
        const nodes = tape.nodes.slice();
        const mode = tape.modeOf(n);
        const box = mode.flowRect(nodes.items(.rect)[n], .{});
        const padding = mode.flowEdges(nodes.items(.layout)[n].padding);
        return .{
            .mode = mode,
            .content = .{
                .x = box.x + padding.left,
                .y = box.y + padding.top,
                .w = @max(box.w - padding.left - padding.right, 0),
                .h = @max(box.h - padding.top - padding.bottom, 0),
            },
            .is_rtl = finder.record.is_rtl,
        };
    }

    /// What layout noted of the container.
    fn notedOf(finder: *const Finder) *const Noted {
        const noted = finder.scratch.noted.items;
        return if (finder.record.lengths < noted.len) &noted[finder.record.lengths] else &.{};
    }

    fn ofGrid(finder: *const Finder) Allocator.Error!Frame {
        const noted = finder.notedOf();
        const areas: Areas = .{ .finder = finder, .tracks = .{ noted.tracks[0].items, noted.tracks[1].items }, .cells = noted.cells.items };
        inline for (.{ Axis.column, Axis.row }) |axis| try areas.gather(axis);
        return finder.frameOf();
    }

    /// The lines between the items of each line of a flex container, and
    /// between its lines (css-gaps-1 §3.1).
    fn ofFlex(finder: *const Finder) Allocator.Error!Frame {
        const gpa = finder.gpa;
        const scratch = finder.scratch;
        const frame = finder.frameOf();
        const main: Axis = if (finder.tape.nodes.items(.layout)[finder.record.node].direction == .row) .column else .row;
        const inner = [2]f32{ frame.content.w, frame.content.h };
        const across = inner[@backingInt(main.other())];
        try finder.gatherItems(&frame, main);
        const single = [1]FlexLine{.{ .edges = .{ 0, across }, .count = @intCast(scratch.items.items.len) }};
        const lines: []const FlexLine = if (finder.record.wrap == .nowrap) &single else finder.notedOf().lines.items;
        try finder.gatherBetween(lines, main, inner[@backingInt(main)]);

        const gaps: u32 = @intCast(scratch.between.items.len);
        const line_gaps: u32 = @intCast(lines.len -| 1);
        const rule = finder.rules.of(main);
        const line_rule = finder.rules.of(main.other());
        var seen: usize = 0;
        for (lines, 0..) |line, i| {
            const own = scratch.between.items[seen..][0 .. line.count -| 1];
            seen += own.len;
            const next = if (i < line_gaps) lines[i + 1] else null;
            if (rule.isShown()) {
                var part: Part = .{ .start = .{ .at = line.edges[0] }, .end = .{ .at = line.edges[1] } };
                for ([2]?FlexLine{ if (i != 0) lines[i - 1] else null, next }, [2]usize{ i -% 1, i }) |beside, gap| {
                    const other = beside orelse continue;
                    const is_after = other.edges[0] >= line.edges[1];
                    const end = if (is_after) &part.end else &part.start;
                    end.crossing = if (is_after) other.edges[0] - line.edges[1] else line.edges[0] - other.edges[1];
                    end.line = line_rule.widthAt(gap, line_gaps, finder.scale);
                }
                for (own) |between| {
                    scratch.parts.clearRetainingCapacity();
                    try scratch.parts.append(gpa, part);
                    try scratch.join(gpa, rule, .none, .{ .axis = main, .across = between.edges, .along = undefined, .index = between.index, .count = gaps });
                }
            }
            const after = next orelse continue;
            if (!line_rule.isShown()) continue;
            scratch.met.clearRetainingCapacity();
            try scratch.met.appendSlice(gpa, own);
            try scratch.met.appendSlice(gpa, scratch.between.items[seen..][0 .. after.count -| 1]);
            std.sort.insertion(Between, scratch.met.items, {}, Between.isBefore);
            try finder.gatherParts(rule, gaps, inner[@backingInt(main)]);
            const is_down = after.edges[0] >= line.edges[1];
            try scratch.join(gpa, line_rule, if (line_rule.breaks == .intersection) .intersection else .none, .{
                .axis = main.other(),
                .across = if (is_down) .{ line.edges[1], after.edges[0] } else .{ after.edges[1], line.edges[0] },
                .along = undefined,
                .index = @intCast(i),
                .count = line_gaps,
            });
        }
        return frame;
    }

    /// Writes the parts of the gap between two lines, which is `size` long, that
    /// the gaps `met`, whose lines are `rule`'s, leave between them. Where two
    /// of those overlap they end it as one (§3.3).
    fn gatherParts(finder: *const Finder, rule: *const Rule, count: u32, size: f32) Allocator.Error!void {
        const parts = &finder.scratch.parts;
        parts.clearRetainingCapacity();
        const met = finder.scratch.met.items;
        var start: End = .{ .at = 0 };
        var i: usize = 0;
        while (i < met.len) {
            var edges = met[i].edges;
            var width = rule.widthAt(met[i].index, count, finder.scale);
            i += 1;
            // A gap between two items that lie over each other ends before it
            // starts.
            while (i < met.len and met[i].edges[0] <= @max(edges[0], edges[1])) : (i += 1) {
                edges[1] = @max(edges[1], met[i].edges[1]);
                width = @max(width, rule.widthAt(met[i].index, count, finder.scale));
            }
            const crossing = edges[1] - edges[0];
            try parts.append(finder.gpa, .{ .start = start, .end = .{ .at = edges[0], .crossing = crossing, .line = width } });
            start = .{ .at = edges[1], .crossing = crossing, .line = width };
        }
        try parts.append(finder.gpa, .{ .start = start, .end = .{ .at = size } });
    }

    /// Writes the items of the container in the order it places them.
    fn gatherItems(finder: *const Finder, frame: *const Frame, main: Axis) Allocator.Error!void {
        const tape = finder.tape;
        const items = &finder.scratch.items;
        items.clearRetainingCapacity();
        const rects = tape.nodes.items(.rect);
        const width = frame.mode.rectOf(.{ .w = frame.content.w, .h = frame.content.h }, .{}).w;
        const flow: logical.Flow = .{ .mode = frame.mode, .is_rtl = frame.is_rtl };
        const sides: [2]logical.Side = switch (main) {
            .column => .{ flow.sideOf(.left), flow.sideOf(.right) },
            .row => .{ flow.sideOf(.top), flow.sideOf(.bottom) },
        };
        var children: css_baseline.Children = .init(tape, finder.record.node);
        while (children.next()) |c| {
            const own = css_position.rareLayoutOf(tape, c);
            var item: Item = .{ .edges = frame.edgesOf(rects[c], css_position.marginOf(tape, &own, width), main), .is_auto = undefined };
            for (sides, &item.is_auto) |side, *is_auto| is_auto.* = switch (side) {
                inline else => |name| @field(own.margin, @tagName(name)) == .auto,
            };
            try items.append(finder.gpa, item);
        }
    }

    /// Writes the gaps between the items of each of `lines`, in a container
    /// `size` long.
    fn gatherBetween(finder: *const Finder, lines: []const FlexLine, main: Axis, size: f32) Allocator.Error!void {
        const between = &finder.scratch.between;
        between.clearRetainingCapacity();
        const record = finder.record;
        _ = main;
        const declared = @max(finder.tape.nodes.items(.layout)[record.node].gap + record.gap_percent * size, 0);
        var items = finder.scratch.items.items;
        for (lines) |line| {
            const own = items[0..@min(line.count, items.len)];
            items = items[own.len..];
            for (own[0 .. own.len -| 1], own[@min(own.len, 1)..]) |a, b| {
                const before, const after = if (record.reverse) .{ b, a } else .{ a, b };
                var edges = [2]f32{ before.edges[1], after.edges[0] };
                // Space that an `auto` margin takes is none of the gap's.
                const free = edges[1] - edges[0] - declared;
                if (before.is_auto[1] or after.is_auto[0]) {
                    const share = if (before.is_auto[1] and after.is_auto[0]) free / 2 else free;
                    if (before.is_auto[1]) edges[0] += share;
                    if (after.is_auto[0]) edges[1] -= share;
                }
                try between.append(finder.gpa, .{ .edges = edges, .index = @intCast(between.items.len) });
            }
        }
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
