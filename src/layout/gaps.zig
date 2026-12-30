//! Where the lines in the gaps of a grid, a flex container or columns start
//! and end (css-gaps-1 §3.1). Layout notes the tracks of such a grid and the
//! gaps between the items and the lines of such a flex container, and paint
//! finds the lines in them from that.

const std = @import("std");
const Allocator = std.mem.Allocator;
const css_columns = @import("columns.zig");
const css_grid = @import("grid.zig");
const fragments = @import("fragments.zig");
const lane_gaps = @import("lane_gaps.zig");
const geometry = @import("../geometry.zig");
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
    /// The part of the container that it is in, in `Scratch.frames`.
    frame: u32 = 0,
};

/// A stretch of a gap that no other gap crosses (§3.1.2).
pub const Part = struct {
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
pub const End = struct {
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
    /// The lines of the container that `find` was last asked for, and how each
    /// part of it stands that has some.
    lines: std.ArrayList(Line) = .empty,
    frames: std.ArrayList(Frame) = .empty,
    /// Written by layout: what it noted of each container, by the index of its
    /// lengths, which the copies of a tape that it lays out share.
    noted: std.ArrayList(Noted) = .empty,
    /// Whose notes the lengths at an index write, where layout made them as a
    /// copy of those of an element.
    owners: std.ArrayList(u32) = .empty,
    /// The parts of the gap that `join` reads.
    parts: std.ArrayList(Part) = .empty,
    /// For each track of a grid, how many before it did not collapse.
    ordinals: [2]std.ArrayList(u32) = @splat(.empty),
    /// The lines of a flex container in a part of it, the gaps between their
    /// items there, and the gaps that end at the one between two lines, from its
    /// start on.
    flex_lines: std.ArrayList(PlacedLine) = .empty,
    between: std.ArrayList(Between) = .empty,
    met: std.ArrayList(Between) = .empty,
    /// The rows of a grid in a part of it.
    rows: std.ArrayList([2]f32) = .empty,
    /// What stands under each other in a container of columns, in a part of it.
    stretches: std.ArrayList(Stretch) = .empty,
    /// The items of a container of `grid-lanes` in a part of it.
    spots: std.ArrayList(lane_gaps.Spot) = .empty,

    pub fn deinit(scratch: *Scratch, gpa: Allocator) void {
        scratch.lines.deinit(gpa);
        scratch.frames.deinit(gpa);
        for (scratch.noted.items) |*noted| noted.deinit(gpa);
        scratch.noted.deinit(gpa);
        scratch.owners.deinit(gpa);
        scratch.parts.deinit(gpa);
        for (&scratch.ordinals) |*list| list.deinit(gpa);
        scratch.flex_lines.deinit(gpa);
        scratch.between.deinit(gpa);
        scratch.met.deinit(gpa);
        scratch.rows.deinit(gpa);
        scratch.stretches.deinit(gpa);
        scratch.spots.deinit(gpa);
        scratch.* = undefined;
    }

    /// Where layout notes the container whose lengths are at `index` once more,
    /// which stands in no bands until a walk through its columns notes some.
    fn startNotes(scratch: *Scratch, gpa: Allocator, index: u32) Allocator.Error!*Noted {
        const noted = try scratch.notedAt(gpa, index);
        noted.bands.clearRetainingCapacity();
        noted.ends.clearRetainingCapacity();
        return noted;
    }

    /// Where the notes are of the container whose lengths are at `index`.
    fn notedAt(scratch: *Scratch, gpa: Allocator, index: u32) Allocator.Error!*Noted {
        const noted = &scratch.noted;
        const owner = scratch.ownerOf(index);
        if (noted.items.len <= owner) try noted.appendNTimes(gpa, .{}, owner + 1 - noted.items.len);
        return &noted.items[owner];
    }

    fn ownerOf(scratch: *const Scratch, index: u32) u32 {
        return if (index < scratch.owners.items.len) scratch.owners.items[index] else index;
    }

    /// Has the lengths at `copy`, a copy of those at `index`, write the same
    /// notes, until `dropShares` drops them.
    pub fn shareNotes(scratch: *Scratch, gpa: Allocator, index: u32, copy: u32) Allocator.Error!void {
        const owners = &scratch.owners;
        const owner = scratch.ownerOf(index);
        try owners.ensureTotalCapacity(gpa, copy + 1);
        while (owners.items.len < copy) owners.appendAssumeCapacity(@intCast(owners.items.len));
        owners.appendAssumeCapacity(owner);
    }

    /// Drops the lengths from the index `count` on.
    pub fn dropShares(scratch: *Scratch, count: usize) void {
        if (count < scratch.owners.items.len) scratch.owners.shrinkRetainingCapacity(count);
    }

    /// Notes the grid whose lengths are at `index`, once its rows are placed:
    /// the one that `root` lays out, or item `subgrid` of its `items`, whose
    /// columns are the rows of `root` where `is_turned`.
    pub noinline fn noteGrid(scratch: *Scratch, gpa: Allocator, index: u32, root: *const css_grid.Layout, items: []const css_grid.Item, subgrid: ?usize, is_turned: bool) Allocator.Error!void {
        const noted = try scratch.startNotes(gpa, index);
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
            // The gaps of the other axis cross all of a grid of no items.
            if (all.count == 0) try tracks.append(gpa, .{ 0, all.size });
        }
        noted.lanes.axis = null;
        if (layout.stack.axis) |stacking| {
            @branchHint(.unlikely);
            const axis: Axis = if ((stacking == .vertical) != is_turned) .row else .column;
            const own = @backingInt(axis.other());
            var base: [2]f32 = .{ 0, 0 };
            if (subgrid) |item| for ([2]css_grid.Axis{ .horizontal, .vertical }, &base, root.placed.items[item].offset) |along, *at, offset| {
                at.* = offset + Tracks.insetsOf(items[item].subgrid.?, along)[0];
            };
            return noted.lanes.note(gpa, layout, items, axis, base, noted.tracks[own].items, scratch.ordinals[own].items);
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

    /// Forgets the lines of the flex container whose lengths are at `index` and
    /// the gaps between its items, before layout notes them again.
    pub fn startItems(scratch: *Scratch, gpa: Allocator, index: u32) Allocator.Error!void {
        const noted = try scratch.startNotes(gpa, index);
        noted.lines.clearRetainingCapacity();
        noted.between.clearRetainingCapacity();
    }

    /// Forgets the lines of that container, which `noteLine` then notes in order.
    pub fn startLines(scratch: *Scratch, gpa: Allocator, index: u32) Allocator.Error!void {
        (try scratch.notedAt(gpa, index)).lines.clearRetainingCapacity();
    }

    /// Notes the gap from `edges[0]` to `edges[1]` between two items that follow
    /// each other in a line of that container.
    pub fn noteItemGap(scratch: *Scratch, gpa: Allocator, index: u32, edges: [2]f32) Allocator.Error!void {
        const between = &(try scratch.notedAt(gpa, index)).between;
        try between.append(gpa, .{ .edges = edges, .index = @intCast(between.items.len) });
    }

    /// Notes a line of the flex container whose lengths are at `index`, which
    /// is `size` across it from `at` on and holds `count` items, after those it
    /// placed before. Where `mirrored` is the size of the container across, the
    /// lines run from its end.
    pub noinline fn noteLine(scratch: *Scratch, gpa: Allocator, index: u32, at: f32, size: f32, count: u32, mirrored: ?f32) Allocator.Error!void {
        const lines = &(try scratch.notedAt(gpa, index)).lines;
        const start = if (mirrored) |inner| inner - at - size else at;
        try lines.append(gpa, .{ .edges = .{ start, start + size }, .count = count });
    }

    /// The rows that layout noted of the grid whose lengths are at `index`, from
    /// the start of its content box.
    pub fn rowsOf(scratch: *const Scratch, index: u32) []const [2]f32 {
        const owner = scratch.ownerOf(index);
        return if (owner < scratch.noted.items.len) scratch.noted.items[owner].tracks[1].items else &.{};
    }

    /// Forgets where the `count` bands stand of the container whose lengths are
    /// at `index`, before the walk through its columns notes them again.
    pub fn startBands(scratch: *Scratch, gpa: Allocator, index: u32, count: usize) Allocator.Error!void {
        const noted = try scratch.notedAt(gpa, index);
        try noted.bands.resize(gpa, count);
        @memset(noted.bands.items, .{});
        noted.ends.clearRetainingCapacity();
    }

    /// Notes where band `band` of that container stands, and where each of its
    /// `count` items ends, which `noteEnd` then notes in order.
    pub fn noteBand(scratch: *Scratch, gpa: Allocator, index: u32, band: usize, placed: Band, count: u32) Allocator.Error!void {
        const noted = &scratch.noted.items[scratch.ownerOf(index)];
        try noted.ends.ensureUnusedCapacity(gpa, count);
        const own = &noted.bands.items[band];
        own.* = placed;
        own.first_end = @intCast(noted.ends.items.len);
    }

    /// Notes that the next item of the band noted last ends in `column`, at
    /// `bottom` of its flow.
    pub fn noteEnd(scratch: *Scratch, index: u32, column: u32, bottom: f32) void {
        scratch.noted.items[scratch.ownerOf(index)].ends.appendAssumeCapacity(.{ .column = column, .bottom = bottom });
    }

    /// What becomes of two lines of a gap whose insets have them reach over each
    /// other.
    const Overlap = enum {
        /// Each shows, so a color that is not opaque shows twice there.
        kept,
        /// They are one line.
        merged,
    };

    /// Appends the lines of a gap whose parts are `parts` (§3.1.3).
    pub fn join(scratch: *Scratch, gpa: Allocator, rule: *const Rule, breaks: gap_rules.Break, overlap: Overlap, gap: Line) Allocator.Error!void {
        const parts = scratch.parts.items;
        const lines = &scratch.lines;
        const first_line = lines.items.len;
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
            if (overlap == .merged and lines.items.len != first_line) {
                const before = &lines.items[lines.items.len - 1].along;
                if (from <= before[1]) {
                    before.* = .{ @min(before[0], from), @max(before[1], to) };
                    continue;
                }
            }
            var line = gap;
            line.along = .{ from, to };
            try lines.append(gpa, line);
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
    /// The lines of a flex container that wraps, in the order it places them,
    /// and the gaps between the items of each line of any flex container.
    lines: std.ArrayList(FlexLine) = .empty,
    between: std.ArrayList(Between) = .empty,
    /// Where columns put the rows of a grid, the lines of a row flex container or
    /// the items of a column one, from the top on.
    bands: std.ArrayList(Band) = .empty,
    /// Where the items of each line of a row flex container end there.
    ends: std.ArrayList(ItemEnd) = .empty,
    /// The items of a container of `grid-lanes`, which has no cells.
    lanes: lane_gaps.Noted = .{},

    /// The last column that a band stands in.
    fn lastColumn(noted: *const Noted) u32 {
        var last: u32 = 0;
        for (noted.bands.items) |*band| last = @max(last, band.last);
        return last;
    }

    /// Where the `count` items of `band` end, or none where the walk noted that
    /// of none.
    fn endsOf(noted: *const Noted, band: *const Band, count: u32) []const ItemEnd {
        const ends = noted.ends.items;
        return if (@as(usize, band.first_end) + count <= ends.len) ends[band.first_end..][0..count] else &.{};
    }

    fn deinit(noted: *Noted, gpa: Allocator) void {
        for (&noted.tracks) |*list| list.deinit(gpa);
        noted.cells.deinit(gpa);
        noted.lines.deinit(gpa);
        noted.between.deinit(gpa);
        noted.bands.deinit(gpa);
        noted.ends.deinit(gpa);
        noted.lanes.deinit(gpa);
        noted.* = undefined;
    }
};

/// A line of a flex container: where it starts and ends across the container,
/// and how many items it has.
const FlexLine = struct { edges: [2]f32, count: u32 };

/// What goes on by itself from one column to the next: a row of a grid, a line
/// of a row flex container or an item of a column one.
pub const Band = struct {
    /// Where it stood before the cut, from the start of the content box.
    natural: [2]f32 = .{ 0, 0 },
    /// Where it starts and ends in the flow, and the columns it does so in. The
    /// walk placed none whose first column comes after its last.
    top: f32 = 0,
    first: u32 = 1,
    bottom: f32 = 0,
    last: u32 = 0,
    /// The first of its items in `Noted.ends`, for a line of a row.
    first_end: u32 = 0,

    /// Where the band starts and ends in `slice` of its container, from the top
    /// of that, or null where it is not there. One that goes on under it ends
    /// with it.
    pub fn edgesIn(band: *const Band, slice: *const Slice) ?[2]f32 {
        if (band.first > slice.column or band.last < slice.column) return null;
        return .{
            if (band.first == slice.column) band.top - slice.start else 0,
            if (band.last == slice.column) band.bottom - slice.start else slice.height,
        };
    }
};

/// Where an item of a flex container ends in the flow of its columns.
const ItemEnd = struct { column: u32, bottom: f32 };

/// A line of a flex container in a part of it, and its gaps in
/// `Scratch.between`.
const PlacedLine = struct {
    edges: [2]f32,
    first: usize,
    end: usize,
    index: u32,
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

/// How the lines of a container stand on its tape, or those of a part of it
/// that stands in one column.
pub const Frame = struct {
    mode: style.WritingMode,
    /// The content box in the flow of `mode`, and whether its columns run from
    /// its right. A part starts at its own top, whatever stands there.
    content: Rect,
    is_rtl: bool = false,
    /// How far a part stands from the first column of its flow, where layout put
    /// the boxes in it on device pixels before it moved them.
    moved: f32 = 0,

    /// Where a line stands that is `width` wide in the middle of its gap, on a
    /// screen of `scale`.
    pub fn rectOf(frame: *const Frame, line: *const Line, width: f32, scale: f32) Rect {
        const from = (line.across[0] + line.across[1] - width) / 2;
        const long = line.along[1] - line.along[0];
        var rect: Rect = switch (line.axis) {
            .column => .{ .x = from, .y = line.along[0], .w = width, .h = long },
            .row => .{ .x = line.along[0], .y = from, .w = long, .h = width },
        };
        if (frame.is_rtl) rect.x = frame.content.w - rect.x - rect.w;
        rect.x += frame.content.x;
        rect.y += frame.content.y;
        // One as wide as its gap meets the boxes on both sides.
        if (frame.moved != 0 and line.axis == .column and width >= line.across[1] - line.across[0]) {
            rect.x = @round((rect.x - frame.moved) * scale) / scale + frame.moved;
        }
        return frame.mode.rectOf(rect, .{});
    }
};

/// Finds the lines that the container of `record` has by `rules`, on a screen
/// of `scale`, and writes them to the `lines` of its tape's scratch and how
/// they stand to its `frames`. An element that is no container with gaps has
/// none.
pub noinline fn find(tape: *const Tape, record: *const Tape.RareLayout, rules: *const Rules, scale: f32) Allocator.Error!void {
    const kept = tape.layout_scratch.?;
    const scratch = kept.gaps.?;
    scratch.lines.clearRetainingCapacity();
    scratch.frames.clearRetainingCapacity();
    var finder: Finder = .{ .gpa = kept.gpa, .tape = tape, .scratch = scratch, .record = record, .rules = rules, .scale = scale };
    const columns = tape.columnScratch();
    if (columns) |found| if (found.containerAt(record.node)) |m| return finder.ofColumns(found, m);
    if (record.display != .flex and record.display != .inline_flex) return;
    const is_grid = if (std.sort.binarySearch(Tape.Grid, tape.grids.items, record.node, orderGrid)) |found| tape.grids.items[found].template != null else false;
    if (columns) |found| if (Slices.of(&finder, found)) |made| {
        var slices = made;
        // The walk goes through none that no break may go through, so its rows
        // and lines stand as layout noted them (css-break-3 §3).
        const is_whole = finder.notedOf().bands.items.len == 0;
        while (slices.next()) |slice| {
            try scratch.frames.append(kept.gpa, if (is_whole) slice.wholeFrame() else slice.frame);
            const part = if (is_whole) null else &slice;
            try if (is_grid) finder.ofGrid(part) else finder.ofFlex(part);
        }
        return;
    };
    try scratch.frames.append(kept.gpa, finder.frameOf(tape.modeOf(record.node).flowRect(tape.nodes.items(.rect)[record.node], .{})));
    return if (is_grid) finder.ofGrid(null) else finder.ofFlex(null);
}

/// The part of a container that stands in one column.
pub const Slice = struct {
    frame: Frame,
    column: u32,
    /// Where it starts in the flow, and how far down from there what goes on in
    /// the next column stands.
    start: f32,
    height: f32,
    /// Where the content box starts and ends, from its top.
    content: [2]f32,

    /// How the container stands where it is all in this part.
    fn wholeFrame(slice: *const Slice) Frame {
        var frame = slice.frame;
        frame.content.y += slice.content[0];
        frame.content.h = slice.content[1] - slice.content[0];
        return frame;
    }
};

/// The parts of a container that stands in columns, from the first on. Its rows
/// may go on in columns after the last that its box is in.
const Slices = struct {
    finder: *const Finder,
    columns: *const css_columns.Scratch,
    place: fragments.Place,
    broken: []const fragments.Fragment,
    column: u32,
    last: u32,

    /// Those of the container of `finder`, or null for one in no column.
    fn of(finder: *const Finder, columns: *const css_columns.Scratch) ?Slices {
        const n = finder.record.node;
        if (n >= columns.cut.places.items.len) return null;
        const place = columns.cut.places.items[n];
        if (!place.isSet() or place.flow == css_columns.none) return null;
        return .{
            .finder = finder,
            .columns = columns,
            .place = place,
            .broken = columns.cut.fragmentsOf(n),
            .column = place.first,
            .last = @max(place.last, finder.notedOf().lastColumn()),
        };
    }

    fn next(slices: *Slices) ?Slice {
        const columns = slices.columns;
        const place = &slices.place;
        while (slices.column <= slices.last) {
            const k = slices.column;
            slices.column += 1;
            if (columns.cut.shown) |spot| if (!spot.holds(columns, place.flow, k)) continue;
            const container = &columns.all()[place.flow];
            if (k < container.columns.items.len) return slices.at(container, k);
        }
        return null;
    }

    fn at(slices: *const Slices, container: *const css_columns.Container, k: u32) Slice {
        const place = &slices.place;
        const finder = slices.finder;
        const tape = finder.tape;
        const n = finder.record.node;
        const mode = tape.modeOf(n);
        const ends = tape.nodes.items(.end);
        const column = &container.columns.items[k];
        const own = @min(k, place.last) - place.first;
        const start = if (k > place.last) column.start else if (own < slices.broken.len) slices.broken[own].start else place.top;
        var box = mode.flowRect(if (own < slices.broken.len) slices.broken[own].rect else tape.nodes.items(.rect)[n], .{});
        const from = &container.columns.items[place.first + own];
        box = fragments.exactAcross(box, container, from.by.x, finder.scale, mode);
        const height = if (k < place.last) box.h else @max(column.start + column.heightFor(n, ends) - start, box.h);
        if (k > place.last) {
            box.x += column.by.x - from.by.x;
            box.y = column.start + column.by.y;
            box.h = 0;
        }
        var framed = finder.frameOf(box);
        const padding = mode.flowEdges(tape.nodes.items(.layout)[n].padding);
        const top = @max(place.top + padding.top - start, 0);
        // A part starts at its own top, whatever stands there.
        framed.content.y = box.y;
        framed.content.h = box.h;
        framed.moved = column.by.x;
        return .{
            .frame = framed,
            .column = k,
            .start = start,
            .height = height,
            .content = .{ @min(top, box.h), if (k < place.last) box.h else std.math.clamp(place.bottom - padding.bottom - start, 0, box.h) },
        };
    }
};

fn orderGrid(node: u32, record: Tape.Grid) std.math.Order {
    return std.math.order(node, record.node);
}

pub const Finder = struct {
    gpa: Allocator,
    tape: *const Tape,
    scratch: *Scratch,
    record: *const Tape.RareLayout,
    rules: *const Rules,
    scale: f32,

    /// How the content of the container stands, whose box is `box` in its flow.
    fn frameOf(finder: *const Finder, box: Rect) Frame {
        const n = finder.record.node;
        const mode = finder.tape.modeOf(n);
        const padding = mode.flowEdges(finder.tape.nodes.items(.layout)[n].padding);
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

    /// The part of the container that the lines found last are in.
    pub fn frame(finder: *const Finder) u32 {
        return @intCast(finder.scratch.frames.items.len - 1);
    }

    /// What layout noted of the container.
    fn notedOf(finder: *const Finder) *const Noted {
        const noted = finder.scratch.noted.items;
        return if (finder.record.lengths < noted.len) &noted[finder.record.lengths] else &.{};
    }

    /// The lines of a grid, or of `slice` of one.
    fn ofGrid(finder: *const Finder, slice: ?*const Slice) Allocator.Error!void {
        const noted = finder.notedOf();
        // The items of a lane go on by themselves where they stack down.
        if (noted.lanes.axis == .row) return lane_gaps.find(finder, &noted.lanes, noted.tracks[0].items, 0, noted.bands.items, slice);
        var areas: Areas = .{
            .finder = finder,
            .tracks = .{ noted.tracks[0].items, noted.tracks[1].items },
            .cells = noted.cells.items,
            .row_count = noted.tracks[1].items.len,
        };
        if (slice) |part| {
            const rows = &finder.scratch.rows;
            rows.clearRetainingCapacity();
            if (noted.bands.items.len != areas.row_count) return;
            for (noted.bands.items, 0..) |*band, r| {
                const edges = band.edgesIn(part) orelse continue;
                if (rows.items.len == 0) areas.first_row = r;
                try rows.append(finder.gpa, edges);
            }
            if (rows.items.len == 0) return;
            // No gap stands under the last row of a part that goes on, so a line
            // goes down to its end. In lanes it ends with the row.
            if (part.column < noted.lastColumn() and noted.lanes.axis == null) rows.items[rows.items.len - 1][1] = part.height;
            areas.tracks[1] = rows.items;
        }
        if (noted.lanes.axis != null) return lane_gaps.find(finder, &noted.lanes, areas.tracks[1], areas.first_row, noted.bands.items, slice);
        inline for (.{ Axis.column, Axis.row }) |axis| try areas.gather(axis);
    }

    /// The lines between the items of each line of a flex container, or of
    /// `slice` of one, and between its lines (css-gaps-1 §3.1).
    fn ofFlex(finder: *const Finder, slice: ?*const Slice) Allocator.Error!void {
        const gpa = finder.gpa;
        const scratch = finder.scratch;
        const content = scratch.frames.items[finder.frame()].content;
        const main: Axis = if (finder.tape.nodes.items(.layout)[finder.record.node].direction == .row) .column else .row;
        // Where the content starts and ends, along each axis.
        const inner: [2][2]f32 = .{ .{ 0, content.w }, if (slice) |part| part.content else .{ 0, content.h } };
        const noted = finder.notedOf();
        const gaps: u32 = @intCast(noted.between.items.len);
        const line_count: u32 = if (finder.record.wrap == .nowrap) 1 else @intCast(noted.lines.items.len);
        const line_gaps = line_count -| 1;
        try finder.placeLines(slice, main, inner);
        const lines = scratch.flex_lines.items;
        const between = scratch.between.items;
        const rule = finder.rules.of(main);
        const line_rule = finder.rules.of(main.other());
        for (lines, 0..) |line, i| {
            const own = between[line.first..line.end];
            const next = if (i + 1 < lines.len) lines[i + 1] else null;
            if (rule.isShown()) {
                var part: Part = .{ .start = .{ .at = line.edges[0] }, .end = .{ .at = line.edges[1] } };
                for ([2]?PlacedLine{ if (i != 0) lines[i - 1] else null, next }, [2]u32{ line.index -% 1, line.index }) |beside, gap| {
                    const other = beside orelse continue;
                    const is_after = other.edges[0] >= line.edges[1];
                    const end = if (is_after) &part.end else &part.start;
                    end.crossing = if (is_after) other.edges[0] - line.edges[1] else line.edges[0] - other.edges[1];
                    end.line = line_rule.widthAt(gap, line_gaps, finder.scale);
                }
                for (own) |gap| {
                    scratch.parts.clearRetainingCapacity();
                    try scratch.parts.append(gpa, part);
                    try scratch.join(gpa, rule, .none, .kept, .{ .axis = main, .across = gap.edges, .along = undefined, .index = gap.index, .count = gaps, .frame = finder.frame() });
                }
            }
            const after = next orelse continue;
            if (!line_rule.isShown()) continue;
            scratch.met.clearRetainingCapacity();
            try scratch.met.appendSlice(gpa, own);
            try scratch.met.appendSlice(gpa, between[after.first..after.end]);
            std.sort.insertion(Between, scratch.met.items, {}, Between.isBefore);
            try finder.gatherParts(rule, gaps, inner[@backingInt(main)]);
            const is_down = after.edges[0] >= line.edges[1];
            // Browsers join the line between two lines of items across the gaps
            // that end at it, where those of a grid overlap.
            try scratch.join(gpa, line_rule, if (line_rule.breaks == .intersection) .intersection else .none, .merged, .{
                .axis = main.other(),
                .across = if (is_down) .{ line.edges[1], after.edges[0] } else .{ after.edges[1], line.edges[0] },
                .along = undefined,
                .index = line.index,
                .count = line_gaps,
                .frame = finder.frame(),
            });
        }
    }

    /// Writes the lines of the flex container and the gaps between their items,
    /// or those that stand in `slice` of it.
    fn placeLines(finder: *const Finder, slice: ?*const Slice, main: Axis, inner: [2][2]f32) Allocator.Error!void {
        const gpa = finder.gpa;
        const scratch = finder.scratch;
        const noted = finder.notedOf();
        const between = &scratch.between;
        scratch.flex_lines.clearRetainingCapacity();
        between.clearRetainingCapacity();
        const single = [1]FlexLine{.{ .edges = inner[@backingInt(main.other())], .count = @intCast(noted.between.items.len + 1) }};
        const is_single = finder.record.wrap == .nowrap;
        const lines: []const FlexLine = if (is_single) &single else noted.lines.items;
        var seen: usize = 0;
        var item: usize = 0;
        for (lines, 0..) |line, i| {
            const own = noted.between.items[seen..][0..line.count -| 1];
            seen += own.len;
            defer item += line.count;
            var placed: PlacedLine = .{ .edges = line.edges, .first = between.items.len, .end = undefined, .index = @intCast(i) };
            if (slice) |part| if (main == .column) {
                const band = finder.bandAt(i, lines.len, finder.record.wrap.isReversed()) orelse return;
                const edges = band.edgesIn(part) orelse continue;
                // The items of a line may stand off its edges.
                if (!is_single) {
                    placed.edges[0] = if (band.first == part.column) @max(edges[0] + line.edges[0] - band.natural[0], 0) else 0;
                    placed.edges[1] = if (band.last == part.column) @min(edges[1] + line.edges[1] - band.natural[1], part.height) else part.height;
                }
                // An item that no break goes through may stand past the end of
                // the column.
                const ends = noted.endsOf(band, line.count);
                if (band.last != part.column) for (ends) |end| {
                    if (end.column == part.column) placed.edges[1] = @max(placed.edges[1], end.bottom - part.start);
                };
                try finder.placeGaps(own, ends, part.column);
                placed.end = between.items.len;
                try scratch.flex_lines.append(gpa, placed);
                continue;
            };
            for (own, item..) |gap, at| {
                var moved = gap;
                if (slice) |part| if (main == .row) {
                    const count = noted.bands.items.len;
                    const a = finder.bandAt(if (finder.record.reverse) at + 1 else at, count, finder.record.reverse) orelse return;
                    const b = finder.bandAt(if (finder.record.reverse) at else at + 1, count, finder.record.reverse) orelse return;
                    const above = a.edgesIn(part) orelse continue;
                    const below = b.edgesIn(part) orelse continue;
                    if (a.last != b.first) continue;
                    moved.edges = .{ above[1] + gap.edges[0] - a.natural[1], below[0] + gap.edges[1] - b.natural[0] };
                };
                try between.append(gpa, moved);
            }
            placed.end = between.items.len;
            try scratch.flex_lines.append(gpa, placed);
        }
    }

    /// Writes the gaps `own` between the items of a line that end where `ends`
    /// says, those that stand in `column`. As in browsers, a gap goes on for as
    /// long as the item at its end does, whatever stands at its start.
    fn placeGaps(finder: *const Finder, own: []const Between, ends: []const ItemEnd, column: u32) Allocator.Error!void {
        for (own, 0..) |gap, i| {
            const item = if (finder.record.reverse) i else i + 1;
            if (item >= ends.len or ends[item].column >= column) try finder.scratch.between.append(finder.gpa, gap);
        }
    }

    /// The band of the `i`th of `count` lines or items, which stand from the end
    /// on where `is_reversed`.
    fn bandAt(finder: *const Finder, i: usize, count: usize, is_reversed: bool) ?*const Band {
        const bands = finder.notedOf().bands.items;
        const at = if (is_reversed) count - 1 - i else i;
        return if (at < bands.len) &bands[at] else null;
    }

    /// Writes the parts of the gap between two lines, which goes along `inner`, that
    /// the gaps `met`, whose lines are `rule`'s, leave between them. Where two
    /// of those overlap they end it as one (§3.3).
    fn gatherParts(finder: *const Finder, rule: *const Rule, count: u32, inner: [2]f32) Allocator.Error!void {
        const parts = &finder.scratch.parts;
        parts.clearRetainingCapacity();
        const met = finder.scratch.met.items;
        var start: End = .{ .at = inner[0] };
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
        try parts.append(finder.gpa, .{ .start = start, .end = .{ .at = inner[1] } });
    }

    /// The lines between the columns of container `m` and between its tiers, in
    /// each column of the container around that it stands in.
    fn ofColumns(finder: *const Finder, columns: *const css_columns.Scratch, m: u32) Allocator.Error!void {
        const container = &columns.all()[m];
        const rows = container.rows.items;
        var most: u32 = 0;
        for (0..rows.len) |r| most = @max(most, shownIn(container, r));
        // A container that says how many columns it has keeps the gaps beside
        // those that nothing filled.
        if (container.declared.column_count > 0) most = @max(most, container.count);
        var first: usize = 0;
        while (first < rows.len) {
            const outer = rows[first].outer;
            const start = first;
            while (first < rows.len and rows[first].outer == outer) first += 1;
            if (columns.cut.shown) |spot| if (!spot.holds(columns, m, rows[start].first)) continue;
            const tiers: Tiers = .{ .finder = finder, .container = container, .gaps = most -| 1 };
            try tiers.stack(start, first);
            const at = container.columns.items[rows[start].first].at;
            try finder.scratch.frames.append(finder.gpa, .{
                .mode = container.mode,
                .content = .{ .x = at.x - container.acrossOf(0), .y = at.y - rows[start].y, .w = container.inner },
                .is_rtl = container.is_rtl,
            });
            try tiers.gather();
        }
    }

    /// How many columns of row `r` of `container` show.
    fn shownIn(container: *const css_columns.Container, r: usize) u32 {
        const first = container.rows.items[r].first;
        var end = if (r + 1 < container.rows.items.len) container.rows.items[r + 1].first else container.columns.items.len;
        while (end > first and container.columns.items[end - 1].is_hidden) end -= 1;
        return @intCast(end - first);
    }
};

/// What stands under each other in a container of columns, in one column of the
/// container around.
const Stretch = struct {
    kind: enum {
        /// A row of columns, of which the first `columns` hold something.
        row,
        /// The gap between two tiers, which is gap `index` of them.
        gap,
        /// Elements that span the columns.
        span,
    },
    /// Where it starts and ends in the flow of the container around.
    edges: [2]f32,
    columns: u32 = 0,
    index: u32 = 0,
};

/// The rows of columns of a container in one column of the container around,
/// whose `Scratch.stretches` it reads.
const Tiers = struct {
    finder: *const Finder,
    container: *const css_columns.Container,
    /// How many gaps between columns there are.
    gaps: u32,

    /// Writes what stands from row `first` up to row `end` of the container.
    fn stack(tiers: *const Tiers, first: usize, end: usize) Allocator.Error!void {
        const container = tiers.container;
        tiers.finder.scratch.stretches.clearRetainingCapacity();
        const outer = container.rows.items[first].outer;
        var next: usize = 0;
        var is_under_span = false;
        for (container.rows.items[first..end], first..) |*row, r| {
            next = try tiers.stackGaps(next, outer, row.y);
            is_under_span = is_under_span or row.is_under_span;
            const count = Finder.shownIn(container, r);
            // What spans the columns may leave a row with nothing in it.
            if (row.shown <= 0 or count == 0) continue;
            try tiers.push(.{ .kind = .row, .edges = .{ row.y, row.y + row.shown }, .columns = count }, is_under_span);
            is_under_span = false;
        }
        _ = try tiers.stackGaps(next, outer, std.math.inf(f32));
    }

    /// Writes the gaps between tiers from gap `from` on that stand above `y` in
    /// column `outer`, and returns the one after them.
    fn stackGaps(tiers: *const Tiers, from: usize, outer: u32, y: f32) Allocator.Error!usize {
        const gaps = tiers.container.gaps.items;
        for (gaps[from..], from..) |gap, i| {
            if (gap.outer != outer) continue;
            if (gap.bottom > y + fragments.tolerance) return i;
            try tiers.push(.{ .kind = .gap, .edges = .{ gap.top, gap.bottom }, .index = @intCast(i) }, false);
        }
        return gaps.len;
    }

    /// Writes `stretch` under the one written last, and before it what spans the
    /// columns there.
    fn push(tiers: *const Tiers, stretch: Stretch, is_under_span: bool) Allocator.Error!void {
        const finder = tiers.finder;
        const stretches = &finder.scratch.stretches;
        if (stretches.last()) |last| {
            const is_apart = stretch.edges[0] > last.edges[1] + fragments.tolerance;
            if (is_apart or (is_under_span and last.kind == .row)) {
                try stretches.append(finder.gpa, .{ .kind = .span, .edges = .{ last.edges[1], stretch.edges[0] } });
            }
        }
        try stretches.append(finder.gpa, stretch);
    }

    /// Appends the lines in the gaps between the columns, and in those between
    /// the tiers.
    fn gather(tiers: *const Tiers) Allocator.Error!void {
        const finder = tiers.finder;
        const scratch = finder.scratch;
        const rules = finder.rules;
        const stretches = scratch.stretches.items;
        if (rules.column.isShown()) for (0..tiers.gaps) |gap| {
            scratch.parts.clearRetainingCapacity();
            for (0..stretches.len) |i| if (tiers.partOf(i, gap)) |part| try scratch.parts.append(finder.gpa, part);
            const breaks = if (rules.column.breaks == .normal) .intersection else rules.column.breaks;
            try scratch.join(finder.gpa, &rules.column, breaks, .kept, .{
                .axis = .column,
                .across = .{ tiers.startOf(gap + 1) - tiers.container.gap, tiers.startOf(gap + 1) },
                .along = undefined,
                .index = @intCast(gap),
                .count = tiers.gaps,
                .frame = finder.frame(),
            });
        };
        if (rules.row.isShown()) for (stretches, 0..) |stretch, i| {
            if (stretch.kind != .gap) continue;
            scratch.parts.clearRetainingCapacity();
            for (0..tiers.gaps + 1) |c| try scratch.parts.append(finder.gpa, .{
                .start = if (c == 0) .{ .at = 0 } else tiers.endBeside(i, c - 1, c),
                .end = if (c == tiers.gaps) .{ .at = @max(tiers.container.inner, tiers.startOf(c)) } else tiers.endBeside(i, c, c),
                .is_shown = tiers.isGapShown(i, c),
            });
            const breaks = if (rules.row.breaks == .normal) .none else rules.row.breaks;
            // Browsers join a line between two tiers across the columns, as
            // they do one between two lines of a flex container.
            try scratch.join(finder.gpa, &rules.row, breaks, .merged, .{
                .axis = .row,
                .across = stretch.edges,
                .along = undefined,
                .index = stretch.index,
                .count = @intCast(tiers.container.gaps.items.len),
                .frame = finder.frame(),
            });
        };
    }

    /// Where column `c` of each row starts.
    fn startOf(tiers: *const Tiers, c: usize) f32 {
        return @as(f32, @floatFromInt(c)) * (tiers.container.width + tiers.container.gap);
    }

    /// The stretch `by` after stretch `i`, or null for none.
    fn beside(tiers: *const Tiers, i: usize, by: isize) ?usize {
        const at = @as(isize, @intCast(i)) + by;
        return if (at >= 0 and at < tiers.finder.scratch.stretches.items.len) @intCast(at) else null;
    }

    /// Whether something stands in column `c` of stretch `i`. Where a container
    /// starts or ends with a gap, what spans the columns stands beyond it.
    fn isOccupied(tiers: *const Tiers, i: ?usize, c: usize) bool {
        const stretch = if (i) |found| tiers.finder.scratch.stretches.items[found] else return true;
        return stretch.kind != .row or c < stretch.columns;
    }

    fn isShown(visibility: gap_rules.Visibility, before: bool, after: bool) bool {
        return switch (visibility) {
            .all => true,
            .around => before or after,
            .between => before and after,
            .normal => unreachable,
        };
    }

    /// Whether the line in gap `gap` between two columns shows in stretch `i`,
    /// a row of them.
    fn isRowShown(tiers: *const Tiers, i: ?usize, gap: usize) bool {
        const found = i orelse return false;
        if (tiers.finder.scratch.stretches.items[found].kind != .row) return false;
        const declared = tiers.finder.rules.column.visibility;
        return isShown(if (declared == .normal) .between else declared, tiers.isOccupied(found, gap), tiers.isOccupied(found, gap + 1));
    }

    /// Whether the line in stretch `i`, a gap between two tiers, shows over
    /// column `c`.
    fn isGapShown(tiers: *const Tiers, i: usize, c: usize) bool {
        const declared = tiers.finder.rules.row.visibility;
        return isShown(if (declared == .normal) .all else declared, tiers.isOccupied(tiers.beside(i, -1), c), tiers.isOccupied(tiers.beside(i, 1), c));
    }

    /// The part of gap `gap` between two columns in stretch `i`, or null for the
    /// gap between two tiers, which splits it.
    fn partOf(tiers: *const Tiers, i: usize, gap: usize) ?Part {
        const stretch = tiers.finder.scratch.stretches.items[i];
        const start, const end = stretch.edges;
        switch (stretch.kind) {
            .gap => return null,
            .row => {
                const above = tiers.beside(i, -1);
                return .{
                    .start = tiers.endUnder(above, tiers.beside(i, -2), gap, start),
                    .end = tiers.endUnder(tiers.beside(i, 1), tiers.beside(i, 2), gap, end),
                    .is_shown = tiers.isRowShown(i, gap),
                    .is_joined = !tiers.isInside(gap) and above != null and tiers.finder.scratch.stretches.items[above.?].kind == .span,
                };
            },
            .span => {
                const is_inside = tiers.isInside(gap);
                return .{
                    .start = .{ .at = start },
                    .end = .{ .at = end },
                    .is_crossed = is_inside,
                    .is_shown = if (is_inside)
                        tiers.isRowShown(tiers.beside(i, -1), gap) or tiers.isRowShown(tiers.beside(i, 1), gap)
                    else
                        tiers.finder.rules.column.visibility == .all,
                    .is_joined = !is_inside,
                };
            },
        }
    }

    /// Whether gap `gap` between two columns is one that an element which spans
    /// them goes over. It reaches over none beside the columns that fit.
    fn isInside(tiers: *const Tiers, gap: usize) bool {
        return gap + 1 < tiers.container.count;
    }

    /// The end at `at` of the part of gap `gap` between two columns that is
    /// beside stretch `i`, beyond which stretch `beyond` stands.
    fn endUnder(tiers: *const Tiers, i: ?usize, beyond: ?usize, gap: usize, at: f32) End {
        const found = i orelse return .{ .at = at };
        const stretch = tiers.finder.scratch.stretches.items[found];
        if (stretch.kind != .gap) return .{ .at = at };
        const is_met = tiers.isRowShown(beyond, gap) or tiers.isGapShown(found, gap) or tiers.isGapShown(found, gap + 1);
        return .{
            .at = at,
            .crossing = stretch.edges[1] - stretch.edges[0],
            .line = if (is_met) tiers.finder.rules.row.widthAt(stretch.index, tiers.container.gaps.items.len, tiers.finder.scale) else null,
        };
    }

    /// The end of the part of stretch `i`, a gap between two tiers, that is over
    /// column `c`, at gap `gap` between two columns.
    fn endBeside(tiers: *const Tiers, i: usize, gap: usize, c: usize) End {
        const is_after = c > gap;
        const is_met = tiers.isGapShown(i, if (is_after) gap else gap + 1) or tiers.isRowShown(tiers.beside(i, -1), gap) or tiers.isRowShown(tiers.beside(i, 1), gap);
        return .{
            .at = tiers.startOf(gap + 1) - if (is_after) 0 else tiers.container.gap,
            .crossing = tiers.container.gap,
            .line = if (is_met) tiers.finder.rules.column.widthAt(gap, tiers.gaps, tiers.finder.scale) else null,
        };
    }
};

/// The areas of a grid, or of a part of it, whose tracks that did not collapse
/// start and end where `tracks` says.
const Areas = struct {
    finder: *const Finder,
    tracks: [2][]const [2]f32,
    /// What each area of the whole grid holds, row by row.
    cells: []const Cell,
    /// The first of `row_count` rows that `tracks` has.
    first_row: usize = 0,
    row_count: usize,

    fn tracksOf(areas: *const Areas, axis: Axis) []const [2]f32 {
        return areas.tracks[@backingInt(axis)];
    }

    /// What the area holds that is in track `along` of the axis across `axis`,
    /// before gap `gap` of `axis` or, where `side` is 1, after it.
    fn cellOf(areas: *const Areas, axis: Axis, gap: usize, along: usize, side: usize) Cell {
        const width = areas.tracks[0].len;
        return switch (axis) {
            .column => areas.cells[(areas.first_row + along) * width + gap + side],
            .row => areas.cells[(areas.first_row + gap + side) * width + along],
        };
    }

    /// Which gap of the whole grid `gap` of `axis` is, and how many there are.
    fn indexOf(areas: *const Areas, axis: Axis, gap: usize) [2]usize {
        return switch (axis) {
            .column => .{ gap, areas.tracks[0].len - 1 },
            .row => .{ areas.first_row + gap, areas.row_count - 1 },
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
        const index, const count = areas.indexOf(other, crossing);
        return .{
            .at = at,
            .crossing = tracks[crossing + 1][0] - tracks[crossing][1],
            .line = if (is_met) areas.finder.rules.of(other).widthAt(index, count, areas.finder.scale) else null,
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
            const index, const count = areas.indexOf(axis, gap);
            try finder.scratch.join(finder.gpa, rule, rule.breaks, .kept, .{
                .axis = axis,
                .across = .{ tracks[gap][1], tracks[gap + 1][0] },
                .along = undefined,
                .index = @intCast(index),
                .count = @intCast(count),
                .frame = finder.frame(),
            });
        }
    }
};
