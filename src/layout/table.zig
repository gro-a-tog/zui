//! One CSS table by CSS 2.2 chapter 17: its grid, column widths, row heights,
//! cell places and collapsed borders. Automatic layout, which §17.5.2.2
//! leaves to the user agent, follows WebKit's `AutoTableLayout`,
//! `FixedTableLayout` and `RenderTableSection`. Lengths are in logical
//! pixels, and a cell's size is its border box's.

const std = @import("std");
const assert = std.safety.assert;
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const css_alignment = @import("alignment.zig");
const inherit = @import("../inherit.zig");
const logical = @import("../css/logical.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const css_flows = @import("flows.zig");
const css_fragments = @import("fragments.zig");
const visibility = @import("../visibility.zig");
const Color = geometry.Color;

/// The largest width of a table where the percentages it declares leave none,
/// which the room it has cuts.
pub const endless: f32 = 1e6;

/// No element, no group, or no cell.
pub const none = std.math.maxInt(u32);

/// A width a cell or a column declares: CSS's `width` on it.
pub const Width = union(enum) {
    auto,
    /// The width of its border box, in logical pixels.
    fixed: f32,
    /// A fraction from 0 to 1 of the width of the table's content box.
    percent: f32,
};

/// Where a cell's content sits in the rows the cell spans: CSS's
/// `vertical-align` on a cell (§17.5.3).
pub const VerticalAlign = style.VerticalAlign;

/// One side of a border, as the collapsing model compares it.
pub const Side = struct {
    width: f32 = 0,
    style: style.BorderStyle = .none,
    color: Color = .transparent,
};

/// The four sides of a border.
pub const Border = struct {
    top: Side = .{},
    right: Side = .{},
    bottom: Side = .{},
    left: Side = .{},
};

/// The space a border takes inside a box on each side.
pub const Insets = geometry.Edges;

/// What kind of box a border belongs to, which decides between two borders
/// of one width and style in the collapsing model, a cell's first
/// (§17.6.2.1, rule 4).
pub const Precedence = enum(u3) { table, column_group, column, row_group, row, cell };

/// What the table as a whole declares.
pub const Options = struct {
    layout: style.TableLayout = .auto,
    /// The collapsing border model, where `spacing` counts for nothing.
    is_collapsed: bool = false,
    spacing: style.BorderSpacing = .{},
    /// Device pixels for each logical pixel, on which the halves of a
    /// collapsed border meet.
    scale: f32 = 1,
    /// Whether the first column is the rightmost.
    is_right_to_left: bool = false,
    /// Whether the table has a width that a column's percent is a part of.
    has_width: bool = true,
    /// Whether a column of a percent makes the largest width of the table
    /// what that percent takes.
    widening: Widening = .full,
};

pub const Widening = enum {
    none,
    /// Only where that width has an end, which the columns that share what
    /// percents of the whole table leave have not.
    finite,
    full,
};

pub const ColumnGroup = struct {
    node: u32,
    first: u32,
    count: u32,
    /// The width the group declares, which each column in it that
    /// declares none takes.
    width: Width = .auto,
    border: Border = .{},
};

pub const Column = struct {
    /// The column element, or `none` for a column only cells make.
    node: u32 = none,
    group: u32 = none,
    width: Width = .auto,
    border: Border = .{},
    /// Whether it or its group is `visibility: collapse`, which takes its
    /// width and the spacing after it out of the table (CSS 2.2 §17.5.5).
    is_collapsed: bool = false,
    /// Written by `collapse`: whether a border runs along the line that the
    /// column starts at.
    has_line: bool = false,
    /// Written by `measure`: the least and the largest width the column
    /// takes, the width that the cells and the column declare, which a
    /// spanning cell may change, and whether no cell in it has content.
    min: f32 = 0,
    max: f32 = 0,
    declared: Width = .auto,
    is_empty: bool = true,
    /// Written by `measure`: whether a cell of this column alone declares a
    /// width that is a length.
    has_fixed_cell: bool = false,
    /// Written by `measure` for fixed layout: what the border and the padding
    /// of a cell add to the percentage that its content box declares.
    extra: f32 = 0,
    /// Written by `sizeColumns`: where it starts from the left of the
    /// table's content box, and its width.
    offset: f32 = 0,
    size: f32 = 0,
    /// Written by `sizeColumns`: how far right the line that it starts at
    /// moved to stand on a device pixel.
    moved: f32 = 0,
};

pub const RowGroup = struct {
    /// The row group's element, or `none` for one CSS makes around rows
    /// that have none.
    node: u32,
    first: u32,
    count: u32 = 0,
    /// The least height it declares, where a percent is a part of the table's.
    height: Width = .auto,
    border: Border = .{},
};

pub const Row = struct {
    /// The row's element, or `none` for one CSS makes around cells that
    /// have none.
    node: u32 = none,
    group: u32 = 0,
    /// The height it declares, a fixed one, or null. `sizeRows` raises it to
    /// what its cells declare.
    height: ?f32 = null,
    /// The largest part of the height of its group, or of the table where the
    /// group declares none, that it or a cell of one row in it declares, or
    /// null.
    share: ?f32 = null,
    border: Border = .{},
    /// Whether it or its group is `visibility: collapse`, which takes its
    /// height and the spacing after it out of the table (CSS 2.2 §17.5.5).
    is_collapsed: bool = false,
    /// Written by `sizeRows`: where it starts from the top of the table's
    /// content box, its height, and how far its baseline is below its top.
    offset: f32 = 0,
    size: f32 = 0,
    baseline: f32 = 0,
    /// Written by `sizeRows`: whether a cell that spans rows starts in it.
    starts_span: bool = false,
};

/// How far right the lines at the two sides of a cell moved to device pixels.
pub const Moved = struct { left: f32 = 0, right: f32 = 0 };

pub const Cell = struct {
    /// The cell's element, or `none` for one that CSS makes and that has no
    /// box on the tape.
    node: u32 = none,
    /// Written by `addCell`: its first row and column.
    row: u32 = 0,
    column: u32 = 0,
    /// How many rows and columns it spans.
    rows: u32 = 1,
    columns: u32 = 1,
    width: Width = .auto,
    /// The limits of the width that it declares as lengths.
    min_width: f32 = 0,
    max_width: f32 = std.math.inf(f32),
    /// The height it declares, a fixed one, or null.
    height: ?f32 = null,
    vertical_align: VerticalAlign = .baseline,
    border: Border = .{},
    /// What its border and padding take on each side, as it declared them.
    insets: Insets = .{},
    /// Its padding alone.
    padding: Insets = .{},
    /// Whether the width and the height it declares are its content box's,
    /// to which `insets` is added, or the halves that collapsed borders leave.
    is_content_box: bool = false,
    /// Whether it has children, a border, padding or a background.
    has_content: bool = true,
    /// Whether it has children, which `empty-cells` reads.
    has_children: bool = true,
    /// Whether it paints no background and no border while it has no
    /// children, in the separated model, as `empty-cells: hide` asks.
    hides_empty: bool = false,
    /// Filled in by the caller before `measure`: the least and the largest
    /// width of its border box, with `used` for its border and padding,
    /// between its `min_width` and `max_width`.
    min: f32 = 0,
    max: f32 = 0,
    /// Filled in by the caller before `sizeRows`: the height of its border
    /// box at its width, with its content at the top, and how far its
    /// baseline is below its top, or null where it has no baseline.
    content: f32 = 0,
    ascent: ?f32 = null,
    /// Written by `collapse`: what the halves of its collapsed borders take
    /// on each side, which stand in for its declared border. Equal to the
    /// declared border in the separated model.
    used: Insets = .{},
    /// Written by layout: the `movedBy` that its padding makes up for.
    moved: Moved = .{},

    /// The least height of its border box: its content's or the one it
    /// declares.
    fn leastHeight(cell: *const Cell) f32 {
        return @max(cell.content, cell.height orelse 0);
    }

    /// How far its baseline is below its top, or 0 where it does not align
    /// one with its row's.
    fn alignedAscent(cell: *const Cell) f32 {
        const ascent = cell.ascent orelse return 0;
        return if (cell.vertical_align == .baseline and ascent > cell.used.top) ascent else 0;
    }
};

/// A caption of the table, and the side it goes.
pub const Caption = struct {
    node: u32,
    side: style.CaptionSide,
};

/// A border of the grid in the collapsing model: the winning side and
/// what it won with.
pub const Edge = struct {
    side: Side = .{},
    precedence: Precedence = .table,
    /// The cell whose border it is, as an index into `Table.cells`, or `none`
    /// for the border of another box.
    cell: u32 = none,

    /// Whether it draws, which a border whose style is `none` or `hidden`
    /// does not.
    pub fn isShown(edge: Edge) bool {
        return edge.side.width > 0 and !edge.side.style.isNone();
    }
};

pub const Table = struct {
    options: Options = .{},
    /// The table's element, or `none` for one that CSS makes and that has no
    /// box on the tape.
    node: u32 = none,
    border: Border = .{},
    column_groups: std.ArrayList(ColumnGroup) = .empty,
    columns: std.ArrayList(Column) = .empty,
    row_groups: std.ArrayList(RowGroup) = .empty,
    rows: std.ArrayList(Row) = .empty,
    cells: std.ArrayList(Cell) = .empty,
    captions: std.ArrayList(Caption) = .empty,
    /// While rows are added, for each column, the first row that no cell
    /// above covers.
    covered: std.ArrayList(u32) = .empty,
    /// Written by `finish`: the cell at each slot, row by row, or `none`.
    slots: std.ArrayList(u32) = .empty,
    /// Written by `collapse`: the borders along each row line, a row of
    /// `columns` for each of the rows and one more, and along each column
    /// line, a row of `columns` and one more for each row.
    across: std.ArrayList(Edge) = .empty,
    down: std.ArrayList(Edge) = .empty,
    /// Written by `collapse`: what the collapsed borders take inside the
    /// table's border box on each side.
    used: Insets = .{},
    /// Written by `measure`: the least and the largest width of the grid,
    /// with the spacing around and between its columns.
    min: f32 = 0,
    max: f32 = 0,
    /// Written by `sizeRows`: the height of the grid, with its spacing.
    height: f32 = 0,
    /// The columns the grid has, once `finish` ran.
    column_count: u32 = 0,
    /// How many rows and columns are collapsed, which only a table that
    /// has one pays for.
    collapsed_rows: u32 = 0,
    collapsed_columns: u32 = 0,
    /// Written by `measure`: what the collapsed columns and the spacing
    /// after each take of the grid's least and largest width.
    collapsed_min: f32 = 0,
    collapsed_max: f32 = 0,
    /// Written by `preparePaint`: whether `Scratch.late` has it.
    has_late_columns: bool = false,
    /// Filled in by the caller before it places the cells: whether the table
    /// has a definite height.
    is_height_definite: bool = false,
    /// Whether a cell of one column declares a width that is a length, which only
    /// a table with one pays for.
    has_fixed_cells: bool = false,
    /// Whether a row or a group of rows declares a part of the height around
    /// it, and whether a group of rows declares a height, which only a table
    /// with one pays for.
    has_shares: bool = false,
    has_group_heights: bool = false,
    /// Filled in by the caller before `measure`: the least width of its
    /// widest caption, with the caption's margins.
    caption_min: f32 = 0,
    /// Written by `measure` for a table that `options.widening` keeps from it:
    /// the largest width of the grid that `percentMax` gives, which it fills
    /// room up to though it asks for none.
    shared_max: f32 = 0,
    /// Written by `sizeColumns`: the width of the table's content box.
    inner_width: f32 = 0,
    /// Written by the pass going up: the width that it gave the table's box,
    /// before the box around it had a say.
    measured_width: f32 = 0,

    pub const empty: Table = .{};

    pub fn deinit(table: *Table, gpa: Allocator) void {
        table.column_groups.deinit(gpa);
        table.columns.deinit(gpa);
        table.row_groups.deinit(gpa);
        table.rows.deinit(gpa);
        table.cells.deinit(gpa);
        table.captions.deinit(gpa);
        table.covered.deinit(gpa);
        table.slots.deinit(gpa);
        table.across.deinit(gpa);
        table.down.deinit(gpa);
        table.* = undefined;
    }

    /// Empties the table for another build, keeping the room of its lists.
    pub fn reset(table: *Table, options: Options) void {
        table.options = options;
        table.node = none;
        table.border = .{};
        table.column_groups.clearRetainingCapacity();
        table.columns.clearRetainingCapacity();
        table.row_groups.clearRetainingCapacity();
        table.rows.clearRetainingCapacity();
        table.cells.clearRetainingCapacity();
        table.captions.clearRetainingCapacity();
        table.covered.clearRetainingCapacity();
        table.slots.clearRetainingCapacity();
        table.across.clearRetainingCapacity();
        table.down.clearRetainingCapacity();
        table.used = .{};
        table.is_height_definite = false;
        table.has_fixed_cells = false;
        table.has_shares = false;
        table.has_group_heights = false;
        table.has_late_columns = false;
        table.min = 0;
        table.max = 0;
        table.height = 0;
        table.column_count = 0;
        table.collapsed_rows = 0;
        table.collapsed_columns = 0;
        table.collapsed_min = 0;
        table.collapsed_max = 0;
        table.caption_min = 0;
        table.shared_max = 0;
        table.inner_width = 0;
        table.measured_width = 0;
    }

    /// What the horizontal spacing takes around and between the columns: none
    /// without a column (css-tables-3 §3.7).
    fn gapsAcross(table: *const Table) f32 {
        if (table.column_count == 0) return 0;
        return table.spacingAcross() * @as(f32, @floatFromInt(table.column_count + 1));
    }

    /// The least width of the table with `insets` for its border and padding:
    /// that of its columns and of its captions (css-tables-3 §3.8.1).
    pub fn leastWidth(table: *const Table, insets: Insets) f32 {
        return @max(table.min + insets.left + insets.right, table.caption_min);
    }

    /// The horizontal spacing, which the collapsing model has none of.
    pub fn spacingAcross(table: *const Table) f32 {
        return if (table.options.is_collapsed) 0 else @max(table.options.spacing.horizontal, 0);
    }

    /// The vertical spacing, as `spacingAcross`.
    pub fn spacingDown(table: *const Table) f32 {
        return if (table.options.is_collapsed) 0 else @max(table.options.spacing.vertical, 0);
    }

    /// Starts a group of columns, whose columns follow it.
    pub fn startColumnGroup(table: *Table, gpa: Allocator, node: u32, width: Width, border: Border) Allocator.Error!void {
        try table.column_groups.append(gpa, .{ .node = node, .first = @intCast(table.columns.items.len), .count = 0, .width = width, .border = border });
    }

    /// Adds `span` columns that one column element, or a group of columns
    /// with no column inside, stands for, in the last group started when
    /// `is_grouped`.
    pub fn addColumn(table: *Table, gpa: Allocator, column: Column, span: u32, is_grouped: bool) Allocator.Error!void {
        var added = column;
        added.group = if (is_grouped and table.column_groups.items.len != 0) @intCast(table.column_groups.items.len - 1) else none;
        for (0..@max(span, 1)) |_| try table.columns.append(gpa, added);
        if (added.group != none) table.column_groups.items[added.group].count += @max(span, 1);
        if (added.is_collapsed) table.collapsed_columns += @max(span, 1);
    }

    /// Starts a group of rows, whose rows follow it. A cell spans rows only
    /// within its group (HTML's table model).
    pub fn startGroup(table: *Table, gpa: Allocator, group: RowGroup) Allocator.Error!void {
        table.closeGroup();
        var added = group;
        added.first = @intCast(table.rows.items.len);
        added.count = 0;
        try table.row_groups.append(gpa, added);
        if (added.height != .auto) table.has_group_heights = true;
        if (added.height == .percent) table.has_shares = true;
        @memset(table.covered.items, 0);
    }

    /// Starts a row in the last group started.
    pub fn startRow(table: *Table, gpa: Allocator, row: Row) Allocator.Error!void {
        assert(table.row_groups.items.len != 0);
        var added = row;
        added.group = @intCast(table.row_groups.items.len - 1);
        try table.rows.append(gpa, added);
        table.row_groups.items[added.group].count += 1;
        table.collapsed_rows += @intFromBool(added.is_collapsed);
        if (added.share != null) table.has_shares = true;
    }

    /// Has the last row started declare at least `share` of the height around
    /// it, as a cell in it does.
    fn raiseShare(table: *Table, share: f32) void {
        const row = &table.rows.items[table.rows.items.len - 1];
        row.share = @max(row.share orelse 0, share);
        table.has_shares = true;
    }

    /// Adds a cell to the last row started, at the first slot that no cell
    /// before it in the row takes and no cell above covers with its rows,
    /// and returns its index.
    pub fn addCell(table: *Table, gpa: Allocator, cell: Cell) Allocator.Error!u32 {
        assert(table.rows.items.len != 0);
        const row: u32 = @intCast(table.rows.items.len - 1);
        var column: u32 = 0;
        // The cells of a row come in order, so the slot of a cell is past
        // the last cell of its row.
        if (table.cells.items.len != 0) {
            const last = table.cells.items[table.cells.items.len - 1];
            if (last.row == row) column = last.column + last.columns;
        }
        while (column < table.covered.items.len and table.covered.items[column] > row) column += 1;
        var added = cell;
        added.row = row;
        added.column = column;
        added.columns = @max(cell.columns, 1);
        added.rows = @max(cell.rows, 1);
        const end = column + added.columns;
        if (table.covered.items.len < end) {
            const old = table.covered.items.len;
            try table.covered.resize(gpa, end);
            @memset(table.covered.items[old..], 0);
        }
        for (table.covered.items[column..end]) |*until| until.* = @max(until.*, row + added.rows);
        try table.cells.append(gpa, added);
        if (added.columns == 1 and added.width == .fixed) table.has_fixed_cells = true;
        return @intCast(table.cells.items.len - 1);
    }

    /// Ends the last group: a cell that spans past its group's last row
    /// spans to it.
    fn closeGroup(table: *Table) void {
        if (table.row_groups.items.len == 0) return;
        const group = table.row_groups.items[table.row_groups.items.len - 1];
        const end = group.first + group.count;
        var i = table.cells.items.len;
        while (i > 0) {
            i -= 1;
            const cell = &table.cells.items[i];
            if (cell.row < group.first) break;
            if (cell.row + cell.rows > end) cell.rows = end - cell.row;
        }
    }

    /// Ends the build: counts the columns, which are as many as the column
    /// elements stand for or the cells reach, whichever is more, and notes
    /// the cell at each slot.
    pub fn finish(table: *Table, gpa: Allocator) Allocator.Error!void {
        table.closeGroup();
        var reached: u32 = 0;
        for (table.cells.items) |cell| reached = @max(reached, cell.column + cell.columns);
        const count: u32 = @intCast(@max(reached, table.columns.items.len));
        if (reached != 0 and reached < table.columns.items.len and table.options.layout != .fixed) table.dropColumns(reached);
        while (table.columns.items.len < count) try table.columns.append(gpa, .{});
        table.column_count = count;
        const rows = table.rows.items.len;
        try table.slots.resize(gpa, rows * count);
        @memset(table.slots.items, none);
        for (table.cells.items, 0..) |cell, i| {
            for (cell.row..cell.row + cell.rows) |r| {
                for (cell.column..cell.column + cell.columns) |c| table.slots.items[r * count + c] = @intCast(i);
            }
        }
        for (table.cells.items) |*cell| cell.used = cell.insets;
        if (table.options.is_right_to_left) table.mirror();
    }

    /// Leaves the columns from `reached` on, which no cell reaches, no width,
    /// no spacing and no border where nothing gives them a width
    /// (css-tables-3 §track-merging). A percent gives one only in a table that
    /// has a width.
    noinline fn dropColumns(table: *Table, reached: u32) void {
        for (table.columns.items[reached..]) |*column| {
            switch (table.elementWidth(column)) {
                .auto => {},
                .percent => if (table.options.has_width) continue,
                .fixed => continue,
            }
            column.border = .{};
            // Zero states no width, and its group's neither.
            column.width = .{ .fixed = 0 };
            if (!column.is_collapsed) table.collapsed_columns += 1;
            column.is_collapsed = true;
        }
    }

    /// Numbers the columns from the left in a table whose first is the
    /// rightmost (CSS 2.2 §17.5).
    fn mirror(table: *Table) void {
        const count = table.column_count;
        std.mem.reverse(Column, table.columns.items);
        for (table.column_groups.items) |*group| group.first = count - group.first - group.count;
        for (table.cells.items) |*cell| cell.column = count - cell.column - cell.columns;
        for (0..table.rows.items.len) |r| std.mem.reverse(u32, table.slots.items[r * count ..][0..count]);
    }

    /// The cell at row `r` and column `c`, or `none`.
    pub fn cellAt(table: *const Table, r: usize, c: usize) u32 {
        if (r >= table.rows.items.len or c >= table.column_count) return none;
        return table.slots.items[r * table.column_count + c];
    }

    // -- The collapsing border model, CSS 2.2 §17.6.2 ----------------------

    /// The border along row line `y`, which is above row `y`, over column
    /// `c`.
    pub fn edgeAcross(table: *const Table, y: usize, c: usize) Edge {
        return table.across.items[y * table.column_count + c];
    }

    /// The border along column line `x`, which is left of column `x`,
    /// beside row `r`.
    pub fn edgeDown(table: *const Table, r: usize, x: usize) Edge {
        return table.down.items[r * (table.column_count + 1) + x];
    }

    /// The widest border that shows along column line `x` at row line
    /// `y`, above it or below it, which a border along the row line covers
    /// at their joint.
    fn widestDown(table: *const Table, y: usize, x: usize) Edge {
        var widest: Edge = .{};
        if (y > 0) {
            const above = table.edgeDown(y - 1, x);
            if (above.isShown()) widest = above;
        }
        if (y < table.rows.items.len) {
            const below = table.edgeDown(y, x);
            if (below.isShown() and below.side.width > widest.side.width) widest = below;
        }
        return widest;
    }

    /// The widest border that shows along row line `y` at column line `x`,
    /// left of it or right of it, as `widestDown`.
    fn widestAcross(table: *const Table, y: usize, x: usize) Edge {
        var widest: Edge = .{};
        if (x > 0) {
            const before = table.edgeAcross(y, x - 1);
            if (before.isShown()) widest = before;
        }
        if (x < table.column_count) {
            const after = table.edgeAcross(y, x);
            if (after.isShown() and after.side.width > widest.side.width) widest = after;
        }
        return widest;
    }

    /// Chooses the border of each edge of the grid among the borders of the
    /// boxes that meet there, by the rules of §17.6.2.1, and writes what
    /// the halves of the chosen borders take inside each cell and the
    /// table, as §17.6.2 splits a border between the boxes on its two
    /// sides, and into the size of a cell that declares its content box's. The halves meet on a device pixel, and the half after the
    /// line, to the right or below, takes the odd pixel, as WebKit splits
    /// them.
    pub fn collapse(table: *Table, gpa: Allocator) Allocator.Error!void {
        const rows = table.rows.items.len;
        const count = table.column_count;
        try table.across.resize(gpa, (rows + 1) * count);
        try table.down.resize(gpa, rows * (count + 1));
        for (0..rows + 1) |y| {
            for (0..count) |c| table.across.items[y * count + c] = table.chooseAcross(y, c);
        }
        for (0..rows) |r| {
            for (0..count + 1) |x| table.down.items[r * (count + 1) + x] = table.chooseDown(r, x);
        }
        // Where cells overlap, a line through one has cells of others on it.
        for (table.cells.items) |cell| {
            for (cell.row + 1..cell.row + cell.rows) |y| {
                @memset(table.across.items[y * count + cell.column ..][0..cell.columns], .{});
            }
            for (cell.row..cell.row + cell.rows) |r| {
                @memset(table.down.items[r * (count + 1) + cell.column + 1 ..][0 .. cell.columns - 1], .{});
            }
        }
        for (table.columns.items, 0..) |*column, x| column.has_line = table.outermost(x).side.width > 0;
        const scale = table.options.scale;
        for (table.cells.items) |*cell| {
            const left = table.edgeDown(cell.row, cell.column);
            const right = table.edgeDown(cell.row, cell.column + cell.columns);
            const top = table.edgeAcross(cell.row, cell.column);
            const bottom = table.edgeAcross(cell.row + cell.rows, cell.column);
            const padding = cell.padding;
            cell.used = .{
                .top = padding.top + halfAfter(top, scale),
                .right = padding.right + halfBefore(right, scale),
                .bottom = padding.bottom + halfBefore(bottom, scale),
                .left = padding.left + halfAfter(left, scale),
            };
            if (!cell.is_content_box) continue;
            const across = (cell.used.left + cell.used.right) - (cell.insets.left + cell.insets.right);
            if (cell.width == .fixed) cell.width.fixed += across;
            if (cell.min_width > 0) cell.min_width += across;
            cell.max_width += across;
            if (cell.height) |*height| height.* += (cell.used.top + cell.used.bottom) - (cell.insets.top + cell.insets.bottom);
        }
        var used: Insets = .{};
        if (rows != 0 and count != 0) {
            used.left = halfBefore(table.outermost(0), scale);
            used.right = halfAfter(table.outermost(count), scale);
            var top: Edge = .{};
            var bottom: Edge = .{};
            for (0..count) |c| {
                const above = table.edgeAcross(0, c);
                const below = table.edgeAcross(rows, c);
                if (above.isShown() and above.side.width > top.side.width) top = above;
                if (below.isShown() and below.side.width > bottom.side.width) bottom = below;
            }
            used.top = halfBefore(top, scale);
            used.bottom = halfAfter(bottom, scale);
        }
        table.used = used;
    }

    /// The widest border on column line `x` in any row, as css-tables-3
    /// §border-conflict-resolution-algorithm has the sides of a table, where
    /// CSS 2.2 §17.6.2 reads the first row alone.
    fn outermost(table: *const Table, x: usize) Edge {
        var widest: Edge = .{};
        for (0..table.rows.items.len) |r| {
            const edge = table.edgeDown(r, x);
            if (edge.isShown() and edge.side.width > widest.side.width) widest = edge;
        }
        return widest;
    }

    /// The border chosen for row line `y` over column `c`: the cells above
    /// and below, their rows, their row groups where the line bounds one,
    /// the column, its group and the table at the table's top and bottom.
    fn chooseAcross(table: *const Table, y: usize, c: usize) Edge {
        const rows = table.rows.items.len;
        const above = if (y > 0) table.cellAt(y - 1, c) else none;
        const below = if (y < rows) table.cellAt(y, c) else none;
        // A line through a cell that spans it has no border.
        if (above != none and above == below) return .{};
        var chosen: Chosen = .{};
        if (above != none) chosen.offerCell(above, table.cells.items[above].border.bottom);
        if (below != none) chosen.offerCell(below, table.cells.items[below].border.top);
        if (y > 0) {
            const row = table.rows.items[y - 1];
            chosen.offer(row.border.bottom, .row);
            const group = table.row_groups.items[row.group];
            if (group.first + group.count == y) chosen.offer(group.border.bottom, .row_group);
        }
        if (y < rows) {
            const row = table.rows.items[y];
            chosen.offer(row.border.top, .row);
            const group = table.row_groups.items[row.group];
            if (group.first == y) chosen.offer(group.border.top, .row_group);
        }
        if (y == 0 or y == rows) {
            const column = table.columns.items[c];
            chosen.offer(if (y == 0) column.border.top else column.border.bottom, .column);
            if (column.group != none) {
                const group = table.column_groups.items[column.group];
                chosen.offer(if (y == 0) group.border.top else group.border.bottom, .column_group);
            }
            if (table.node != none) chosen.offer(if (y == 0) table.border.top else table.border.bottom, .table);
        }
        return chosen.result();
    }

    /// The border chosen for column line `x` beside row `r`: the cells left
    /// and right of it, the row and its group at the table's sides, the
    /// columns, their groups where the line bounds one, and the table at
    /// its sides.
    fn chooseDown(table: *const Table, r: usize, x: usize) Edge {
        const count = table.column_count;
        const before = if (x > 0) table.cellAt(r, x - 1) else none;
        const after = if (x < count) table.cellAt(r, x) else none;
        if (before != none and before == after) return .{};
        var chosen: Chosen = .{};
        // Of two borders that tie, the one nearer the first column wins,
        // which `offer` keeps when it comes first.
        const is_reversed = table.options.is_right_to_left;
        if (is_reversed and after != none) chosen.offerCell(after, table.cells.items[after].border.left);
        if (before != none) chosen.offerCell(before, table.cells.items[before].border.right);
        if (!is_reversed and after != none) chosen.offerCell(after, table.cells.items[after].border.left);
        const row = table.rows.items[r];
        const group = table.row_groups.items[row.group];
        if (x == 0) {
            chosen.offer(row.border.left, .row);
            chosen.offer(group.border.left, .row_group);
        }
        if (x == count) {
            chosen.offer(row.border.right, .row);
            chosen.offer(group.border.right, .row_group);
        }
        if (x > 0) {
            const column = table.columns.items[x - 1];
            chosen.offer(column.border.right, .column);
            if (column.group != none) {
                const owner = table.column_groups.items[column.group];
                if (owner.first + owner.count == x) chosen.offer(owner.border.right, .column_group);
            }
        }
        if (x < count) {
            const column = table.columns.items[x];
            chosen.offer(column.border.left, .column);
            if (column.group != none) {
                const owner = table.column_groups.items[column.group];
                if (owner.first == x) chosen.offer(owner.border.left, .column_group);
            }
        }
        if ((x == 0 or x == count) and table.node != none) chosen.offer(if (x == 0) table.border.left else table.border.right, .table);
        return chosen.result();
    }

    // -- Column widths, CSS 2.2 §17.5.2 -------------------------------------

    /// Finds the least and the largest width of each column and of the
    /// grid, from the cells' `min` and `max`, which the caller has filled
    /// in, and the widths the cells and the columns declare. Fixed layout
    /// reads the columns and the first row's cells alone (§17.5.2.1).
    pub fn measure(table: *Table) void {
        if (table.options.layout == .fixed) table.measureFixed() else table.measureAuto();
        if (table.collapsed_columns != 0) table.measureCollapsed();
    }

    /// `measure` for automatic layout.
    fn measureAuto(table: *Table) void {
        const columns = table.columns.items;
        for (columns) |*column| {
            column.min = 0;
            column.max = 0;
            column.declared = .auto;
            column.is_empty = true;
            column.has_fixed_cell = false;
        }
        if (table.has_fixed_cells) {
            for (table.cells.items) |cell| {
                if (cell.columns == 1 and cell.width == .fixed) columns[cell.column].has_fixed_cell = true;
            }
        }
        // A column element's width, or its group's, comes first, and a
        // fixed one is the least the column's largest width is.
        for (columns) |*column| {
            column.declared = table.elementWidth(column);
            switch (column.declared) {
                .fixed => |length| column.max = @max(column.max, length),
                .auto, .percent => {},
            }
        }
        // Cells that span one column (WebKit's `recalcColumn`).
        for (table.cells.items) |cell| {
            const column = &columns[cell.column];
            if (cell.has_content) column.is_empty = false;
            if (cell.columns != 1) {
                if (cell.max > 0) column.min = @max(column.min, 1);
                continue;
            }
            column.min = @max(column.min, cell.min);
            // In a column that its element or a cell gives a fixed width, a cell of
            // none of its own is no wider than its content must be
            // (css-tables-3 §outer-max-content).
            const most = if (cell.width != .auto) cell.max else switch (table.elementWidth(column)) {
                .fixed => |length| @max(cell.min, length),
                .auto, .percent => if (column.has_fixed_cell) cell.min else cell.max,
            };
            const is_largest = most > column.max;
            if (is_largest) column.max = most;
            switch (cell.width) {
                .fixed => |length| if (length >= 0 and column.declared != .percent) {
                    switch (column.declared) {
                        .fixed => |held| if (length > held or (length == held and is_largest)) {
                            column.declared = .{ .fixed = length };
                        },
                        .auto, .percent => column.declared = .{ .fixed = length },
                    }
                },
                .percent => |fraction| if (fraction > 0) switch (column.declared) {
                    .percent => |held| if (fraction > held) {
                        column.declared = .{ .percent = fraction };
                    },
                    .auto, .fixed => column.declared = .{ .percent = fraction },
                },
                .auto => {},
            }
        }
        for (columns) |*column| column.max = @max(column.max, column.min);
        table.spreadSpans();
        var min: f32 = 0;
        var max: f32 = 0;
        for (columns) |column| {
            min += column.min;
            max += column.max;
        }
        const spacing = table.gapsAcross();
        if (table.options.widening != .none) {
            max = @max(max, table.percentMax());
        } else {
            table.shared_max = table.percentMax() + spacing;
        }
        table.min = min + spacing;
        table.max = max + spacing;
    }

    /// The width in which each percent column has its largest width in its
    /// fraction, and the other columns theirs in what is left, up to a
    /// width no container has (css-tables-3 §computing-the-table-width), as
    /// WebKit's `AutoTableLayout::computeIntrinsicLogicalWidths` finds it, or
    /// nothing where there is no such width and the table takes none.
    fn percentMax(table: *const Table) f32 {
        const least = 1.0 / 12800.0;
        var left: f32 = 1;
        var width: f32 = 0;
        var others: f32 = 0;
        var is_endless = false;
        for (table.columns.items) |column| switch (column.declared) {
            .percent => |fraction| {
                const part = @min(fraction, left);
                is_endless = is_endless or (part < least and column.max > 0);
                width = @max(width, column.max / @max(part, least));
                left -= part;
            },
            .auto, .fixed => others += column.max,
        };
        is_endless = is_endless or (left < least and others > 0);
        if (is_endless and table.options.widening == .finite) return 0;
        return @min(@max(width, others / @max(left, least)), endless);
    }

    fn groupWidth(table: *const Table, group: u32) Width {
        return table.column_groups.items[group].width;
    }

    /// The width that the element of `column` states, or its group's, where
    /// zero states none.
    fn elementWidth(table: *const Table, column: *const Column) Width {
        const width = if (column.width == .auto and column.group != none) table.groupWidth(column.group) else column.width;
        return if (isZero(width)) .auto else width;
    }

    /// Gives the least and the largest width of each cell that spans
    /// columns to the columns it spans, the cells of fewer columns first,
    /// as WebKit's `calcEffectiveLogicalWidth` does: in proportion to the
    /// columns' fixed widths when all of them have one, and to their
    /// largest widths otherwise, never taking a column below its least.
    fn spreadSpans(table: *Table) void {
        const columns = table.columns.items;
        const spacing = table.spacingAcross();
        var span: u32 = 2;
        var longest: u32 = 1;
        for (table.cells.items) |cell| longest = @max(longest, cell.columns);
        while (span <= longest) : (span += 1) {
            for (table.cells.items) |cell| {
                if (cell.columns != span) continue;
                const first = cell.column;
                const end = first + cell.columns;
                // The cell's widths less the spacing between its columns.
                const gaps = spacing * @as(f32, @floatFromInt(cell.columns - 1));
                var cell_min = cell.min - gaps;
                var cell_max = cell.max - gaps;
                var span_min: f32 = 0;
                var span_max: f32 = 0;
                var fixed_width: f32 = 0;
                var all_fixed = true;
                var has_auto = false;
                for (columns[first..end]) |*column| {
                    switch (column.declared) {
                        .fixed => |length| if (length > 0) {
                            fixed_width += length;
                        } else {
                            has_auto = true;
                            all_fixed = false;
                            column.declared = .auto;
                        },
                        .auto => {
                            has_auto = true;
                            all_fixed = false;
                        },
                        .percent => all_fixed = false,
                    }
                    span_min += column.min;
                    span_max += column.max;
                }
                if (cell_min > span_min) {
                    if (all_fixed) {
                        var remaining = fixed_width;
                        for (columns[first..end]) |*column| {
                            if (remaining <= 0) break;
                            const length = column.declared.fixed;
                            const share = @max(column.min, cell_min * length / remaining);
                            remaining -= length;
                            cell_min -= share;
                            column.min = share;
                        }
                    } else {
                        var remaining_max = span_max;
                        var remaining_min = span_min;
                        for (columns[first..end]) |*column| {
                            if (remaining_max < 0) break;
                            const is_fixed = column.declared == .fixed and has_auto and fixed_width <= cell_min;
                            if (!is_fixed) continue;
                            const share = @max(column.min, column.declared.fixed);
                            fixed_width -= column.declared.fixed;
                            remaining_min -= column.min;
                            remaining_max -= column.max;
                            cell_min -= share;
                            column.min = share;
                        }
                        for (columns[first..end]) |*column| {
                            if (remaining_max < 0 or remaining_min >= cell_min) break;
                            const is_fixed = column.declared == .fixed and has_auto and fixed_width <= cell_min;
                            if (is_fixed) continue;
                            var share = @max(column.min, if (remaining_max != 0) cell_min * column.max / remaining_max else cell_min);
                            share = @min(column.min + (cell_min - remaining_min), share);
                            remaining_max -= column.max;
                            remaining_min -= column.min;
                            cell_min -= share;
                            column.min = share;
                        }
                    }
                }
                if (cell.width != .percent and cell_max > span_max) {
                    var remaining = span_max;
                    for (columns[first..end]) |*column| {
                        if (remaining < 0) break;
                        const share = @max(column.max, if (remaining != 0) cell_max * column.max / remaining else cell_max);
                        remaining -= column.max;
                        cell_max -= share;
                        column.max = share;
                    }
                }
                if (cell.has_content) {
                    for (columns[first..end]) |*column| column.is_empty = false;
                }
            }
        }
        for (columns) |*column| column.max = @max(column.max, column.min);
    }

    /// `measure` for fixed layout: each column's width from its column
    /// element, or else from the cell of the first row over it, as WebKit's
    /// `FixedTableLayout::calcWidthArray` reads them. The grid's least and
    /// largest width are the sum of the fixed widths.
    fn measureFixed(table: *Table) void {
        const columns = table.columns.items;
        var used: f32 = 0;
        for (columns) |*column| {
            column.declared = .auto;
            column.min = 0;
            column.max = 0;
            column.extra = 0;
            switch (column.width) {
                .fixed => |length| if (length > 0) {
                    column.declared = .{ .fixed = length };
                    used += length;
                },
                .percent => |fraction| if (fraction > 0) {
                    column.declared = .{ .percent = fraction };
                },
                .auto => {},
            }
        }
        if (table.rows.items.len != 0) {
            for (table.cells.items) |cell| {
                if (cell.row != 0) break;
                const span: f32 = @floatFromInt(cell.columns);
                for (columns[cell.column .. cell.column + cell.columns]) |*column| {
                    if (column.declared != .auto) continue;
                    switch (cell.width) {
                        .fixed => |length| if (length > 0) {
                            const part = @max(length, cell.used.left + cell.used.right) / span;
                            column.declared = .{ .fixed = part };
                            used += part;
                        },
                        .percent => |fraction| if (fraction > 0) {
                            column.declared = .{ .percent = fraction / span };
                            if (cell.is_content_box) column.extra = (cell.used.left + cell.used.right) / span;
                        },
                        .auto => {},
                    }
                }
            }
        }
        const spacing = table.gapsAcross();
        table.min = used + spacing;
        table.max = used + spacing;
    }

    /// Takes the collapsed columns and the spacing after each out of the
    /// grid's least and largest width, and notes what they took, which
    /// `sizeColumns` gives back while it shares a width: CSS 2.2 §17.5.5
    /// sizes the columns as though a collapsed one showed, and then makes
    /// its space available, as WebKit narrows the table by it.
    fn measureCollapsed(table: *Table) void {
        const spacing = table.spacingAcross();
        var min: f32 = 0;
        var max: f32 = 0;
        for (table.columns.items) |column| {
            if (!column.is_collapsed) continue;
            const fixed: f32 = switch (column.declared) {
                .fixed => |length| length,
                .auto, .percent => 0,
            };
            const least = if (table.options.layout == .fixed) fixed else column.min;
            const most = if (table.options.layout == .fixed) fixed else column.max;
            min += least + spacing;
            max += most + spacing;
        }
        table.min -= min;
        table.max -= max;
        if (table.shared_max > 0) table.shared_max -= max;
        table.collapsed_min = min;
        table.collapsed_max = max;
    }

    /// Shares `width`, the width of the table's content box, among the
    /// columns, and writes where each starts and how wide it is. Automatic
    /// layout gives each column its least width, then percent columns
    /// their fraction, then fixed columns their width, then the rest to the
    /// columns with neither in proportion to their largest widths, as
    /// WebKit's `AutoTableLayout::layout` does (§17.5.2.2).
    pub fn sizeColumns(table: *Table, width: f32) void {
        table.inner_width = width;
        if (table.collapsed_columns != 0) return table.sizeCollapsed(width);
        const spacing = table.spacingAcross();
        const available_width = width - table.gapsAcross();
        if (table.options.layout == .fixed) table.sizeFixed(available_width) else table.sizeAuto(available_width);
        const columns = table.columns.items;
        var offset = spacing;
        if (!table.options.is_collapsed) {
            for (columns) |*column| {
                column.offset = offset;
                offset += column.size + spacing;
            }
            return;
        }
        for (columns, 0..) |*column, i| {
            const end = offset + column.size;
            column.offset = table.lineAt(i, offset);
            column.moved = column.offset - offset;
            column.size = (if (i + 1 == columns.len) end else table.lineAt(i + 1, end)) - column.offset;
            offset = end + spacing;
        }
    }

    /// Where the line that column `x` starts at stands, which the widths of the
    /// columns before it put at `offset`. One that a border runs along stands on
    /// a whole device pixel, so that the halves of the border meet on one. Of
    /// two pixels as near, the first keeps the odd half where `halfAfter` puts
    /// it.
    fn lineAt(table: *const Table, x: usize, offset: f32) f32 {
        const scale = table.options.scale;
        return if (table.columns.items[x].has_line) @ceil(offset * scale - 0.5) / scale else offset;
    }

    /// `sizeColumns` for a grid with collapsed columns: shares `width` and
    /// what `measureCollapsed` took out, between the least and the largest,
    /// as though they showed, and then gives each collapsed column no width
    /// and no spacing after it, so that the columns after it move over
    /// (CSS 2.2 §17.5.5).
    fn sizeCollapsed(table: *Table, width: f32) void {
        const spacing = table.spacingAcross();
        const range = table.max - table.min;
        const part = if (range > 0) std.math.clamp((width - table.min) / range, 0, 1) else @as(f32, if (width > table.min) 1 else 0);
        const full = width + std.math.lerp(table.collapsed_min, table.collapsed_max, part);
        const available_width = full - table.gapsAcross();
        if (table.options.layout == .fixed) table.sizeFixed(available_width) else table.sizeAuto(available_width);
        var offset = spacing;
        for (table.columns.items) |*column| {
            column.offset = offset;
            if (column.is_collapsed) {
                column.size = 0;
                continue;
            }
            offset += column.size + spacing;
        }
    }

    fn sizeAuto(table: *Table, table_width: f32) void {
        const columns = table.columns.items;
        var available = table_width;
        var has_percent = false;
        var fixed_count: u32 = 0;
        var auto_count: u32 = 0;
        var empty_count: u32 = 0;
        var total_auto: ?f32 = null;
        var total_fixed: f32 = 0;
        var total_percent: f32 = 0;
        var auto_least: f32 = 0;
        for (columns) |*column| {
            column.size = column.min;
            available -= column.min;
            switch (column.declared) {
                .fixed => {
                    fixed_count += 1;
                    total_fixed += column.max;
                },
                .percent => |fraction| {
                    has_percent = true;
                    total_percent += fraction;
                },
                .auto => if (column.is_empty) {
                    empty_count += 1;
                } else {
                    auto_count += 1;
                    total_auto = (total_auto orelse 0) + column.max;
                    auto_least += column.min;
                },
            }
        }
        if (available > 0 and has_percent) {
            for (columns) |*column| switch (column.declared) {
                .percent => |fraction| {
                    const size = @max(column.min, fraction * table_width);
                    available += column.size - size;
                    column.size = size;
                },
                .auto, .fixed => {},
            };
            if (total_percent > 1) {
                var excess = table_width * (total_percent - 1);
                var i = columns.len;
                while (i > 0) {
                    i -= 1;
                    const column = &columns[i];
                    if (column.declared != .percent) continue;
                    const reduction = @min(column.size, excess);
                    excess -= reduction;
                    const size = @max(column.min, column.size - reduction);
                    available += column.size - size;
                    column.size = size;
                }
            }
        }
        if (available > 0) {
            for (columns) |*column| switch (column.declared) {
                .fixed => |length| if (length > column.size) {
                    available += column.size - length;
                    column.size = length;
                },
                .auto, .percent => {},
            };
        }
        if (available > 0 and auto_count != 0) {
            available += auto_least;
            const equal: ?f32 = if (total_auto.? == 0) available / @as(f32, @floatFromInt(auto_count)) else null;
            var total = total_auto.?;
            for (columns) |*column| {
                if (column.declared != .auto or column.is_empty) continue;
                const candidate = equal orelse (available * column.max / total);
                column.size = @max(column.size, candidate);
                available -= column.size;
                if (equal == null) {
                    total -= column.max;
                    if (total <= 0) break;
                }
            }
        }
        if (available > 0 and fixed_count != 0) {
            var total = total_fixed;
            for (columns) |*column| {
                if (column.declared != .fixed) continue;
                if (total <= 0) break;
                const share = available * column.max / total;
                available -= share;
                total -= column.max;
                column.size += share;
            }
        }
        if (available > 0 and has_percent and total_percent < 1) {
            var total = total_percent;
            for (columns) |*column| switch (column.declared) {
                .percent => |fraction| {
                    const share = available * fraction / total;
                    available -= share;
                    total -= fraction;
                    column.size += share;
                    if (available == 0 or total == 0) break;
                },
                .auto, .fixed => {},
            };
        }
        if (available > 0 and columns.len > empty_count) {
            var total: u32 = @intCast(columns.len - empty_count);
            var i = columns.len;
            while (i > 0 and total > 0) {
                i -= 1;
                const column = &columns[i];
                if (column.declared == .auto and column.is_empty) continue;
                const share = available / @as(f32, @floatFromInt(total));
                available -= share;
                total -= 1;
                column.size += share;
            }
        }
        if (available > 0 and empty_count != 0 and columns.len == empty_count) {
            const share = available / @as(f32, @floatFromInt(empty_count));
            for (columns) |*column| column.size = share;
            available = 0;
        }
        if (available < 0) available = shrink(columns, available, .auto);
        if (available < 0) available = shrink(columns, available, .fixed);
        if (available < 0) _ = shrink(columns, available, .percent);
    }

    /// Takes `available`, which is negative, from the columns of one kind
    /// in proportion to how far each is over its least width, from the
    /// last, as WebKit's `shrinkCellWidthForType` does, and returns what is
    /// left to take.
    fn shrink(columns: []Column, available: f32, comptime kind: std.meta.Tag(Width)) f32 {
        var left = available;
        var beyond: f32 = 0;
        for (columns) |column| {
            if (column.declared == kind) beyond += column.size - column.min;
        }
        var i = columns.len;
        while (i > 0 and beyond > 0) {
            i -= 1;
            const column = &columns[i];
            if (column.declared != kind) continue;
            const over = column.size - column.min;
            const reduce = left * over / beyond;
            column.size += reduce;
            left -= reduce;
            beyond -= over;
            if (left >= 0) break;
        }
        return left;
    }

    /// `sizeColumns` for fixed layout, as WebKit's `FixedTableLayout::layout`
    /// shares `table_width`: fixed and percent columns take their widths,
    /// and the other columns share what is left equally. A table of none that is
    /// wider than all of them gives the rest to its fixed columns in proportion,
    /// or else to its percent ones (§17.5.2.1, css-tables-3
    /// §distributing-width-to-columns).
    fn sizeFixed(table: *Table, table_width: f32) void {
        const columns = table.columns.items;
        var auto_count: u32 = 0;
        var total_fixed: f32 = 0;
        var total_percent_width: f32 = 0;
        var total_percent: f32 = 0;
        for (columns) |*column| {
            column.size = 0;
            switch (column.declared) {
                .fixed => |length| {
                    column.size = length;
                    total_fixed += length;
                },
                .percent => |fraction| {
                    column.size = fraction * table_width + column.extra;
                    total_percent_width += column.size;
                    total_percent += fraction;
                },
                .auto => auto_count += 1,
            }
        }
        var total = total_fixed + total_percent_width;
        if (auto_count == 0 or total > table_width) {
            if (total != table_width) {
                if (total_fixed != 0 and total < table_width) {
                    const part = (table_width - total_percent_width) / total_fixed;
                    total_fixed = 0;
                    for (columns) |*column| {
                        if (column.declared != .fixed) continue;
                        column.size *= part;
                        total_fixed += column.size;
                    }
                }
                if (total_percent != 0) {
                    const remaining = table_width - total_fixed;
                    const desired = total_percent_width;
                    total_percent_width = 0;
                    for (columns) |*column| {
                        if (column.declared != .percent) continue;
                        column.size = if (desired != 0) column.size * remaining / desired else 0;
                        total_percent_width += column.size;
                    }
                }
                total = total_fixed + total_percent_width;
            }
        } else {
            var remaining = table_width - total;
            var count = auto_count;
            for (columns) |*column| {
                if (column.declared != .auto) continue;
                const share = remaining / @as(f32, @floatFromInt(count));
                column.size = share;
                remaining -= share;
                count -= 1;
            }
            total = table_width;
        }
        if (total < table_width and columns.len != 0) {
            var remaining = table_width - total;
            var count = columns.len;
            while (count > 0) {
                const share = remaining / @as(f32, @floatFromInt(count));
                remaining -= share;
                count -= 1;
                columns[count].size += share;
            }
        }
    }

    /// The width of the border box of cell `i`: its columns and the spacing
    /// between them.
    pub fn cellWidth(table: *const Table, i: usize) f32 {
        const cell = table.cells.items[i];
        const columns = shownOf(Column, table.columns.items[cell.column..][0..cell.columns]);
        if (columns.len == 0) return 0;
        const last = columns[columns.len - 1];
        return last.offset + last.size - columns[0].offset;
    }

    /// How far the lines that cell `i` stands between moved to device pixels.
    pub fn movedBy(table: *const Table, i: usize) Moved {
        const cell = table.cells.items[i];
        const columns = table.columns.items;
        const end = cell.column + cell.columns;
        return .{ .left = columns[cell.column].moved, .right = if (end < columns.len) columns[end].moved else 0 };
    }

    /// The tracks a cell spans up to the last that shows, since the spacing
    /// before a collapsed track goes with it (CSS 2.2 §17.5.5).
    fn shownOf(comptime Track: type, tracks: []const Track) []const Track {
        var len = tracks.len;
        while (len > 0 and tracks[len - 1].is_collapsed) len -= 1;
        return tracks[0..len];
    }

    /// How much of a cell shows: nothing where every row or every column it
    /// spans is collapsed, and what is inside its box where some are (CSS 2.2
    /// §17.5.5).
    const Shown = enum { nothing, box, all };

    fn shownPartOf(table: *const Table, cell: *const Cell) Shown {
        if (table.collapsed_columns + table.collapsed_rows == 0) return .all;
        const columns = countCollapsed(Column, table.columns.items[cell.column..][0..cell.columns]);
        const rows = countCollapsed(Row, table.rows.items[cell.row..][0..cell.rows]);
        if (columns == cell.columns or rows == cell.rows) return .nothing;
        return if (columns + rows != 0) .box else .all;
    }

    fn countCollapsed(comptime Track: type, tracks: []const Track) usize {
        var count: usize = 0;
        for (tracks) |track| count += @intFromBool(track.is_collapsed);
        return count;
    }

    /// Where the border box of cell `i` starts from the left of the
    /// table's content box.
    pub fn cellLeft(table: *const Table, i: usize) f32 {
        return table.columns.items[table.cells.items[i].column].offset;
    }

    /// Where a part of the table starts from the left of the table's content
    /// box.
    fn partLeft(table: *const Table, part: Scratch.Part) f32 {
        const first = switch (part) {
            .row, .row_group => 0,
            .column => |c| c,
            .column_group => |g| table.column_groups.items[g].first,
        };
        const columns = table.columns.items;
        return if (first < columns.len) columns[first].offset else 0;
    }

    /// The width of the grid, with its spacing, once `sizeColumns` ran.
    pub fn gridWidth(table: *const Table) f32 {
        const columns = table.columns.items;
        const spacing = table.spacingAcross();
        if (columns.len == 0) return 0;
        const last = columns[columns.len - 1];
        // A collapsed column starts where the next would, past the spacing.
        return if (last.is_collapsed) last.offset else last.offset + last.size + spacing;
    }

    // -- Row heights, CSS 2.2 §17.5.3 ---------------------------------------

    /// Finds the height of each row and of the grid from the cells'
    /// `content` and `ascent`, which the caller has filled in: a row is as
    /// tall as it declares and as its cells of one row need, with their
    /// baselines lined up. The rows under a cell that spans them then share
    /// what they lack of its height (css-tables-3 §row-layout).
    pub fn sizeRows(table: *Table) void {
        const rows = table.rows.items;
        // A cell of one row that declares a height raises its row's.
        for (table.cells.items) |cell| {
            if (cell.rows != 1) continue;
            const height = cell.height orelse continue;
            const row = &rows[cell.row];
            row.height = @max(row.height orelse 0, height);
        }
        for (rows) |*row| {
            row.baseline = 0;
            row.size = @max(row.height orelse 0, 0);
            row.starts_span = false;
        }
        var longest: u32 = 1;
        // What the cells of one row so far need above and below the baseline
        // of `last`, their row.
        var above: f32 = 0;
        var below: f32 = 0;
        var last: u32 = none;
        for (table.cells.items) |*cell| {
            const row = &rows[cell.row];
            if (cell.row != last) {
                last = cell.row;
                above = 0;
                below = 0;
            }
            const ascent = cell.alignedAscent();
            row.baseline = @max(row.baseline, ascent);
            if (cell.rows > 1) {
                row.starts_span = true;
                longest = @max(longest, cell.rows);
                continue;
            }
            const height = cell.leastHeight();
            above = @max(above, ascent);
            if (ascent > 0) below = @max(below, height - ascent);
            row.size = @max(row.size, height, above + below);
        }
        if (longest > 1) table.growSpanned(longest);
        if (table.has_group_heights) table.growGroups();
        table.placeRows();
        if (table.cells.items.len == 0 and table.isFlat()) table.height = 0;
    }

    /// Whether no row has a height. Without a cell such rows are nothing, and
    /// take no spacing.
    fn isFlat(table: *const Table) bool {
        for (table.rows.items) |row| {
            if (row.size > 0) return false;
        }
        return true;
    }

    /// Makes the rows under each cell that spans rows as tall together as the
    /// cell, where `longest` is the most rows that one spans. A cell comes
    /// before every cell that spans all its rows and more, and of two that
    /// overlap, the one that starts first does.
    fn growSpanned(table: *Table, longest: u32) void {
        const cells = table.cells.items;
        var end: usize = 0;
        for (0..table.rows.items.len) |r| {
            while (end < cells.len and cells[end].row <= r) end += 1;
            var before = std.mem.reverseIterator(cells[0..end]);
            while (before.nextPtr()) |cell| {
                if (cell.row + longest <= r) break;
                if (cell.rows > 1 and cell.row + cell.rows - 1 == r) table.growUnder(cell);
            }
        }
    }

    /// Shares out what the rows under `cell` lack of its height as Blink does,
    /// since css-tables-3 §row-layout names an algorithm that it does not write
    /// out (https://github.com/w3c/csswg-drafts/issues/4418).
    fn growUnder(table: *Table, cell: *const Cell) void {
        const rows = table.rows.items[cell.row..][0..cell.rows];
        const between: f32 = @floatFromInt(rows.len - 1);
        var extra = cell.leastHeight() - between * table.spacingDown();
        var starts: f32 = 0;
        var total: f32 = 0;
        var total_auto: f32 = 0;
        for (rows, 0..) |row, r| {
            extra -= row.size;
            total += row.size;
            if (row.height == null) total_auto += row.size;
            if (r != 0 and row.starts_span) starts += 1;
        }
        if (extra <= 0) return;
        if (starts > 0) {
            // A row in which a cell starts that spans rows takes it before the
            // others, except the first.
            for (rows[1..]) |*row| {
                if (row.starts_span) row.size += extra / starts;
            }
        } else if (total == 0) {
            rows[rows.len - 1].size += extra;
        } else for (rows) |*row| {
            // Rows grow in proportion to their heights, and one that declares
            // a height only where every other is empty or declares one too.
            if (total_auto == 0) {
                row.size += extra * row.size / total;
            } else if (row.height == null) {
                row.size += extra * row.size / total_auto;
            }
        }
    }

    /// Makes each group of rows as tall as the height it declares, if its rows
    /// are not, by sharing out among them what they lack. A collapsed row takes
    /// its part, which then goes with it (CSS 2.2 §17.5.5).
    fn growGroups(table: *Table) void {
        for (table.row_groups.items) |group| {
            if (group.height != .fixed) continue;
            const extra = group.height.fixed - (table.rowsHeight(group, true) orelse continue);
            if (extra > 0) table.shareOut(.{ .table = table, .row = group.first, .end = group.first + group.count, .is_group = true, .has_collapsed = true }, extra, group.height.fixed);
        }
    }

    /// How far below the top of the grid its first baseline is, or its last
    /// where `is_first` is false: that of its first or its last row, or where
    /// no cell of the row aligns its baseline, the bottom of the lowest
    /// content edge of a cell as high as the row (CSS 2.2 §17.5.3). Null with
    /// no cell in the row. `sizeRows` has run.
    pub fn baseline(table: *const Table, is_first: bool) ?f32 {
        const rows = table.rows.items;
        if (rows.len == 0) return null;
        const r = if (is_first) 0 else rows.len - 1;
        const row = &rows[r];
        if (row.baseline > 0) return row.offset + row.baseline;
        var inset: ?f32 = null;
        for (table.cells.items) |cell| {
            if (cell.row == r) inset = @min(inset orelse cell.used.bottom, cell.used.bottom);
        }
        return row.offset + @max(row.size - (inset orelse return null), 0);
    }

    /// Writes where each row starts and the height of the grid from the
    /// rows' heights, and takes each collapsed row out: CSS 2.2 §17.5.5
    /// lays the table out with it and then gives its height and the
    /// spacing after it to the rows below, as WebKit's
    /// `RenderTableSection::layoutRows` does.
    fn placeRows(table: *Table) void {
        const spacing = table.spacingDown();
        var top: f32 = if (table.rows.items.len != 0) spacing else 0;
        for (table.rows.items) |*row| {
            row.offset = top;
            if (row.is_collapsed) {
                row.size = 0;
                continue;
            }
            top += row.size + spacing;
        }
        table.height = top;
    }

    /// The height that the rows of `group` take with the spacing between them,
    /// or null where it shows none. Collapsed rows count while they have their
    /// height.
    fn rowsHeight(table: *const Table, group: RowGroup, has_collapsed: bool) ?f32 {
        var height: f32 = 0;
        var count: f32 = 0;
        for (table.rows.items[group.first..][0..group.count]) |row| {
            if (row.is_collapsed and !has_collapsed) continue;
            height += row.size;
            count += 1;
        }
        return if (count > 0) height + (count - 1) * table.spacingDown() else null;
    }

    /// Gives a grid that must be `height` tall the room it lacks.
    pub fn stretchRows(table: *Table, height: f32) void {
        if (table.height == 0 and height > 0) table.placeRows();
        const extra = height - table.height;
        if (extra <= 0 or table.rows.items.len == 0) return;
        table.shareOut(.{ .table = table, .row = 0, .end = @intCast(table.rows.items.len) }, extra, height);
        table.placeRows();
    }

    /// The parts of a table or of a group of rows that share out its extra
    /// height: its rows, where a group that declares a height counts as one.
    const Parts = struct {
        table: *const Table,
        /// The first row of the next part, and the end of the last part.
        row: u32,
        end: u32,
        /// Whether the rows are those of one group.
        is_group: bool = false,
        /// Whether a collapsed row still has its height.
        has_collapsed: bool = false,

        const Part = struct {
            first: u32,
            /// The group it is, or `none` for a row.
            group: u32 = none,
            size: f32,
            share: ?f32,
            /// Whether it declares no height, so that it takes the extra height
            /// before the parts that declare one.
            is_auto: bool = false,
        };

        fn next(parts: *Parts) ?Part {
            const table = parts.table;
            while (parts.row < parts.end) {
                const r = parts.row;
                const row = &table.rows.items[r];
                if (table.has_group_heights and !parts.is_group) {
                    const group = &table.row_groups.items[row.group];
                    if (group.height != .auto) {
                        parts.row = group.first + group.count;
                        const size = table.rowsHeight(group.*, false) orelse continue;
                        return .{ .first = r, .group = row.group, .size = size, .share = if (group.height == .percent) group.height.percent else null };
                    }
                }
                parts.row += 1;
                if (row.is_collapsed and !parts.has_collapsed) continue;
                return .{ .first = r, .size = row.size, .share = row.share, .is_auto = row.height == null and row.share == null };
            }
            return null;
        }
    };

    /// Makes `parts` taller by `total` together, to a height of `height`. One
    /// that declares a percent grows up to that part of `height`, and what is
    /// left goes to the parts that declare no height, or to every part where
    /// each declares one (css-tables-3 §height-distribution-algorithm). They
    /// take it in proportion to their heights, as Blink and Gecko have it,
    /// where the specification has equal parts.
    fn shareOut(table: *Table, parts: Parts, total: f32, height: f32) void {
        var extra = total;
        if (table.has_shares) {
            var each = parts;
            while (each.next()) |part| {
                const share = part.share orelse continue;
                const added = @min(@max(share * height - part.size, 0), extra);
                table.grow(part, added);
                extra -= added;
            }
        }
        var is_auto = false;
        var each = parts;
        while (each.next()) |part| is_auto = is_auto or part.is_auto;
        var size: f32 = 0;
        var count: f32 = 0;
        each = parts;
        while (each.next()) |part| {
            if (is_auto and !part.is_auto) continue;
            size += part.size;
            count += 1;
        }
        each = parts;
        while (each.next()) |part| {
            if (is_auto and !part.is_auto) continue;
            table.grow(part, if (size > 0) extra * part.size / size else extra / count);
        }
    }

    /// Makes `part` taller by `added`, which a group shares out among its rows.
    fn grow(table: *Table, part: Parts.Part, added: f32) void {
        if (part.group == none) {
            table.rows.items[part.first].size += added;
        } else if (added > 0) {
            const group = table.row_groups.items[part.group];
            table.shareOut(.{ .table = table, .row = group.first, .end = group.first + group.count, .is_group = true }, added, part.size + added);
        }
    }

    /// The height of the border box of cell `i`: its rows and the spacing
    /// between them.
    pub fn cellHeight(table: *const Table, i: usize) f32 {
        const cell = table.cells.items[i];
        const rows = shownOf(Row, table.rows.items[cell.row..][0..cell.rows]);
        if (rows.len == 0) return 0;
        const last = rows[rows.len - 1];
        return last.offset + last.size - rows[0].offset;
    }

    /// Where the border box of cell `i` starts from the top of the table's
    /// content box.
    pub fn cellTop(table: *const Table, i: usize) f32 {
        return table.rows.items[table.cells.items[i].row].offset;
    }

    /// How far cell `i` moves its content down from the top of its content
    /// box to sit where its `vertical_align` puts it in its rows: as WebKit's
    /// `computeIntrinsicPadding` does, a baseline cell lines its baseline
    /// up with its first row's, and the others go to the top, the middle or
    /// the bottom of the room their content leaves.
    pub fn cellShift(table: *const Table, i: usize) f32 {
        const cell = table.cells.items[i];
        const room = table.cellHeight(i) - cell.content;
        return switch (cell.vertical_align) {
            .top => 0,
            .middle => @max(room, 0) / 2,
            .bottom => @max(room, 0),
            .baseline => if (cell.ascent) |ascent|
                (if (ascent > cell.used.top) @max(table.rows.items[cell.row].baseline - ascent, 0) else 0)
            else
                0,
        };
    }

    /// The rectangle a row takes from the corner of the table's content
    /// box: across the columns, and down its height.
    pub fn rowRect(table: *const Table, r: usize) geometry.Rect {
        const row = table.rows.items[r];
        return .{ .x = table.firstOffset(), .y = row.offset, .w = table.columnsWidth(), .h = row.size };
    }

    /// The rectangle a group of rows takes, as `rowRect`.
    pub fn rowGroupRect(table: *const Table, g: usize) geometry.Rect {
        const group = table.row_groups.items[g];
        if (group.count == 0) return .{ .x = table.firstOffset(), .w = table.columnsWidth() };
        const first = table.rows.items[group.first];
        const last = table.rows.items[group.first + group.count - 1];
        return .{ .x = table.firstOffset(), .y = first.offset, .w = table.columnsWidth(), .h = last.offset + last.size - first.offset };
    }

    /// The rectangle `count` columns from `first` take: across them, and
    /// down every row.
    pub fn columnsRect(table: *const Table, first: usize, count: usize) geometry.Rect {
        const rows = table.rows.items;
        const columns = table.columns.items;
        if (count == 0 or first + count > columns.len) return .{};
        const top = if (rows.len != 0) rows[0].offset else 0;
        const bottom = if (rows.len != 0) rows[rows.len - 1].offset + rows[rows.len - 1].size else 0;
        const last = columns[first + count - 1];
        return .{ .x = columns[first].offset, .y = top, .w = last.offset + last.size - columns[first].offset, .h = bottom - top };
    }

    /// Whether cell `i` has a definite height once its rows have theirs: it
    /// declares one, or the table does.
    pub fn isDefiniteCell(table: *const Table, i: usize) bool {
        return table.is_height_definite or table.cells.items[i].height != null;
    }

    /// Whether `cell` starts in a part of the table: its first row is the
    /// row or one of the group's, or its first column one of the column
    /// element's or of the group's.
    fn holds(table: *const Table, part: Scratch.Part, cell: Cell) bool {
        return switch (part) {
            .row => |r| cell.row == r,
            .row_group => |g| table.rows.items[cell.row].group == g,
            .column => |c| table.columns.items[cell.column].node == table.columns.items[c].node,
            .column_group => |g| table.columns.items[cell.column].group == g,
        };
    }

    /// The first element of a table that CSS makes, which holds only parts of
    /// a table.
    fn firstPart(table: *const Table) u32 {
        var first: u32 = none;
        for (table.row_groups.items) |group| first = @min(first, group.node);
        for (table.rows.items) |row| first = @min(first, row.node);
        for (table.cells.items) |cell| first = @min(first, cell.node);
        return first;
    }

    /// The row of `cell`, or its group where CSS made the row, or null where
    /// it made both.
    fn holderOf(table: *const Table, cell: Cell) ?u32 {
        const row = &table.rows.items[cell.row];
        if (row.node != none) return row.node;
        const group = table.row_groups.items[row.group].node;
        return if (group != none) group else null;
    }

    fn firstOffset(table: *const Table) f32 {
        return if (table.columns.items.len != 0) table.columns.items[0].offset else 0;
    }

    /// The width of the rows: that of the columns with the spacing between them,
    /// or of the whole table where it has no column.
    fn columnsWidth(table: *const Table) f32 {
        const columns = table.columns.items;
        if (columns.len == 0) return table.inner_width;
        const last = columns[columns.len - 1];
        const end = if (last.is_collapsed) last.offset - table.spacingAcross() else last.offset + last.size;
        return @max(end - columns[0].offset, 0);
    }
};

/// The half of a collapsed border before its line, to the left or above,
/// down to a device pixel.
pub fn halfBefore(edge: Edge, scale: f32) f32 {
    if (!edge.isShown()) return 0;
    return @floor(edge.side.width / 2 * scale) / scale;
}

/// The half after its line, which takes the odd device pixel.
pub fn halfAfter(edge: Edge, scale: f32) f32 {
    if (!edge.isShown()) return 0;
    return @floor((edge.side.width + 1 / scale) / 2 * scale) / scale;
}

fn isZero(width: Width) bool {
    return switch (width) {
        .auto => false,
        .fixed => |length| length == 0,
        .percent => |fraction| fraction == 0,
    };
}

/// The style a collapsed border draws in: `inset` as `ridge` and `outset`
/// as `groove`, and the others as themselves (CSS 2.2 §17.6.3), as WebKit's
/// `collapsedBorderStyle` maps them.
fn collapsedStyle(border_style: style.BorderStyle) style.BorderStyle {
    return switch (border_style) {
        .inset => .ridge,
        .outset => .groove,
        else => border_style,
    };
}

/// The part of `rect` that starts `from` into its thickness and is `width`
/// thick, across a row line, or down a column line when `is_down`.
fn strip(rect: geometry.Rect, is_down: bool, from: f32, width: f32) geometry.Rect {
    return if (is_down)
        .{ .x = rect.x + from, .y = rect.y, .w = width, .h = rect.h }
    else
        .{ .x = rect.x, .y = rect.y + from, .w = rect.w, .h = width };
}

/// How a border style ranks in a conflict of borders of one width:
/// `double` first, `inset` last (§17.6.2.1, rule 3).
fn styleRank(border_style: style.BorderStyle) u4 {
    return switch (border_style) {
        .none, .hidden => 0,
        .inset => 1,
        .groove => 2,
        .outset => 3,
        .ridge => 4,
        .dotted => 5,
        .dashed => 6,
        .solid => 7,
        .double => 8,
    };
}

/// Whether border `a` wins over border `b` that came before it, by the
/// rules of §17.6.2.1: `hidden` wins over all, `none` loses to all, then
/// the wider, then the style that ranks first, then the box that ranks
/// first. Between two of the same kind of box, the one before, which is
/// further left or further up, wins, so `a` must rank above `b` to win.
pub fn beats(a: Side, a_precedence: Precedence, b: Side, b_precedence: Precedence) bool {
    if (b.style == .hidden) return false;
    if (a.style == .hidden) return true;
    const a_none = a.style == .none or a.width <= 0;
    const b_none = b.style == .none or b.width <= 0;
    if (a_none) return false;
    if (b_none) return true;
    if (a.width != b.width) return a.width > b.width;
    if (a.style != b.style) return styleRank(a.style) > styleRank(b.style);
    return @backingInt(a_precedence) > @backingInt(b_precedence);
}

/// The border that wins among those offered in turn.
const Chosen = struct {
    edge: Edge = .{},
    has_any: bool = false,

    fn offer(chosen: *Chosen, side: Side, precedence: Precedence) void {
        if (!chosen.has_any or beats(side, precedence, chosen.edge.side, chosen.edge.precedence)) {
            chosen.edge = .{ .side = side, .precedence = precedence };
            chosen.has_any = true;
        }
    }

    fn offerCell(chosen: *Chosen, cell: u32, side: Side) void {
        if (!chosen.has_any or beats(side, .cell, chosen.edge.side, chosen.edge.precedence)) {
            chosen.edge = .{ .side = side, .precedence = .cell, .cell = cell };
            chosen.has_any = true;
        }
    }

    fn result(chosen: Chosen) Edge {
        if (chosen.edge.side.style == .hidden) return .{};
        return chosen.edge;
    }
};

// -- What a tape holds of its tables ----------------------------------------

/// What an element is in the tables of a tape.
pub const Role = enum(u4) {
    /// No part of a table, or one that makes no box in it.
    none,
    /// The table's element: the table wrapper box and the table box.
    table,
    caption,
    column_group,
    column,
    row_group,
    row,
    cell,
    /// A part of a table whose parent lays its children out as flex or
    /// grid items, which css-display-3 §2.7 makes a block: no part of a
    /// table around it.
    block,
};

/// Where an element stands in the tables of a tape.
pub const Place = struct {
    role: Role = .none,
    /// The table, as an index into `Scratch.tables`.
    table: u32 = none,
    /// Its index among the table's cells, rows, row groups, captions or
    /// column elements, by its role.
    index: u32 = none,
};

/// What an element of a table paints in place of its declared background
/// and border: in the collapsing model, a table its background alone, and
/// a cell its background and, the last cell of its table, every collapsed
/// border of the table after it; in the separated model, an empty cell
/// that hides nothing at all; and in both, a row, a group of rows, a column
/// or a group of columns its background under each cell it holds.
pub const Substitute = struct {
    node: u32,
    kind: enum(u2) { background, hidden, cells },
    /// Which of the elements of a table it is, whose decor applies to it or
    /// not by that.
    part: enum(u2) { table, cell, row, column } = .cell,
    is_collapsed: bool = false,
    /// Where its background goes. That of a column of a table that columns
    /// break is in the flow of those.
    rect: geometry.Rect = .{},
    /// Of a table or a cell whose borders collapse, the halves of them inside
    /// its border box, whose inner edge its background images are placed by.
    halves: geometry.Edges = .{},
    /// The borders it paints after its background, as a range of
    /// `Scratch.segments`.
    first: u32 = 0,
    end: u32 = 0,
    /// Of kind `cells`, the cells its background goes under, as a range of
    /// `Scratch.pieces`.
    first_piece: u32 = 0,
    end_piece: u32 = 0,
    /// Whether one of those pieces has a `Piece.contoured`.
    has_contour: bool = false,

    /// How many records it paints its background with, which a look
    /// rewrites: one for each cell of kind `cells`, and never none, so
    /// that a look has a record to rewrite.
    pub fn backgroundCount(substitute: Substitute) u32 {
        return switch (substitute.kind) {
            .background, .hidden => 1,
            .cells => @max(substitute.end_piece - substitute.first_piece, 1),
        };
    }
};

/// Where a part of a table paints its background under one cell, with the
/// corners of the cell (css-backgrounds-3 §corner-clipping).
pub const Piece = struct {
    rect: geometry.Rect,
    radii: geometry.Corners = .{},
    /// The cell, where a contour gives its edge and not `radii`, or `none`.
    contoured: u32 = none,
};

/// Table `table` of `Scratch.tables`, whose columns and groups of columns
/// paint before element `before`, the first of its children that is no column
/// and no caption, since columns lie under rows and cells wherever they come
/// (CSS 2.2 §17.5.1).
pub const LateColumns = struct {
    before: u32,
    table: u32,

    fn isBefore(_: void, a: LateColumns, b: LateColumns) bool {
        return a.before < b.before;
    }
};

/// A collapsed border of one edge of a grid, or a part of one, as the
/// rectangle it fills.
pub const Segment = struct {
    rect: geometry.Rect,
    color: Color,
    /// How it draws: `solid` fills `rect`, and `dashed`, `dotted`,
    /// `inset` and `outset` draw it as one side of a box in that style, the
    /// top side along a row line and the left side down a column line. A
    /// `double`, `groove` or `ridge` border is two segments of these.
    style: style.BorderStyle = .solid,
    /// Whether it runs down a column line.
    is_down: bool = false,
    /// What it won its edge with, which orders the borders that meet at a
    /// joint: the one that ranks first paints last, over the others.
    rank: Rank,

    const Rank = struct {
        width: f32,
        style: u4,
        precedence: Precedence,
        cell: u32,

        /// Of the borders of two cells that tie, that of the earlier cell is
        /// over the other, as it wins an edge (CSS 2.2 §17.6.2.1).
        fn isBelow(a: Rank, b: Rank) bool {
            if (a.width != b.width) return a.width < b.width;
            if (a.style != b.style) return a.style < b.style;
            if (a.precedence != b.precedence) return @backingInt(a.precedence) < @backingInt(b.precedence);
            return a.cell > b.cell;
        }
    };

    fn isBelow(_: void, a: Segment, b: Segment) bool {
        return a.rank.isBelow(b.rank);
    }
};

/// The collapsed borders of a table, as a range of `Scratch.segments`.
pub const Borders = struct {
    table: u32,
    first: u32,
    end: u32,

    fn isBefore(_: void, a: Borders, b: Borders) bool {
        return a.table < b.table;
    }
};

/// What layout and paint keep for the tables of a tape. The tables keep
/// their lists across layouts, so that laying the same tables out again
/// allocates nothing.
pub const Scratch = struct {
    gpa: Allocator,
    /// One for each table of the tape being laid out, in the order of
    /// their elements, and never fewer than the most a tape had.
    tables: std.ArrayList(Table) = .empty,
    /// How many of `tables` the tape being laid out has.
    count: u32 = 0,
    /// Each element's place in the tables, on a tape that has a table.
    places: std.ArrayList(Place) = .empty,
    /// The rare layout record of each element of the tape that paint reads, as
    /// `LayoutScratch.flexbox_index` holds it for layout.
    index: std.ArrayList(u32) = .empty,
    /// Written by `preparePaint`: what the elements of the tables paint in
    /// place of what they declared, in the order of their elements, and the
    /// collapsed borders they paint.
    substitutes: std.ArrayList(Substitute) = .empty,
    segments: std.ArrayList(Segment) = .empty,
    /// Written by `preparePaint`: the borders of each collapsing table, in the
    /// order of their elements.
    borders: std.ArrayList(Borders) = .empty,
    /// Written by `preparePaint`: whether a block inside a cell reaches over
    /// the collapsed borders of its table, which then paint in the order of
    /// CSS 2.2 Appendix E.
    has_covered_borders: bool = false,
    /// Written by `preparePaint`: whether a line in a table of fixed layout is
    /// wider than its box, and so paints over the background of the next cell
    /// (CSS 2.2 Appendix E).
    has_wide_lines: bool = false,
    /// Written by `position.plan`: whether it has a step for the borders of
    /// each collapsing table, which the last cell then leaves to it.
    has_border_steps: bool = false,
    /// Whether the lines of the tables being prepared for paint start from the
    /// right or the bottom of the screen, and whether their rows do.
    is_reversed: [2]bool = @splat(false),
    /// Written by `preparePaint`: the cells that show nothing, since every
    /// row or every column they span is collapsed.
    collapsed: std.ArrayList(u32) = .empty,
    /// Written by `preparePaint`: the cells that span a collapsed row or
    /// column beside one that shows, which cut what they hold at their boxes,
    /// in the order of the tape.
    cut: std.ArrayList(u32) = .empty,
    /// Written by `preparePaint`: the tables with a column that paints and
    /// comes after a row or a cell on the tape, in the order of `before`.
    late: std.ArrayList(LateColumns) = .empty,
    /// Written by `preparePaint`: the cells under which the substitutes of
    /// kind `cells` paint their backgrounds.
    pieces: std.ArrayList(Piece) = .empty,
    /// Scratch of `preparePaint`: where each line of a grid lies.
    lines: std.ArrayList(f32) = .empty,
    /// Scratch of `preparePaint`: where each cell of a table lies, or null for
    /// one that nothing shows, and where its columns and then its rows do.
    cell_rects: std.ArrayList(?geometry.Rect) = .empty,
    spans: std.ArrayList(Span) = .empty,
    /// Scratch of `preparePaint`: where each element stands in the flow of the
    /// columns that break its table.
    flow_rects: std.ArrayList(geometry.Rect) = .empty,
    /// The rectangles of the tape on the screen, while `preparePaint` has it
    /// in the flow of a table.
    shown_rects: std.ArrayList(geometry.Rect) = .empty,
    /// Written by `gather`: what each element of the tape takes of what CSS
    /// inherits and a table reads.
    handed: std.ArrayList(inherit.TableValues) = .empty,
    /// Written by `findMissing`: the boxes that the tape lacks, by the first
    /// box each holds, and one before what it holds.
    missing: std.ArrayList(Missing) = .empty,
    /// Written by `findMissing`: the elements whose boxes a column drops with
    /// all inside, in the order of the tape.
    unseen: std.ArrayList(u32) = .empty,

    pub fn deinit(scratch: *Scratch) void {
        const gpa = scratch.gpa;
        for (scratch.tables.items) |*table| table.deinit(gpa);
        scratch.tables.deinit(gpa);
        scratch.places.deinit(gpa);
        scratch.index.deinit(gpa);
        scratch.substitutes.deinit(gpa);
        scratch.segments.deinit(gpa);
        scratch.borders.deinit(gpa);
        scratch.pieces.deinit(gpa);
        scratch.lines.deinit(gpa);
        scratch.cell_rects.deinit(gpa);
        scratch.spans.deinit(gpa);
        scratch.flow_rects.deinit(gpa);
        scratch.shown_rects.deinit(gpa);
        scratch.handed.deinit(gpa);
        scratch.missing.deinit(gpa);
        scratch.unseen.deinit(gpa);
        scratch.collapsed.deinit(gpa);
        scratch.cut.deinit(gpa);
        scratch.late.deinit(gpa);
        scratch.* = undefined;
    }

    /// Adds a table to those of the tape and returns its index.
    fn addTable(scratch: *Scratch) Allocator.Error!u32 {
        const index = scratch.count;
        if (index == scratch.tables.items.len) try scratch.tables.append(scratch.gpa, .empty);
        scratch.count += 1;
        return index;
    }

    /// Finds the boxes that `tape`, a tape of layout, lacks around boxes of a
    /// table out of their place, and the elements whose boxes a column drops.
    /// Returns whether there are any.
    pub fn findMissing(scratch: *Scratch, tape: *const Tape) Allocator.Error!bool {
        const nodes = tape.nodes.slice();
        try scratch.indexRecords(tape);
        try scratch.places.resize(scratch.gpa, nodes.len);
        @memset(scratch.places.items, .{});
        const source: Source = .{
            .kinds = nodes.items(.kind),
            .ends = nodes.items(.end),
            .layouts = nodes.items(.layout),
            .paints = nodes.items(.paint),
            .flexbox = scratch.index.items,
            .rare_layouts = tape.rare_layouts.items,
        };
        markBlocks(scratch.places.items, &source);
        try scratch.findMissingOf(&source);
        return scratch.missing.items.len + scratch.unseen.items.len != 0;
    }

    fn indexRecords(scratch: *Scratch, tape: *const Tape) Allocator.Error!void {
        try scratch.index.resize(scratch.gpa, tape.nodes.len);
        @memset(scratch.index.items, Tape.RareLayout.none);
        for (tape.rare_layouts.items, 0..) |record, i| scratch.index.items[record.node] = @intCast(i);
    }

    /// `findMissing` of the tape `source` describes, once `markBlocks` marked
    /// `places`.
    fn findMissingOf(scratch: *Scratch, source: *const Source) Allocator.Error!void {
        scratch.missing.clearRetainingCapacity();
        scratch.unseen.clearRetainingCapacity();
        const len = source.kinds.len;
        var n: usize = 0;
        while (n < len) {
            const at = n;
            n += 1;
            if (source.kinds[at] != .box or source.ends[at] == at + 1) continue;
            const display = source.displayOf(at);
            const is_block = scratch.places.items[at].role == .block;
            if (display == .none) {
                n = source.ends[at];
                continue;
            }
            if (!is_block and (display == .table_column or display == .table_column_group)) {
                try scratch.findUnseen(source, at);
                n = source.ends[at];
                continue;
            }
            // The runs of a paragraph are no boxes of its layout.
            if (source.isParagraph(at)) continue;
            const level = if (is_block) null else Level.of(display);
            if (level) |found| {
                try scratch.addMissingCells(source, .init(source, at), found);
            } else if (is_block or display.isBlockContainer() or (at == 0 and display == .contents)) {
                try scratch.addMissingTables(source, .init(source, at));
            }
        }
        std.mem.sort(Missing, scratch.missing.items, {}, Missing.isBefore);
    }

    /// Notes the children of `at`, a column or a group of columns, that make no
    /// box: a column holds none, and a group columns alone (css-tables-3
    /// §2.1).
    fn findUnseen(scratch: *Scratch, source: *const Source, at: usize) Allocator.Error!void {
        const is_group = source.displayOf(at) == .table_column_group;
        var c = at + 1;
        while (c < source.ends[at]) : (c = source.ends[c]) {
            if (is_group and source.displayOf(c) == .table_column) {
                try scratch.findUnseen(source, c);
            } else {
                try scratch.unseen.append(scratch.gpa, @intCast(c));
            }
        }
    }

    /// Adds a cell around each run of the boxes of `inside`, which are the
    /// children of a `level`, that needs one, and the tables that the boxes
    /// in it need.
    fn addMissingCells(scratch: *Scratch, source: *const Source, inside: Children, level: Level) Allocator.Error!void {
        var children = inside;
        while (children.next(source)) |c| {
            if (level.takes(source.displayOf(c))) continue;
            const run = children.run(source, c, level, false);
            try scratch.missing.append(scratch.gpa, .{ .inside = run, .display = .table_cell });
            try scratch.addMissingTables(source, run);
        }
    }

    /// Adds a table around each run of parts of one among the boxes of
    /// `inside`, which a block container holds.
    fn addMissingTables(scratch: *Scratch, source: *const Source, inside: Children) Allocator.Error!void {
        var children = inside;
        while (children.next(source)) |c| {
            if (!Level.table.takes(source.displayOf(c))) continue;
            try scratch.missing.append(scratch.gpa, .{ .inside = children.run(source, c, .table, true), .display = .table });
        }
    }

    /// The substitute of element `n`, or null when it paints what it
    /// declared, once `preparePaint` has run.
    pub fn substituteOf(scratch: *const Scratch, n: u32) ?*Substitute {
        const index = std.sort.binarySearch(Substitute, scratch.substitutes.items, n, struct {
            fn order(key: u32, substitute: Substitute) std.math.Order {
                return std.math.order(key, substitute.node);
            }
        }.order) orelse return null;
        return &scratch.substitutes.items[index];
    }

    /// The collapsed borders that `substitute` paints after its background.
    pub fn bordersAfter(scratch: *const Scratch, substitute: *const Substitute) []const Segment {
        return if (scratch.has_border_steps) &.{} else scratch.segments.items[substitute.first..substitute.end];
    }

    /// The collapsed borders of the table of element `n`, or null when it has
    /// none, once `preparePaint` has run.
    pub fn bordersOf(scratch: *const Scratch, n: u32) ?[]const Segment {
        const index = std.sort.binarySearch(Borders, scratch.borders.items, n, struct {
            fn order(key: u32, borders: Borders) std.math.Order {
                return std.math.order(key, borders.table);
            }
        }.order) orelse return null;
        const found = scratch.borders.items[index];
        return scratch.segments.items[found.first..found.end];
    }

    /// Whether element `n` is a cell of `cut`, once `preparePaint` has run.
    pub fn isCut(scratch: *const Scratch, n: u32) bool {
        return std.sort.binarySearch(u32, scratch.cut.items, n, struct {
            fn order(key: u32, node: u32) std.math.Order {
                return std.math.order(key, node);
            }
        }.order) != null;
    }

    /// The table whose columns paint before element `n`, or null when none do,
    /// once `preparePaint` has run.
    pub fn columnsBefore(scratch: *const Scratch, n: u32) ?*const Table {
        const index = std.sort.binarySearch(LateColumns, scratch.late.items, n, struct {
            fn order(key: u32, late: LateColumns) std.math.Order {
                return std.math.order(key, late.before);
            }
        }.order) orelse return null;
        return &scratch.tables.items[scratch.late.items[index].table];
    }

    /// Whether element `n` is a column or a group of columns that paints where
    /// `late` says, once `preparePaint` has run.
    pub fn isLateColumn(scratch: *const Scratch, n: u32) bool {
        const place = scratch.places.items[n];
        return switch (place.role) {
            .column, .column_group => scratch.tables.items[place.table].has_late_columns,
            else => false,
        };
    }

    /// Adds table `index` to `late` when one of `painted`, what its columns
    /// paint, comes after the first of its rows, its cells and the boxes that
    /// a cell of CSS's making holds.
    noinline fn findLate(scratch: *Scratch, source: *const Source, index: u32, painted: []const Substitute) Allocator.Error!void {
        const table = &scratch.tables.items[index];
        var before: u32 = none;
        if (table.node != none) {
            var children: Children = .init(source, table.node);
            while (children.next(source)) |c| switch (source.displayOf(c)) {
                .table_caption, .table_column_group, .table_column => {},
                else => {
                    before = c;
                    break;
                },
            };
        } else before = table.firstPart();
        for (painted) |substitute| {
            if (substitute.node < before) continue;
            table.has_late_columns = true;
            return scratch.late.append(scratch.gpa, .{ .before = before, .table = index });
        }
    }

    /// The writing mode of `table`, whose rows follow the lines of it: that of
    /// the element around a table CSS makes.
    fn modeOf(tape: *const Tape, table: *const Table) style.WritingMode {
        const modes = tape.layout_scratch.?.flows.?.modes.items;
        if (table.node != none) return modes[table.node];
        const first = table.firstPart();
        return if (first == none or first == 0) modes[0] else modes[tape.nodes.items(.parent)[first]];
    }

    /// Whether a block inside a cell of `table` reaches over the collapsed
    /// borders around the cell.
    fn coversBorders(tape: *const Tape, table: *const Table) bool {
        const nodes = tape.nodes.slice();
        const rects = nodes.items(.rect);
        const kinds = nodes.items(.kind);
        for (table.cells.items) |cell| {
            if (cell.node == none or table.shownPartOf(&cell) == .nothing) continue;
            const outer = rects[cell.node];
            const left = outer.x + cell.used.left - cell.padding.left;
            const top = outer.y + cell.used.top - cell.padding.top;
            const right = outer.x + outer.w - (cell.used.right - cell.padding.right);
            const bottom = outer.y + outer.h - (cell.used.bottom - cell.padding.bottom);
            for (cell.node + 1..nodes.items(.end)[cell.node]) |i| {
                const rect = rects[i];
                if (kinds[i] != .box or rect.w == 0 or rect.h == 0) continue;
                if (rect.x < left or rect.y < top or rect.x + rect.w > right or rect.y + rect.h > bottom) return true;
            }
        }
        return false;
    }

    /// Whether a line of a paragraph in `table`, which an element makes, is wider
    /// than its box, which does not clip it.
    fn hasWideLines(tape: *const Tape, table: *const Table) bool {
        const paragraphs = tape.paragraphScratch() orelse return false;
        const nodes = tape.nodes.slice();
        const end = nodes.items(.end)[table.node];
        const declared = tape.declaredParagraphs();
        const len = @min(declared.len, paragraphs.kept.items.len);
        for (declared[0..len], paragraphs.kept.items[0..len]) |paragraph, *kept| {
            const n = paragraph.node;
            if (n <= table.node or n >= end or tape.clipOf(n) != null) continue;
            const padding = nodes.items(.layout)[n].padding;
            const width = nodes.items(.rect)[n].w - padding.left - padding.right;
            // The box is on whole device pixels, and its lines need not be.
            if (kept.lines.size.w > width * kept.shaped.scale + 1) return true;
        }
        return false;
    }

    /// Finds the tables of `tape`, which layout has placed at `scale`, and writes what
    /// their elements paint in place of what they declared: the collapsed
    /// borders of each edge of a collapsing table, from the edges of its
    /// cells as layout left them, and the empty cells that hide. Returns
    /// whether any element paints a substitute.
    pub fn preparePaint(scratch: *Scratch, tape: *Tape, scale: f32) Allocator.Error!bool {
        scratch.substitutes.clearRetainingCapacity();
        scratch.segments.clearRetainingCapacity();
        scratch.borders.clearRetainingCapacity();
        scratch.has_covered_borders = false;
        scratch.has_wide_lines = false;
        scratch.has_border_steps = false;
        scratch.pieces.clearRetainingCapacity();
        scratch.collapsed.clearRetainingCapacity();
        scratch.cut.clearRetainingCapacity();
        scratch.late.clearRetainingCapacity();
        scratch.is_reversed = @splat(false);
        if (tape.layout_scratch.?.apart.has_modes) try scratch.preparePaintOfModes(tape, scale) else try scratch.preparePaintIn(tape, scale, null);
        std.mem.sort(Substitute, scratch.substitutes.items, {}, struct {
            fn lessThan(_: void, a: Substitute, b: Substitute) bool {
                return a.node < b.node;
            }
        }.lessThan);
        if (scratch.collapsed.items.len != 0) try scratch.hideCollapsed(tape);
        std.mem.sortUnstable(u32, scratch.cut.items, {}, std.sort.asc(u32));
        if (scratch.late.items.len > 1) std.mem.sort(LateColumns, scratch.late.items, {}, LateColumns.isBefore);
        return scratch.substitutes.items.len != 0;
    }

    /// `preparePaint` for a tape with boxes of several writing modes, which it
    /// turns to the flow of the tables of each and back.
    noinline fn preparePaintOfModes(scratch: *Scratch, tape: *Tape, scale: f32) Allocator.Error!void {
        const flows = tape.layout_scratch.?.flows.?;
        const rects = tape.nodes.items(.rect);
        try scratch.shown_rects.resize(scratch.gpa, rects.len);
        @memcpy(scratch.shown_rects.items, rects);
        for (std.enums.values(style.WritingMode)) |mode| {
            if (std.mem.findScalar(style.WritingMode, flows.modes.items, mode) == null) continue;
            css_flows.turnTo(tape, mode, .{});
            // The way back through the flow may round.
            defer {
                css_flows.restore(tape);
                @memcpy(rects, scratch.shown_rects.items);
            }
            scratch.is_reversed = css_flows.isReversed(.horizontal_tb, false, mode);
            const pieces = scratch.pieces.items.len;
            const segments = scratch.segments.items.len;
            const substitutes = scratch.substitutes.items.len;
            try scratch.preparePaintIn(tape, scale, mode);
            for (scratch.pieces.items[pieces..]) |*piece| piece.rect = mode.rectOf(piece.rect, .{});
            for (scratch.segments.items[segments..]) |*segment| {
                segment.rect = mode.rectOf(segment.rect, .{});
                segment.is_down = segment.is_down != mode.isVertical();
            }
            for (scratch.substitutes.items[substitutes..]) |*substitute| {
                substitute.rect = mode.rectOf(substitute.rect, .{});
                substitute.halves = mode.edgesOf(substitute.halves);
            }
        }
        for (scratch.late.items) |late| scratch.tables.items[late.table].has_late_columns = true;
        // Each mode has noted its own tables in their order.
        std.mem.sortUnstable(Borders, scratch.borders.items, {}, Borders.isBefore);
    }

    /// `preparePaint` for the tables of `mode`, whose flow the tape is in, or
    /// for all where null.
    fn preparePaintIn(scratch: *Scratch, tape: *const Tape, scale: f32, mode: ?style.WritingMode) Allocator.Error!void {
        const gpa = scratch.gpa;
        const nodes = tape.nodes.slice();
        try scratch.indexRecords(tape);
        try scratch.places.resize(gpa, nodes.len);
        @memset(scratch.places.items, .{});
        const source: Source = .{
            .kinds = nodes.items(.kind),
            .ends = nodes.items(.end),
            .layouts = nodes.items(.layout),
            .paints = nodes.items(.paint),
            .flexbox = scratch.index.items,
            .rare_layouts = tape.rare_layouts.items,
            .decors = tape.decors.items,
            .scale = scale,
            .tape = tape,
            .positions = tape.declaredPositions(),
            .paragraphs = tape.declaredParagraphs(),
            .frame = mode orelse .horizontal_tb,
        };
        markBlocks(scratch.places.items, &source);
        try scratch.findMissingOf(&source);
        if (!try gather(scratch, source, scratch.missing.items)) return;
        const rects = nodes.items(.rect);
        for (scratch.tables.items[0..scratch.count], 0..) |*table, index| {
            if (mode) |own| if (modeOf(tape, table) != own) continue;
            const found: ?css_fragments.Breaks = if (table.node != none) .of(tape, table.node, scale) else null;
            const breaks: ?*const css_fragments.Breaks = if (found) |*columns| columns else null;
            if (breaks) |columns| try scratch.placeInFlow(&source, index, columns) else try scratch.placeCells(table, rects);
            // Any other table is as wide as the words in it.
            if (table.options.layout == .fixed and !scratch.has_wide_lines) scratch.has_wide_lines = hasWideLines(tape, table);
            if (table.collapsed_columns + table.collapsed_rows != 0) {
                for (table.cells.items) |*cell| {
                    if (cell.node == none) continue;
                    switch (table.shownPartOf(cell)) {
                        .nothing => try scratch.collapsed.append(gpa, cell.node),
                        .box => if (cell.has_children) try scratch.cut.append(gpa, cell.node),
                        .all => {},
                    }
                }
            }
            // A row, a group or a column draws no border of its own in
            // either model: in the separated one it has none, and in the
            // collapsing one its border is a candidate of the grid's edges
            // (CSS 2.2 sections 17.6.1 and 17.6.2).
            for (table.rows.items, 0..) |row, r| try scratch.underCells(tape, table, breaks, row.node, .{ .row = @intCast(r) });
            for (table.row_groups.items, 0..) |group, g| try scratch.underCells(tape, table, breaks, group.node, .{ .row_group = @intCast(g) });
            const painted = scratch.substitutes.items.len;
            for (table.column_groups.items, 0..) |group, g| try scratch.underCells(tape, table, breaks, group.node, .{ .column_group = @intCast(g) });
            for (table.columns.items, 0..) |column, c| {
                if (c == 0 or table.columns.items[c - 1].node != column.node) try scratch.underCells(tape, table, breaks, column.node, .{ .column = @intCast(c) });
            }
            if (scratch.substitutes.items.len != painted) try scratch.findLate(&source, @intCast(index), scratch.substitutes.items[painted..]);
            if (table.options.is_collapsed) {
                const first: u32 = @intCast(scratch.segments.items.len);
                try scratch.collapsedSubstitutes(tape, table, rects, breaks);
                const end: u32 = @intCast(scratch.segments.items.len);
                // The last cell paints the borders of a table CSS makes.
                if (first == end or table.node == none) continue;
                try scratch.borders.append(gpa, .{ .table = table.node, .first = first, .end = end });
                // The last cell paints inside its own columns.
                if (!scratch.has_covered_borders) scratch.has_covered_borders = breaks != null or coversBorders(tape, table);
                continue;
            }
            for (table.cells.items) |cell| {
                if (cell.node == none or !cell.hides_empty or cell.has_children) continue;
                try scratch.substitutes.append(gpa, .{ .node = cell.node, .kind = .hidden });
            }
        }
    }

    /// Adds the collapsed cells to the elements of `tape` that paint passes
    /// over, which stay in the order of the tape with none inside another.
    fn hideCollapsed(scratch: *const Scratch, tape: *const Tape) Allocator.Error!void {
        const layout_scratch = tape.layout_scratch.?;
        const ends = tape.nodes.items(.end);
        const hidden = &layout_scratch.block.hidden;
        try hidden.appendSlice(layout_scratch.gpa, scratch.collapsed.items);
        std.mem.sortUnstable(u32, hidden.items, {}, std.sort.asc(u32));
        var len: usize = 0;
        var end: u32 = 0;
        for (hidden.items) |n| {
            if (n < end) continue;
            hidden.items[len] = n;
            len += 1;
            end = ends[n];
        }
        hidden.shrinkRetainingCapacity(len);
    }

    /// Writes where each cell of `table` lies into `cell_rects`, from the
    /// `rects` of the elements. One that CSS made has none of its own, and
    /// lies between the edges of its row and its column that the other cells,
    /// the rows and the columns show.
    fn placeCells(scratch: *Scratch, table: *const Table, rects: []const geometry.Rect) Allocator.Error!void {
        const gpa = scratch.gpa;
        const cells = table.cells.items;
        try scratch.cell_rects.resize(gpa, cells.len);
        var has_missing = false;
        for (cells, scratch.cell_rects.items) |cell, *rect| {
            rect.* = if (cell.node != none) rects[cell.node] else null;
            if (cell.node == none) has_missing = true;
        }
        const is_spaced = !table.options.is_collapsed;
        if (!has_missing and is_spaced) return;
        const count = table.column_count;
        const rows = table.rows.items;
        const columns = table.columns.items;
        try scratch.spans.resize(gpa, count + rows.len);
        @memset(scratch.spans.items, .{});
        if (count == 0) return;
        const across = scratch.spans.items[0..count];
        const down = scratch.spans.items[count..];
        for (cells) |cell| {
            if (cell.node == none) continue;
            const rect = rects[cell.node];
            across[cell.column].start = rect.x;
            across[cell.column + cell.columns - 1].end = rect.x + rect.w;
            down[cell.row].start = rect.y;
            down[cell.row + cell.rows - 1].end = rect.y + rect.h;
        }
        for (columns, across, 0..) |column, *span, c| {
            if (column.node == none) continue;
            const rect = rects[column.node];
            if (c == 0 or columns[c - 1].node != column.node) span.start = rect.x;
            if (c + 1 == count or columns[c + 1].node != column.node) span.end = rect.x + rect.w;
        }
        if (has_missing) {
            // A column reaches from the first row to the last, either of which
            // CSS may have made, and a group of columns may hold none.
            for (columns) |column| {
                if (column.node == none) continue;
                const rect = rects[column.node];
                down[0].start = rect.y;
                down[rows.len - 1].end = rect.y + rect.h;
                break;
            }
            for (table.column_groups.items) |group| {
                const rect = rects[group.node];
                across[group.first].start = rect.x;
                across[group.first + group.count - 1].end = rect.x + rect.w;
                down[0].start = rect.y;
                down[rows.len - 1].end = rect.y + rect.h;
            }
        }
        for (table.row_groups.items) |group| {
            if (group.node == none or group.count == 0) continue;
            const rect = rects[group.node];
            across[0].start = rect.x;
            across[count - 1].end = rect.x + rect.w;
            down[group.first].start = rect.y;
            down[group.first + group.count - 1].end = rect.y + rect.h;
        }
        for (rows, down) |row, *span| {
            if (row.node == none) continue;
            const rect = rects[row.node];
            span.* = .{ .start = rect.y, .end = rect.y + rect.h };
            across[0].start = rect.x;
            across[count - 1].end = rect.x + rect.w;
        }
        Span.fill(across, if (is_spaced) table.options.spacing.horizontal else 0);
        Span.fill(down, if (is_spaced) table.options.spacing.vertical else 0);
        for (cells, scratch.cell_rects.items) |cell, *rect| {
            if (rect.* != null) continue;
            const x = across[cell.column];
            const y = down[cell.row];
            if (std.math.isNan(x.start + x.end + y.start + y.end)) continue;
            rect.* = .{ .x = x.start, .y = y.start, .w = x.end - x.start, .h = y.end - y.start };
        }
    }

    /// Where a column or a row lies along its axis, or NaN for an edge that
    /// nothing shows.
    const Span = struct {
        start: f32 = std.math.nan(f32),
        end: f32 = std.math.nan(f32),

        /// Fills in each edge that only the span beside it shows, `spacing`
        /// away.
        fn fill(spans: []Span, spacing: f32) void {
            if (spans.len == 0) return;
            for (spans[0 .. spans.len - 1], spans[1..]) |*before, *span| {
                if (std.math.isNan(span.start)) span.start = before.end + spacing;
                if (std.math.isNan(before.end)) before.end = span.start - spacing;
            }
        }

        /// Writes the lines around `spans`, which have no spacing. A line
        /// that nothing shows, which only cells that span it cross, goes
        /// in the middle of what is left up to the next line.
        fn lines(spans: []const Span, found: []f32) void {
            for (found, 0..) |*line, i| {
                line.* = if (i < spans.len) spans[i].start else if (i != 0) spans[i - 1].end else std.math.nan(f32);
            }
            for (1..found.len) |i| {
                if (!std.math.isNan(found[i])) continue;
                const next = for (found[i + 1 ..]) |line| {
                    if (!std.math.isNan(line)) break line;
                } else return;
                found[i] = (found[i - 1] + next) / 2;
            }
        }
    };

    /// A part of a table that holds cells: a row, a group of rows, the
    /// column at an index with the columns after it that its element
    /// stands for, or a group of columns, each by its index in the table.
    const Part = union(enum) { row: u32, row_group: u32, column: u32, column_group: u32 };

    /// Makes element `n`, which is `part` of `table`, paint its background
    /// under each cell it holds and no border, as WebKit's
    /// `RenderTableCell::paintBackgroundsBehindCell` does, so it shows neither
    /// in the spacing nor where no cell is (CSS 2.2 §17.5.1). A cell takes the
    /// column and the row it starts in, and an empty cell that hides in the
    /// separated model takes none.
    fn underCells(scratch: *Scratch, tape: *const Tape, table: *const Table, breaks: ?*const css_fragments.Breaks, n: u32, part: Part) Allocator.Error!void {
        if (n == none) return;
        const gpa = scratch.gpa;
        const nodes = tape.nodes.slice();
        const rects = nodes.items(.rect);
        const paint = nodes.items(.paint)[n];
        const widths = paint.border_widths;
        const has_border = widths.top != 0 or widths.right != 0 or widths.bottom != 0 or widths.left != 0;
        const has_look = if (tape.targetOf(n)) |found| tape.targets.items[found].flags.hasAny(.looks) else false;
        if (paint.background.a == 0 and !has_look and !has_border and tape.decorOf(n) == null) return;
        const first: u32 = @intCast(scratch.pieces.items.len);
        const frame = css_flows.frameOf(tape);
        const flow: logical.Flow = .{ .mode = frame };
        var has_contour = false;
        for (table.cells.items, 0..) |cell, i| {
            if (!table.holds(part, cell)) continue;
            if (!table.options.is_collapsed and cell.hides_empty and !cell.has_children) continue;
            // A cell that is broken across columns has a piece in each, and
            // one with no element where its part has.
            if (cell.node == none) if (breaks) |columns| {
                const whole = scratch.cell_rects.items[i] orelse continue;
                var parts = columns.parts(whole, table.holderOf(cell));
                while (parts.next()) |rect| try scratch.pieces.append(gpa, .{ .rect = rect });
                continue;
            };
            const fragments = fragmentsOf(tape, if (cell.node != none) cell.node else n);
            const radii: geometry.Corners = if (cell.node != none) nodes.items(.paint)[cell.node].radius else .{};
            for (fragments) |fragment| {
                var piece: Piece = .{ .rect = frame.flowRect(fragment.rect, .{}), .radii = radii };
                if (cell.node == none) {
                    piece.rect.x += table.cellLeft(i) - table.partLeft(part);
                    piece.rect.w = table.cellWidth(i);
                }
                if (!fragment.is_first) css_fragments.squareOff(&piece.radii, flow.sideOf(.top));
                if (!fragment.is_last) css_fragments.squareOff(&piece.radii, flow.sideOf(.bottom));
                try scratch.pieces.append(gpa, piece);
            }
            if (fragments.len != 0) continue;
            const rect = (if (cell.node != none) rects[cell.node] else scratch.cell_rects.items[i]) orelse continue;
            // A cell of a collapsing table paints no contour of its own.
            const is_contoured = cell.node != none and !table.options.is_collapsed and tape.contourOf(cell.node) != null;
            has_contour = has_contour or is_contoured;
            try scratch.pieces.append(gpa, .{ .rect = rect, .radii = radii, .contoured = if (is_contoured) cell.node else none });
        }
        try scratch.substitutes.append(gpa, .{
            .node = n,
            .kind = .cells,
            .part = switch (part) {
                .row, .row_group => .row,
                .column, .column_group => .column,
            },
            .is_collapsed = table.options.is_collapsed,
            .rect = switch (part) {
                .row, .row_group => rects[n],
                .column, .column_group => if (breaks) |columns| columnInFlow(tape, table, columns, n) else rects[n],
            },
            .first_piece = first,
            .end_piece = @intCast(scratch.pieces.items.len),
            .has_contour = has_contour,
        });
    }

    /// Where column or group of columns `n` of `table` lies in the flow of the
    /// columns that break it. The cut places neither, and both go from the
    /// first row to the last.
    fn columnInFlow(tape: *const Tape, table: *const Table, breaks: *const css_fragments.Breaks, n: u32) geometry.Rect {
        const rect = breaks.rects[n];
        const own = breaks.rectInFlow(table.node);
        const padding = tape.nodes.items(.layout)[table.node].padding;
        const top = own.y + padding.top + table.spacingDown();
        return .{ .x = rect.x, .y = top, .w = rect.w, .h = own.y + own.h - padding.bottom - table.spacingDown() - top };
    }

    /// Puts `line` at `exact`, where it stands there but for being rounded to a
    /// device pixel by the layout and again by a column.
    fn settle(line: *f32, exact: f32, scale: f32) void {
        if (@abs(line.* - exact) * scale < 1.5) line.* = exact;
    }

    fn fragmentsOf(tape: *const Tape, n: u32) []const css_fragments.Fragment {
        const columns = tape.columnScratch() orelse return &.{};
        return columns.cut.fragmentsOf(n);
    }

    /// The substitutes of a collapsing table and its cells, and its collapsed
    /// borders. A cell paints its background over its border box, under the
    /// halves of its borders, as WebKit's `RenderTableCell::paintBoxDecorations`
    /// does, but a cell with no border at a side of the table leaves out what
    /// the borders of other rows take there. Each edge's border covers the
    /// joints at its ends as far as the borders across them reach, and at a
    /// joint the one that ranks first paints last.
    /// With `breaks`, the columns that break the table, `spans` is of their flow.
    fn collapsedSubstitutes(scratch: *Scratch, tape: *const Tape, table: *const Table, rects: []const geometry.Rect, breaks: ?*const css_fragments.Breaks) Allocator.Error!void {
        const gpa = scratch.gpa;
        const scale = table.options.scale;
        const rows = table.rows.items.len;
        const count = table.column_count;
        if (table.node != none) try scratch.substitutes.append(gpa, .{
            .node = table.node,
            .kind = .background,
            .part = .table,
            .is_collapsed = true,
            .rect = rects[table.node],
            .halves = table.used,
        });
        try scratch.lines.resize(gpa, count + 1 + rows + 1);
        const across = scratch.lines.items[0 .. count + 1];
        const down = scratch.lines.items[count + 1 ..];
        Span.lines(scratch.spans.items[0..count], across);
        Span.lines(scratch.spans.items[count..], down);
        if (table.node != none) if (breaks) |columns| {
            // The cells of a column stand on device pixels, and a table as wide
            // as the column on its edges, which each column rounds anew.
            const box = columns.rectInFlow(table.node);
            settle(&across[0], box.x + table.used.left, scale);
            settle(&across[count], box.x + box.w - table.used.right, scale);
        };
        var last: u32 = none;
        for (table.cells.items) |*cell| {
            if (cell.node != none and table.shownPartOf(cell) != .nothing) last = if (last == none) cell.node else @max(last, cell.node);
        }
        const first: u32 = @intCast(scratch.segments.items.len);
        const leading = table.outermost(0);
        const trailing = table.outermost(count);
        for (table.cells.items) |cell| {
            if (cell.node == none) continue;
            var rect = rects[cell.node];
            if (cell.column == 0 and !table.edgeDown(cell.row, 0).isShown()) {
                const taken = @min(halfAfter(leading, scale), rect.w);
                rect.x += taken;
                rect.w -= taken;
            }
            if (cell.column + cell.columns == count and !table.edgeDown(cell.row, count).isShown()) rect.w = @max(rect.w - halfBefore(trailing, scale), 0);
            try scratch.substitutes.append(gpa, .{
                .node = cell.node,
                .kind = .background,
                .is_collapsed = true,
                .rect = rect,
                .halves = .{
                    .top = cell.used.top - cell.padding.top,
                    .right = cell.used.right - cell.padding.right,
                    .bottom = cell.used.bottom - cell.padding.bottom,
                    .left = cell.used.left - cell.padding.left,
                },
            });
        }
        if (breaks) |columns| try scratch.brokenBorders(tape, table, columns, across, down);
        for (0..if (breaks == null) rows + 1 else 0) |y| {
            for (0..count) |c| {
                const edge = table.edgeAcross(y, c);
                if (!edge.isShown()) continue;
                const line = down[y];
                const start = across[c];
                const end = across[c + 1];
                if (std.math.isNan(line) or std.math.isNan(start) or std.math.isNan(end)) continue;
                const reach_start = halfBefore(table.widestDown(y, c), scale);
                const reach_end = halfAfter(table.widestDown(y, c + 1), scale);
                try scratch.appendEdge(edge, .{
                    .x = start - reach_start,
                    .y = line - halfBefore(edge, scale),
                    .w = end + reach_end - (start - reach_start),
                    .h = halfBefore(edge, scale) + halfAfter(edge, scale),
                }, false, scale);
            }
        }
        for (0..if (breaks == null) rows else 0) |r| {
            for (0..count + 1) |x| {
                const edge = table.edgeDown(r, x);
                if (!edge.isShown()) continue;
                const line = across[x];
                const start = down[r];
                const end = down[r + 1];
                if (std.math.isNan(line) or std.math.isNan(start) or std.math.isNan(end)) continue;
                const reach_start = halfBefore(table.widestAcross(r, x), scale);
                const reach_end = halfAfter(table.widestAcross(r + 1, x), scale);
                try scratch.appendEdge(edge, .{
                    .x = line - halfBefore(edge, scale),
                    .y = start - reach_start,
                    .w = halfBefore(edge, scale) + halfAfter(edge, scale),
                    .h = end + reach_end - (start - reach_start),
                }, true, scale);
            }
        }
        const segments = scratch.segments.items[first..];
        std.mem.sort(Segment, segments, {}, Segment.isBelow);
        if (last == none) return;
        for (scratch.substitutes.items) |*substitute| {
            if (substitute.node != last) continue;
            substitute.first = first;
            substitute.end = @intCast(scratch.segments.items.len);
        }
    }

    /// Writes into `spans` where the columns and the rows of the table at
    /// `index` lie in the flow of the columns that break it.
    noinline fn placeInFlow(scratch: *Scratch, source: *const Source, index: usize, breaks: *const css_fragments.Breaks) Allocator.Error!void {
        const tape = source.tape.?;
        const table = &scratch.tables.items[index];
        try scratch.flow_rects.resize(scratch.gpa, tape.nodes.len);
        const rects = scratch.flow_rects.items;
        for (table.cells.items) |cell| if (cell.node != none) {
            rects[cell.node] = breaks.rectInFlow(cell.node);
        };
        for (table.rows.items) |row| if (row.node != none) {
            rects[row.node] = breaks.rectInFlow(row.node);
        };
        for (table.row_groups.items) |group| if (group.node != none) {
            rects[group.node] = breaks.rectInFlow(group.node);
        };
        for (table.columns.items) |column| if (column.node != none) {
            rects[column.node] = columnInFlow(tape, table, breaks, column.node);
        };
        for (table.column_groups.items) |group| rects[group.node] = columnInFlow(tape, table, breaks, group.node);
        try scratch.placeCells(table, rects);
        const parents = tape.nodes.items(.parent);
        for (scratch.missing.items) |box| {
            if (box.display != .table_cell) continue;
            var holder = parents[box.inside.at];
            while (source.displayOf(holder) == .contents) holder = parents[holder];
            const place = scratch.places.items[holder];
            if (place.table == index and (place.role == .table or place.role == .row_group)) scratch.trimCell(source, table, breaks, box.inside);
        }
    }

    /// Takes from the cell of `table` that CSS makes around the boxes of
    /// `inside`, in a row that it makes too, the room that a break leaves
    /// beside them, since only the rows around it say where it ends.
    fn trimCell(scratch: *Scratch, source: *const Source, table: *const Table, breaks: *const css_fragments.Breaks, inside: Children) void {
        var top = std.math.inf(f32);
        var bottom = -std.math.inf(f32);
        var children = inside;
        while (children.next(source)) |c| {
            const own = breaks.rectInFlow(c);
            top = @min(top, own.y);
            bottom = @max(bottom, own.y + own.h);
        }
        for (table.cells.items, scratch.cell_rects.items) |cell, *found| {
            if (cell.node != none or table.rows.items[cell.row].node != none) continue;
            const rect = found.* orelse continue;
            if (top >= rect.y and top < rect.y + rect.h) found.* = breaks.trimmed(rect, top, bottom);
        }
    }

    /// Appends the borders of `table` along the lines `across` and `down` in
    /// the flow of `breaks`, each cut to the columns it goes through. A row line
    /// between two columns gives each of them its half (css-tables-3
    /// §fragmentation).
    noinline fn brokenBorders(scratch: *Scratch, tape: *const Tape, table: *const Table, breaks: *const css_fragments.Breaks, across: []const f32, down: []const f32) Allocator.Error!void {
        const scale = table.options.scale;
        const rows = table.rows.items.len;
        const count = table.column_count;
        const first = scratch.segments.items.len;
        const spans = scratch.spans.items[count..];
        for (0..rows + 1) |y| {
            const is_apart = isBetween(breaks, spans, y);
            for (0..count) |c| {
                const edge = table.edgeAcross(y, c);
                if (!edge.isShown()) continue;
                const before = halfBefore(edge, scale);
                const thickness = before + halfAfter(edge, scale);
                if (!is_apart) {
                    const start = across[c] - halfBefore(table.widestDown(y, c), scale);
                    const end = across[c + 1] + halfAfter(table.widestDown(y, c + 1), scale);
                    try scratch.appendParts(breaks, edge, .{ .x = start, .y = down[y] - before, .w = end - start, .h = thickness }, false, null, null);
                    continue;
                }
                for ([_]usize{ y - 1, y }, [_]f32{ spans[y - 1].end, spans[y].start }) |r, line| {
                    const start = across[c] - halfBefore(table.edgeDown(r, c), scale);
                    const end = across[c + 1] + halfAfter(table.edgeDown(r, c + 1), scale);
                    const half: [2]f32 = if (r < y) .{ line - before, line } else .{ line, line - before + thickness };
                    try scratch.appendParts(breaks, edge, .{ .x = start, .y = line - before, .w = end - start, .h = thickness }, false, half, null);
                }
            }
        }
        for (0..rows) |r| {
            const inside: ?u32 = for (table.cells.items) |cell| {
                if (cell.node != none and cell.row <= r and r < cell.row + cell.rows) break cell.node;
            } else null;
            const starts_column = isBetween(breaks, spans, r);
            const ends_column = isBetween(breaks, spans, r + 1);
            for (0..count + 1) |x| {
                const edge = table.edgeDown(r, x);
                if (!edge.isShown()) continue;
                const start = if (starts_column) spans[r].start else down[r] - halfBefore(table.widestAcross(r, x), scale);
                const end = if (ends_column) spans[r].end else down[r + 1] + halfAfter(table.widestAcross(r + 1, x), scale);
                const before = halfBefore(edge, scale);
                try scratch.appendParts(breaks, edge, .{ .x = across[x] - before, .y = start, .w = before + halfAfter(edge, scale), .h = end - start }, true, null, inside);
            }
        }
        const own_end = scratch.segments.items.len;
        for (tape.columnScratch().?.cut.repeats.items) |repeat| {
            const group = for (table.row_groups.items) |*group| {
                if (group.node == repeat.node) break group;
            } else continue;
            // The borders around the section stand again with it.
            var box = tape.nodes.items(.rect)[repeat.node];
            var above: f32 = 0;
            var below: f32 = 0;
            for (0..count) |c| {
                above = @max(above, halfBefore(table.edgeAcross(group.first, c), scale));
                below = @max(below, halfAfter(table.edgeAcross(group.first + group.count, c), scale));
            }
            box.y -= above;
            box.h += above + below;
            for (first..own_end) |i| {
                var border = scratch.segments.items[i];
                if (border.rect.x > box.x + box.w or border.rect.x + border.rect.w < box.x) continue;
                if (border.rect.y < box.y or border.rect.y + border.rect.h > box.y + box.h) continue;
                border.rect.x += repeat.by.x;
                border.rect.y += repeat.by.y;
                try scratch.segments.append(scratch.gpa, border);
            }
        }
    }

    /// Whether a column ends between row `y` of `spans` and the one before it.
    fn isBetween(breaks: *const css_fragments.Breaks, spans: []const Span, y: usize) bool {
        return y != 0 and y != spans.len and breaks.areApart(spans[y - 1].end, spans[y].start);
    }

    /// `appendEdge` for a `rect` in the flow of `breaks`, of which `band` shows
    /// where it is not null, cut to the columns, inside element `inside`.
    fn appendParts(scratch: *Scratch, breaks: *const css_fragments.Breaks, edge: Edge, rect: geometry.Rect, is_down: bool, band: ?[2]f32, inside: ?u32) Allocator.Error!void {
        if (std.math.isNan(rect.x + rect.y + rect.w + rect.h)) return;
        const first = scratch.segments.items.len;
        try scratch.appendEdge(edge, rect, is_down, breaks.scale);
        var whole: [2]Segment = undefined;
        const made = scratch.segments.items[first..];
        @memcpy(whole[0..made.len], made);
        scratch.segments.shrinkRetainingCapacity(first);
        for (whole[0..made.len]) |segment| {
            var shown = segment.rect;
            if (band) |ends| {
                shown.y = @max(shown.y, ends[0]);
                shown.h = @min(segment.rect.y + segment.rect.h, ends[1]) - shown.y;
            }
            var parts = breaks.parts(shown, inside);
            while (parts.next()) |part| {
                var cut = segment;
                cut.rect = part;
                try scratch.segments.append(scratch.gpa, cut);
            }
        }
    }

    /// Appends the segments that draw the border of `edge` over `rect`,
    /// down a column line when `is_down`, as WebKit's
    /// `BorderPainter::drawLineForBoxSide` draws a side of a cell's
    /// collapsed border: `double` as two lines each a third of the width,
    /// rounded up to a device pixel, or solid under three device pixels,
    /// and `groove` and `ridge` as two halves split on the device pixel at
    /// or past the middle, the first drawn as `inset` or `outset` draws a
    /// top or a left side and the second as the other. `inset` draws as
    /// `ridge` and `outset` as `groove` (CSS 2.2 §17.6.3).
    fn appendEdge(scratch: *Scratch, edge: Edge, rect: geometry.Rect, is_down: bool, scale: f32) Allocator.Error!void {
        const thickness = if (is_down) rect.w else rect.h;
        switch (collapsedStyle(edge.side.style)) {
            .double => if (thickness * scale >= 3) {
                const third = @ceil(thickness / 3 * scale) / scale;
                try scratch.appendSegment(edge, strip(rect, is_down, 0, third), .solid, is_down);
                try scratch.appendSegment(edge, strip(rect, is_down, thickness - third, third), .solid, is_down);
            } else try scratch.appendSegment(edge, rect, .solid, is_down),
            .groove, .ridge => |kind| {
                const start = if (is_down) rect.x else rect.y;
                const is_turned = scratch.is_reversed[@intFromBool(!is_down)];
                const middle = if (is_turned)
                    @floor((start + thickness / 2) * scale) / scale - start
                else
                    @ceil((start + thickness / 2) * scale) / scale - start;
                const outer: style.BorderStyle = if ((kind == .groove) != is_turned) .inset else .outset;
                const inner: style.BorderStyle = if (outer == .inset) .outset else .inset;
                if (middle > 0) try scratch.appendSegment(edge, strip(rect, is_down, 0, middle), outer, is_down);
                if (thickness > middle) try scratch.appendSegment(edge, strip(rect, is_down, middle, thickness - middle), inner, is_down);
            },
            else => |kind| try scratch.appendSegment(edge, rect, kind, is_down),
        }
    }

    fn appendSegment(scratch: *Scratch, edge: Edge, rect: geometry.Rect, segment_style: style.BorderStyle, is_down: bool) Allocator.Error!void {
        try scratch.segments.append(scratch.gpa, .{
            .rect = rect,
            .color = edge.side.color,
            .style = segment_style,
            .is_down = is_down,
            .rank = .{ .width = edge.side.width, .style = styleRank(edge.side.style), .precedence = edge.precedence, .cell = edge.cell },
        });
    }

    /// Puts what collapsed borders leave of the border and the padding of
    /// each table and cell in `layouts`, and notes in its record what that
    /// adds to what it declared, which `flexbox` finds by its element (CSS 2.2
    /// §17.6.2). Returns whether a table's borders collapse.
    pub fn useInsets(scratch: *const Scratch, layouts: []Tape.Layout, flexbox: []const u32, rare_layouts: []Tape.RareLayout) bool {
        var is_used = false;
        for (scratch.tables.items[0..scratch.count]) |table| {
            if (!table.options.is_collapsed) continue;
            is_used = true;
            rare_layouts[flexbox[table.node]].addPadding(&layouts[table.node], table.used, layouts[table.node].padding);
            for (table.cells.items) |cell| {
                if (cell.node != none) rare_layouts[flexbox[cell.node]].addPadding(&layouts[cell.node], cell.used, cell.insets);
            }
        }
        return is_used;
    }

    /// The place of element `n`.
    pub inline fn placeOf(scratch: *const Scratch, n: usize) Place {
        return scratch.places.items[n];
    }

    /// The table that element `n` is the element of, or holds.
    pub fn tableOf(scratch: *Scratch, n: usize) *Table {
        return &scratch.tables.items[scratch.places.items[n].table];
    }
};

/// What `gather` reads of a tape: its columns, and each element's flexbox
/// record through an index.
pub const Source = struct {
    kinds: []const Tape.Kind,
    ends: []const u32,
    layouts: []const Tape.Layout,
    paints: []const Tape.Paint,
    /// Each element's index in `rare_layouts`, or `Tape.RareLayout.none`.
    flexbox: []const u32,
    rare_layouts: []const Tape.RareLayout,
    /// The tape's decors, whose effects hold the border styles and colors
    /// of each side, or none for a tape gathered without them.
    decors: []const Tape.Decor = &.{},
    scale: f32 = 1,
    /// The tape, whose records of `Tape.Inherited` say which rows, groups
    /// and columns collapse, or none for a tape gathered without them.
    tape: ?*const Tape = null,
    /// The elements that are positioned, and those that are paragraphs, in
    /// their order, or none for a tape of layout, which has neither.
    positions: []const Tape.Position = &.{},
    paragraphs: []const Tape.Paragraph = &.{},
    /// The flow that the tape is in. A decor stays as the screen has it.
    frame: style.WritingMode = .horizontal_tb,

    fn isOutOfFlow(source: *const Source, n: u32) bool {
        const at = std.sort.binarySearch(Tape.Position, source.positions, n, struct {
            fn order(key: u32, record: Tape.Position) std.math.Order {
                return std.math.order(key, record.node);
            }
        }.order) orelse return false;
        return source.positions[at].position.isOutOfFlow();
    }

    fn isParagraph(source: *const Source, n: usize) bool {
        return std.sort.binarySearch(Tape.Paragraph, source.paragraphs, @as(u32, @intCast(n)), struct {
            fn order(key: u32, record: Tape.Paragraph) std.math.Order {
                return std.math.order(key, record.node);
            }
        }.order) != null;
    }

    /// Whether element `n` is `visibility: collapse`, from the nearest
    /// element at or above it that declares a visibility.
    fn isCollapsed(source: Source, n: usize) bool {
        const tape = source.tape orelse return false;
        return visibility.visibilityOf(tape, @intCast(n)) == .collapse;
    }

    fn displayOf(source: Source, n: usize) style.Display {
        const index = source.flexbox[n];
        return if (index == Tape.RareLayout.none or source.kinds[n] != .box) .flex else source.rare_layouts[index].display;
    }

    fn rareLayoutOf(source: Source, n: usize) ?*const Tape.RareLayout {
        const index = source.flexbox[n];
        return if (index == Tape.RareLayout.none) null else &source.rare_layouts[index];
    }

    /// The border element `n` declares, each side with its style and
    /// color.
    fn borderOf(source: Source, n: usize) Border {
        const paint = source.paints[n];
        var styles: style.BorderStyles = .solid;
        var colors: style.BorderColors = .all(paint.border_color);
        if (findDecor(source.decors, @intCast(n))) |decor| {
            styles = decor.effect.border_styles;
            if (decor.effect.border_colors) |own| colors = own;
            if (source.frame != .horizontal_tb) {
                styles = css_flows.turned(style.BorderStyles, styles, .horizontal_tb, source.frame);
                colors = css_flows.turned(style.BorderColors, colors, .horizontal_tb, source.frame);
            }
        }
        const widths = paint.border_widths;
        return .{
            .top = .{ .width = source.snapped(widths.top), .style = styles.top, .color = colors.top },
            .right = .{ .width = source.snapped(widths.right), .style = styles.right, .color = colors.right },
            .bottom = .{ .width = source.snapped(widths.bottom), .style = styles.bottom, .color = colors.bottom },
            .left = .{ .width = source.snapped(widths.left), .style = styles.left, .color = colors.left },
        };
    }

    /// A border `width` as a whole number of device pixels, rounded down and
    /// at least one, by which borders compare (css-values-4 §snap-a-length-as-a-border-width).
    fn snapped(source: Source, width: f32) f32 {
        return if (width > 0) @max(@floor(width * source.scale), 1) / source.scale else 0;
    }

    /// The width column or group of columns `n` declares, or a cell, whose
    /// border and padding `cellOf` adds.
    fn widthOf(source: Source, n: usize) Width {
        return switch (source.layouts[n].width) {
            .fixed => |length| .{ .fixed = length },
            .percent => |fraction| .{ .percent = fraction },
            .fit, .grow, .min_content, .max_content, .fit_content => .auto,
        };
    }

    /// `widthOf` of cell or column `n`, where a width that adds a length to a
    /// percent is `auto`, as css-tables-3 §computing-column-measures has it.
    fn columnWidthOf(source: Source, n: usize) Width {
        if (source.layouts[n].width == .percent) if (source.lengthsOf(n)) |lengths| {
            if (lengths.width != 0) return .auto;
        };
        return source.widthOf(n);
    }

    /// What the lengths of element `n` hold past the fields of its record,
    /// or null for nothing.
    fn lengthsOf(source: Source, n: usize) ?*const style.Lengths {
        const record = source.rareLayoutOf(n) orelse return null;
        if (record.lengths == Tape.RareLayout.none) return null;
        const scratch = (source.tape orelse return null).layout_scratch orelse return null;
        return &scratch.lengths.items[record.lengths];
    }

    /// The part of the height around it that group of rows, row or cell `n`
    /// declares, or null. One that adds a length to it is `auto`, as in
    /// `columnWidthOf`.
    fn shareOf(source: Source, n: usize) ?f32 {
        const height = source.layouts[n].height;
        if (height != .percent) return null;
        if (source.lengthsOf(n)) |lengths| if (lengths.height != 0) return null;
        return height.percent;
    }

    fn groupHeightOf(source: Source, n: usize) Width {
        if (source.heightOf(n)) |height| return .{ .fixed = height };
        return if (source.shareOf(n)) |share| .{ .percent = share } else .auto;
    }

    /// The height group of rows, row or cell `n` declares, as `widthOf`.
    fn heightOf(source: Source, n: usize) ?f32 {
        return switch (source.layouts[n].height) {
            .fixed => |length| length,
            .fit, .grow, .percent, .min_content, .max_content, .fit_content => null,
        };
    }
};

fn findDecor(decors: []const Tape.Decor, node: u32) ?*const Tape.Decor {
    const index = std.sort.binarySearch(Tape.Decor, decors, node, struct {
        fn order(key: u32, decor: Tape.Decor) std.math.Order {
            return std.math.order(key, decor.node);
        }
    }.order) orelse return null;
    return &decors[index];
}

/// The children of an element as a table sees them: those whose `display`
/// is `contents` give their children in their place, and those whose
/// `display` is `none` or that are out of flow are left out, as css-display-3
/// and css-position-3 have it.
const Children = struct {
    /// The ends of the elements whose children the walk is in, innermost
    /// last.
    stack: [8]u32 = undefined,
    depth: u32 = 0,
    at: u32,
    /// The walk gives no child from here on.
    limit: u32,

    fn init(source: *const Source, n: usize) Children {
        var children: Children = .{ .at = @intCast(n + 1), .limit = source.ends[n] };
        children.stack[0] = source.ends[n];
        children.depth = 1;
        return children;
    }

    fn next(children: *Children, source: *const Source) ?u32 {
        while (children.depth != 0 and children.at < children.limit) {
            const end = children.stack[children.depth - 1];
            if (children.at >= end) {
                children.depth -= 1;
                continue;
            }
            const c = children.at;
            children.at = source.ends[c];
            switch (source.displayOf(c)) {
                .none => continue,
                .contents => if (children.depth < children.stack.len and source.ends[c] > c + 1) {
                    children.stack[children.depth] = source.ends[c];
                    children.depth += 1;
                    children.at = c + 1;
                    continue;
                } else continue,
                else => if (!source.isOutOfFlow(c)) return c,
            }
        }
        return null;
    }

    /// The next child without moving past it.
    fn peek(children: Children, source: *const Source) ?u32 {
        var copy = children;
        return copy.next(source);
    }

    /// Moves past the children after `c`, the last one the walk gave, up to
    /// the next that `level` takes, or up to the next it does not when
    /// `is_taken`, and returns the walk of `c` and those.
    fn run(children: *Children, source: *const Source, c: u32, level: Level, is_taken: bool) Children {
        var inside = children.*;
        inside.at = c;
        inside.limit = source.ends[c];
        while (children.peek(source)) |k| {
            if (level.takes(source.displayOf(k)) != is_taken) break;
            _ = children.next(source);
            inside.limit = source.ends[k];
        }
        return inside;
    }
};

/// What holds boxes of a table, by which of them it takes without a cell
/// around them.
const Level = enum {
    /// A table, which takes every part. It makes the row around a cell itself.
    table,
    /// A group of rows, which makes the row around a cell itself.
    group,
    row,

    fn of(display: style.Display) ?Level {
        if (display.isTable()) return .table;
        if (display.isRowGroup()) return .group;
        return if (display == .table_row) .row else null;
    }

    fn takes(level: Level, display: style.Display) bool {
        return switch (level) {
            .table => display.isTablePart(),
            .group => display == .table_row or display == .table_cell,
            .row => display == .table_cell,
        };
    }
};

/// A box that no element has and that CSS makes around boxes of a table out of
/// their place: a table around parts that no table holds, or a cell around
/// boxes that no cell holds (CSS 2.2 §17.2.1). A table makes the rows and the
/// groups it lacks itself, and they have no box.
pub const Missing = struct {
    /// The walk of the boxes it holds, from the first of them up to one past
    /// the last descendant of the last.
    inside: Children,
    display: style.Display,
    /// Written by layout: its index on the tape of boxes.
    box: u32 = none,

    fn isBefore(_: void, a: Missing, b: Missing) bool {
        return a.inside.at < b.inside.at;
    }

    pub fn order(box: u32, missing: Missing) std.math.Order {
        return std.math.order(box, missing.box);
    }
};

/// The element of a `Missing` box, whose parent and end layout fills in.
pub const missing_element: Tape.Element = .{
    .kind = .box,
    .parent = 0,
    .end = 0,
    .key = @fromBackingInt(0),
    .layout = .{
        .direction = .column,
        .align_main = .start,
        .align_cross = .stretch,
        .width = .{ .fit = .{} },
        .height = .{ .fit = .{} },
        .padding = .{},
        .gap = 0,
        .scroll = .none,
    },
    .paint = .{ .background = .transparent, .border_color = .transparent, .border_widths = .{}, .radius = .{} },
    .payload = 0,
    .rect = .{},
};

/// Finds the tables of the tape `source` describes and builds each, and
/// notes every element's place in them in `scratch`: each element whose
/// `display` is a table's, and each table that is `missing`. Returns whether
/// the tape has a table.
pub fn gather(scratch: *Scratch, source: Source, missing: []const Missing) Allocator.Error!bool {
    const gpa = scratch.gpa;
    const len = source.kinds.len;
    scratch.count = 0;
    try scratch.places.resize(gpa, len);
    @memset(scratch.places.items, .{});
    try scratch.handed.resize(gpa, len);
    inherit.handDownTable(source.ends, source.flexbox, source.rare_layouts, scratch.handed.items);
    markBlocks(scratch.places.items, &source);
    for (0..len) |n| {
        if (source.kinds[n] != .box or !source.displayOf(n).isTable()) continue;
        const index = try scratch.addTable();
        scratch.places.items[n] = .{ .role = .table, .table = index, .index = 0 };
        try build(scratch, &scratch.tables.items[index], index, source, @intCast(n), .init(&source, n));
    }
    for (missing) |box| {
        if (box.display != .table) continue;
        const index = try scratch.addTable();
        try build(scratch, &scratch.tables.items[index], index, source, none, box.inside);
    }
    return scratch.count != 0;
}

/// Marks each part of a table whose parent lays its children out as flex
/// or grid items with the role `block`, as css-display-3 §2.7 blockifies a
/// flex item, and so the first element, as it does the root. A parent whose
/// `display` is `contents` gives its children to its own parent.
fn markBlocks(places: []Place, source: *const Source) void {
    if (places.len != 0 and source.displayOf(0).isTablePart()) places[0].role = .block;
    for (0..source.kinds.len) |n| {
        if (source.kinds[n] != .box or source.ends[n] == n + 1) continue;
        const display = source.displayOf(n);
        if (display != .flex and display != .inline_flex) continue;
        var children: Children = .init(source, n);
        while (children.next(source)) |c| {
            if (source.kinds[c] == .box and source.displayOf(c).isTablePart()) places[c].role = .block;
        }
    }
}

/// Builds `table`, whose element is `n`, or `none` where CSS makes it, around
/// the boxes that `inside` walks.
fn build(scratch: *Scratch, table: *Table, index: u32, source: Source, n: u32, inside: Children) Allocator.Error!void {
    const gpa = scratch.gpa;
    var options: Options = .{ .scale = source.scale };
    if (n != none) if (source.rareLayoutOf(n)) |own| {
        // Fixed layout needs a width to share, and a table with none lays
        // out automatically (§17.5.2.1).
        if (own.table.layout == .fixed and source.layouts[n].width != .fit) options.layout = .fixed;
    };
    // A table CSS makes inherits from the element around it.
    const heir = if (n != none) n else source.tape.?.nodes.items(.parent)[inside.at];
    if (source.tape) |tape| options.is_right_to_left = tape.isRightToLeft(heir);
    options.has_width = n != none and source.layouts[n].width != .fit;
    options.widening = wideningOf(source, n);
    options.is_collapsed = scratch.handed.items[heir].border_collapse == .collapse;
    options.spacing = scratch.handed.items[heir].border_spacing;
    table.reset(options);
    table.node = n;
    if (n != none) table.border = source.borderOf(n);
    const places = scratch.places.items;
    const handed = scratch.handed.items;

    // The columns and the captions, in the order they come.
    var children = inside;
    while (children.next(&source)) |c| {
        switch (source.displayOf(c)) {
            .table_caption => {
                places[c] = .{ .role = .caption, .table = index, .index = @intCast(table.captions.items.len) };
                try table.captions.append(gpa, .{ .node = c, .side = handed[c].caption_side });
            },
            .table_column_group => {
                places[c] = .{ .role = .column_group, .table = index, .index = @intCast(table.column_groups.items.len) };
                try table.startColumnGroup(gpa, c, boundedWidthOf(source, c), source.borderOf(c));
                var has_column = false;
                var inner: Children = .init(&source, c);
                while (inner.next(&source)) |k| {
                    if (source.displayOf(k) != .table_column) continue;
                    has_column = true;
                    places[k] = .{ .role = .column, .table = index, .index = @intCast(table.columns.items.len) };
                    var column = columnOf(source, k);
                    column.is_collapsed = column.is_collapsed or source.isCollapsed(c);
                    try table.addColumn(gpa, column, spanOf(source, k), true);
                }
                if (!has_column) try table.addColumn(gpa, .{ .is_collapsed = source.isCollapsed(c) }, spanOf(source, c), true);
            },
            .table_column => {
                places[c] = .{ .role = .column, .table = index, .index = @intCast(table.columns.items.len) };
                try table.addColumn(gpa, columnOf(source, c), spanOf(source, c), false);
            },
            else => {},
        }
    }

    // The rows: the first header group first, the first footer group last,
    // and the rest in the order they come, with the groups and rows CSS
    // makes around rows and cells that have none (§17.2.1).
    var header: u32 = none;
    var footer: u32 = none;
    children = inside;
    while (children.next(&source)) |c| {
        const display = source.displayOf(c);
        if (display == .table_header_group and header == none) header = c;
        if (display == .table_footer_group and footer == none) footer = c;
    }
    if (header != none) try addGroup(gpa, table, places, handed, index, source, header);
    children = inside;
    var is_open = false;
    var is_row_open = false;
    while (children.next(&source)) |c| {
        const display = source.displayOf(c);
        if (display.isRowGroup()) {
            is_open = false;
            if (c == header or c == footer) continue;
            try addGroup(gpa, table, places, handed, index, source, c);
            continue;
        }
        switch (display) {
            .table_caption, .table_column_group, .table_column => continue,
            else => {},
        }
        if (!is_open) {
            try table.startGroup(gpa, .{ .node = none, .first = 0 });
            is_open = true;
            is_row_open = false;
        }
        if (display == .table_row) {
            is_row_open = false;
            try addRow(gpa, table, places, handed, index, source, c, false);
            continue;
        }
        // A cell or a box out of place goes in a row CSS makes, which
        // takes the boxes up to the next row or group.
        if (!is_row_open) {
            try table.startRow(gpa, .{});
            is_row_open = true;
        }
        try addCell(gpa, table, places, handed, index, source, c, &children, .table);
    }
    if (footer != none) try addGroup(gpa, table, places, handed, index, source, footer);
    try table.finish(gpa);
    if (options.is_right_to_left) {
        var c = table.columns.items.len;
        while (c > 0) {
            c -= 1;
            const node = table.columns.items[c].node;
            if (node != none) places[node].index = @intCast(c);
        }
    }
    if (table.options.is_collapsed) try table.collapse(gpa);
}

/// How the percents of the columns of table `n` make it wider: not at all in
/// a cell, whose own table shares out the room, and to no infinite width in a
/// flex container or a grid, which would grow with it, as Blink's
/// `TableNode::AllowColumnPercentages` has it.
fn wideningOf(source: Source, n: u32) Widening {
    const tape = source.tape orelse return .full;
    if (n == none) return .full;
    const parents = tape.nodes.items(.parent);
    var widening: Widening = .full;
    var at = n;
    while (at != 0) {
        at = parents[at];
        switch (source.displayOf(at)) {
            .table_cell => return .none,
            .flex, .inline_flex => widening = .finite,
            else => {},
        }
    }
    return widening;
}

/// The width that column or group of columns `n` declares, within the limits
/// that are lengths, of which a minimum alone is a width (css-tables-3
/// §computing-column-measures).
fn boundedWidthOf(source: Source, n: usize) Width {
    const width = source.columnWidthOf(n);
    const own = source.rareLayoutOf(n) orelse return width;
    const least: f32 = if (own.min_width == .fixed) own.min_width.fixed else 0;
    const most: f32 = if (own.max_width == .fixed) own.max_width.fixed else std.math.inf(f32);
    return switch (width) {
        .fixed => |length| .{ .fixed = @max(@min(length, most), least) },
        .auto => if (least > 0) .{ .fixed = least } else .auto,
        .percent => width,
    };
}

fn columnOf(source: Source, n: usize) Column {
    return .{ .node = @intCast(n), .width = boundedWidthOf(source, n), .border = source.borderOf(n), .is_collapsed = source.isCollapsed(n) };
}

fn spanOf(source: Source, n: usize) u32 {
    const flexbox = source.rareLayoutOf(n) orelse return 1;
    return @max(flexbox.column_span, 1);
}

fn addGroup(gpa: Allocator, table: *Table, places: []Place, handed: []const inherit.TableValues, index: u32, source: Source, g: u32) Allocator.Error!void {
    places[g] = .{ .role = .row_group, .table = index, .index = @intCast(table.row_groups.items.len) };
    try table.startGroup(gpa, .{ .node = g, .first = 0, .height = source.groupHeightOf(g), .border = source.borderOf(g) });
    const is_collapsed = source.isCollapsed(g);
    var children: Children = .init(&source, g);
    var is_open = false;
    while (children.next(&source)) |c| {
        if (source.displayOf(c) == .table_row) {
            is_open = false;
            try addRow(gpa, table, places, handed, index, source, c, is_collapsed);
            continue;
        }
        if (!is_open) {
            try table.startRow(gpa, .{ .is_collapsed = is_collapsed });
            is_open = true;
        }
        try addCell(gpa, table, places, handed, index, source, c, &children, .group);
    }
}

/// Adds row element `r`, which collapses when it or its group does.
fn addRow(gpa: Allocator, table: *Table, places: []Place, handed: []const inherit.TableValues, index: u32, source: Source, r: u32, is_group_collapsed: bool) Allocator.Error!void {
    places[r] = .{ .role = .row, .table = index, .index = @intCast(table.rows.items.len) };
    try table.startRow(gpa, .{ .node = r, .height = source.heightOf(r), .share = source.shareOf(r), .border = source.borderOf(r), .is_collapsed = is_group_collapsed or source.isCollapsed(r) });
    var children: Children = .init(&source, r);
    while (children.next(&source)) |c| try addCell(gpa, table, places, handed, index, source, c, &children, .row);
}

/// Adds element `c`, a child of a `level`, as a cell, or, when it is no cell,
/// the cell that CSS makes around it and the boxes after it, which
/// `findMissing` names.
fn addCell(gpa: Allocator, table: *Table, places: []Place, handed: []const inherit.TableValues, index: u32, source: Source, c: u32, children: *Children, level: Level) Allocator.Error!void {
    if (source.displayOf(c) == .table_cell) {
        const cell = cellOf(source, c, handed[c]);
        places[c] = .{ .role = .cell, .table = index, .index = try table.addCell(gpa, cell) };
        if (cell.rows == 1) if (source.shareOf(c)) |share| table.raiseShare(share);
        return;
    }
    _ = children.run(&source, c, level, false);
    _ = try table.addCell(gpa, .{});
}

/// Where the `align-content` of a cell puts its content, which wins over its
/// `vertical-align` (css-align-3 §5.1.1).
fn contentAlign(alignment: style.AlignContent) VerticalAlign {
    const share = css_alignment.ofBlocks(alignment).fits;
    return if (share == 0) .top else if (share == 1) .bottom else .middle;
}

/// Where a cell that declares `cell` puts its content.
pub fn alignOf(cell: *const Tape.RareLayout) VerticalAlign {
    return if (cell.align_content == .stretch) cell.vertical_align else contentAlign(cell.align_content);
}

/// How far down its content box `cell` holds lines that leave `free` of it once
/// a part of them has its share of the height, where they were to stand `shift`
/// down before.
pub fn lateShift(cell: *const Tape.RareLayout, shift: f32, free: f32) f32 {
    return switch (alignOf(cell)) {
        .top, .baseline => shift,
        .middle => @max(free, 0) / 2,
        .bottom => @max(free, 0),
    };
}

/// The cell element `c` declares, which takes `handed` of what CSS
/// inherits.
fn cellOf(source: Source, c: u32, handed: inherit.TableValues) Cell {
    const own = source.rareLayoutOf(c).?;
    const paint = source.paints[c];
    const insets = own.declaredPadding(source.layouts[c].padding);
    const has_children = source.ends[c] > c + 1;
    const widths = paint.border_widths;
    const has_border = widths.top != 0 or widths.right != 0 or widths.bottom != 0 or widths.left != 0;
    const has_padding = insets.top != 0 or insets.right != 0 or insets.bottom != 0 or insets.left != 0;
    var width = source.columnWidthOf(c);
    var height = source.heightOf(c);
    var min_width: f32 = if (own.min_width == .fixed) own.min_width.fixed else 0;
    var max_width: f32 = if (own.max_width == .fixed) own.max_width.fixed else std.math.inf(f32);
    if (width == .fixed) width.fixed = @max(@min(width.fixed, max_width), min_width);
    const is_content_box = own.box_sizing == .content_box;
    if (is_content_box) {
        const across = insets.left + insets.right;
        if (width == .fixed) width.fixed += across;
        if (min_width > 0) min_width += across;
        max_width += across;
        if (height) |*length| length.* += insets.top + insets.bottom;
    }
    return .{
        .node = c,
        .rows = @max(own.row_span, 1),
        .columns = @max(own.column_span, 1),
        .width = width,
        .min_width = min_width,
        .max_width = max_width,
        .height = height,
        .vertical_align = alignOf(own),
        .border = source.borderOf(c),
        .insets = insets,
        .padding = .{
            .top = @max(insets.top - widths.top, 0),
            .right = @max(insets.right - widths.right, 0),
            .bottom = @max(insets.bottom - widths.bottom, 0),
            .left = @max(insets.left - widths.left, 0),
        },
        .is_content_box = is_content_box,
        .has_children = has_children,
        .has_content = has_children or has_border or has_padding or paint.background.a != 0,
        .hides_empty = handed.empty_cells == .hide,
    };
}

const testing = std.testing;

fn testTable(options: Options) Table {
    var table: Table = .empty;
    table.reset(options);
    return table;
}

/// Adds a row of cells with these least and largest widths.
fn addTestRow(table: *Table, widths: []const [2]f32) !void {
    try table.startRow(testing.allocator, .{});
    for (widths) |pair| _ = try table.addCell(testing.allocator, .{ .min = pair[0], .max = pair[1] });
}

test "a cell takes the first slot that no cell above covers (CSS 2.2 §17.5)" {
    const gpa = testing.allocator;
    var table = testTable(.{});
    defer table.deinit(gpa);
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    try table.startRow(gpa, .{});
    _ = try table.addCell(gpa, .{ .rows = 2 });
    _ = try table.addCell(gpa, .{ .columns = 2 });
    try table.startRow(gpa, .{});
    const below = try table.addCell(gpa, .{});
    const last = try table.addCell(gpa, .{ .rows = 5 });
    try table.finish(gpa);
    try testing.expectEqual(3, table.column_count);
    try testing.expectEqual(1, table.cells.items[below].column);
    try testing.expectEqual(2, table.cells.items[last].column);
    // A row span stops at the last row of its group.
    try testing.expectEqual(1, table.cells.items[last].rows);
    try testing.expectEqual(0, table.cellAt(1, 0));
    try testing.expectEqual(1, table.cellAt(0, 2));
}

test "a span covers slots only within its group of rows" {
    const gpa = testing.allocator;
    var table = testTable(.{});
    defer table.deinit(gpa);
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    try table.startRow(gpa, .{});
    const tall = try table.addCell(gpa, .{ .rows = 3 });
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    try table.startRow(gpa, .{});
    const next = try table.addCell(gpa, .{});
    try table.finish(gpa);
    try testing.expectEqual(1, table.cells.items[tall].rows);
    try testing.expectEqual(0, table.cells.items[next].column);
}

test "automatic layout gives each column its largest width, and more in proportion to it (§17.5.2.2)" {
    const gpa = testing.allocator;
    var table = testTable(.{ .spacing = .all(2) });
    defer table.deinit(gpa);
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    try addTestRow(&table, &.{ .{ 20, 40 }, .{ 10, 120 } });
    try addTestRow(&table, &.{ .{ 30, 50 }, .{ 10, 20 } });
    try table.finish(gpa);
    table.measure();
    try testing.expectEqual(30 + 10 + 6, table.min);
    try testing.expectEqual(50 + 120 + 6, table.max);
    table.sizeColumns(table.max);
    try testing.expectEqual(50, table.columns.items[0].size);
    try testing.expectEqual(120, table.columns.items[1].size);
    try testing.expectEqual(54, table.columns.items[1].offset);
    // A wider table gives the 34 pixels more by the largest widths.
    table.sizeColumns(table.max + 34);
    try testing.expectApproxEqAbs(50 + 10, table.columns.items[0].size, 1e-3);
    try testing.expectApproxEqAbs(120 + 24, table.columns.items[1].size, 1e-3);
}

test "a table narrower than its columns' largest widths shares the room by them, as WebKit does" {
    const gpa = testing.allocator;
    var table = testTable(.{});
    defer table.deinit(gpa);
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    try addTestRow(&table, &.{ .{ 50, 100 }, .{ 10, 200 } });
    try table.finish(gpa);
    table.measure();
    table.sizeColumns(200);
    // Each column in turn takes its share of what is left by its largest
    // width, never below its least, and then the rest.
    try testing.expectApproxEqAbs(200.0 * 100.0 / 300.0, table.columns.items[0].size, 0.001);
    try testing.expectApproxEqAbs(200.0 * 200.0 / 300.0, table.columns.items[1].size, 0.001);
    // Below the least widths, the columns keep them and run past.
    table.sizeColumns(40);
    try testing.expectEqual(50, table.columns.items[0].size);
    try testing.expectEqual(10, table.columns.items[1].size);
}

test "a fixed width is a column's width while the table has room, and the rest goes to the others" {
    const gpa = testing.allocator;
    var table = testTable(.{});
    defer table.deinit(gpa);
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    try table.startRow(gpa, .{});
    _ = try table.addCell(gpa, .{ .min = 10, .max = 80, .width = .{ .fixed = 80 } });
    _ = try table.addCell(gpa, .{ .min = 10, .max = 40 });
    try table.finish(gpa);
    table.measure();
    try testing.expectEqual(120, table.max);
    table.sizeColumns(200);
    try testing.expectEqual(80, table.columns.items[0].size);
    try testing.expectEqual(120, table.columns.items[1].size);
}

test "in a column whose element states a width, a cell of none of its own asks for no more than that (css-tables-3 §outer-max-content)" {
    const gpa = testing.allocator;
    var table = testTable(.{});
    defer table.deinit(gpa);
    try table.addColumn(gpa, .{ .width = .{ .fixed = 50 } }, 1, false);
    try table.addColumn(gpa, .{ .width = .{ .fixed = 50 } }, 1, false);
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    try addTestRow(&table, &.{ .{ 10, 120 }, .{ 70, 120 } });
    try table.finish(gpa);
    table.measure();
    try testing.expectEqual(50 + 70, table.max);
}

test "a cell that spans columns widens them by their largest widths" {
    const gpa = testing.allocator;
    var table = testTable(.{ .spacing = .all(4) });
    defer table.deinit(gpa);
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    try addTestRow(&table, &.{ .{ 10, 30 }, .{ 10, 10 } });
    try table.startRow(gpa, .{});
    // 84 wide less the 4 between the two columns is 80 for them, which
    // is 40 more than they have, shared 3 to 1.
    _ = try table.addCell(gpa, .{ .min = 20, .max = 84, .columns = 2 });
    try table.finish(gpa);
    table.measure();
    try testing.expectApproxEqAbs(60, table.columns.items[0].max, 1e-3);
    try testing.expectApproxEqAbs(20, table.columns.items[1].max, 1e-3);
    try testing.expectApproxEqAbs(10, table.columns.items[0].min, 1e-3);
    table.sizeColumns(table.max);
    try testing.expectApproxEqAbs(84, table.cellWidth(2), 1e-3);
}

test "fixed layout reads the column elements and the first row, and shares the rest equally (§17.5.2.1)" {
    const gpa = testing.allocator;
    var table = testTable(.{ .layout = .fixed, .spacing = .all(2) });
    defer table.deinit(gpa);
    try table.addColumn(gpa, .{ .width = .{ .fixed = 100 } }, 1, false);
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    try table.startRow(gpa, .{});
    _ = try table.addCell(gpa, .{ .width = .{ .fixed = 300 } });
    _ = try table.addCell(gpa, .{ .width = .{ .fixed = 50 } });
    _ = try table.addCell(gpa, .{});
    _ = try table.addCell(gpa, .{});
    try table.startRow(gpa, .{});
    // A cell of a later row changes nothing.
    _ = try table.addCell(gpa, .{ .min = 500, .max = 500 });
    try table.finish(gpa);
    table.measure();
    try testing.expectEqual(150 + 10, table.min);
    table.sizeColumns(400);
    const columns = table.columns.items;
    try testing.expectEqual(100, columns[0].size);
    try testing.expectEqual(50, columns[1].size);
    // 400 less five spacings, less the fixed columns, shared by two.
    try testing.expectEqual(120, columns[2].size);
    try testing.expectEqual(120, columns[3].size);
    try testing.expectEqual(400, table.gridWidth());
}

test "a cell aligns its content in the height that it declares (§17.5.3)" {
    const gpa = testing.allocator;
    var table = testTable(.{});
    defer table.deinit(gpa);
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    try table.startRow(gpa, .{});
    const middle = try table.addCell(gpa, .{ .content = 10, .height = 50, .vertical_align = .middle });
    const bottom = try table.addCell(gpa, .{ .content = 10, .height = 50, .vertical_align = .bottom });
    try table.finish(gpa);
    table.sizeRows();
    try testing.expectEqual(20, table.cellShift(middle));
    try testing.expectEqual(40, table.cellShift(bottom));
}

test "rows are as tall as their cells, and baselines line up (§17.5.3)" {
    const gpa = testing.allocator;
    var table = testTable(.{ .spacing = .all(2) });
    defer table.deinit(gpa);
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    try table.startRow(gpa, .{});
    const tall = try table.addCell(gpa, .{ .rows = 2, .content = 30, .vertical_align = .middle });
    const high = try table.addCell(gpa, .{ .content = 20, .ascent = 10 });
    const low = try table.addCell(gpa, .{ .content = 20, .ascent = 18, .insets = .all(4) });
    try table.startRow(gpa, .{ .height = 10 });
    const short = try table.addCell(gpa, .{ .content = 4, .vertical_align = .bottom });
    try table.finish(gpa);
    table.sizeRows();
    const rows = table.rows.items;
    // The first row holds 10 above and 12 below the baseline of `high`
    // and `low` together.
    try testing.expectEqual(18, rows[0].baseline);
    try testing.expectEqual(28, rows[0].size);
    try testing.expectEqual(8, table.cellShift(high));
    try testing.expectEqual(0, table.cellShift(low));
    // The first cell needs less than its rows and the spacing between them.
    try testing.expectEqual(10, rows[1].size);
    try testing.expectEqual(32, rows[1].offset);
    try testing.expectEqual(2 + 28 + 2 + 10 + 2, table.height);
    try testing.expectEqual(5, table.cellShift(tall));
    try testing.expectEqual(6, table.cellShift(short));
    // A taller table gives its room to the row that declares no height.
    table.stretchRows(table.height + 10);
    try testing.expectEqual(38, rows[0].size);
    try testing.expectEqual(10, rows[1].size);
    try testing.expectEqual(42, rows[1].offset);
}

test "the rows under a cell that spans them share what they lack of its height (css-tables-3 §row-layout)" {
    const gpa = testing.allocator;
    const fixed: Row = .{ .height = 10 };
    const Span = struct { rows: u32, height: f32 };
    // A row holds one cell of each height in `content` and of each in `spans`.
    const Line = struct { row: Row = .{}, content: []const f32 = &.{}, spans: []const Span = &.{} };
    const tall: []const Span = &.{.{ .rows = 2, .height = 100 }};
    const taller: []const Span = &.{.{ .rows = 3, .height = 100 }};
    const low: []const Span = &.{.{ .rows = 2, .height = 5 }};
    const cases = [_]struct { lines: []const Line, sizes: []const f32, height: f32 = 0, spacing: f32 = 0 }{
        .{ .lines = &.{ .{ .content = &.{10}, .spans = tall }, .{ .content = &.{30} } }, .sizes = &.{ 25, 75 } },
        .{ .lines = &.{ .{ .content = &.{10}, .spans = tall }, .{ .content = &.{30} } }, .sizes = &.{ 22.5, 67.5 }, .spacing = 10 },
        // A row with no content takes none, and the last takes it all where
        // no row has any.
        .{ .lines = &.{ .{ .content = &.{10}, .spans = taller }, .{}, .{ .content = &.{30} } }, .sizes = &.{ 25, 0, 75 } },
        .{ .lines = &.{ .{ .spans = taller }, .{ .row = .{ .share = 0.5 } }, .{} }, .sizes = &.{ 0, 0, 100 } },
        // A row that declares a height takes none beside one with content that
        // declares none or a percent.
        .{ .lines = &.{ .{ .row = fixed, .spans = tall }, .{ .content = &.{30} } }, .sizes = &.{ 10, 90 } },
        .{ .lines = &.{ .{ .row = fixed, .spans = tall }, .{} }, .sizes = &.{ 100, 0 } },
        .{ .lines = &.{ .{ .row = fixed, .spans = tall }, .{ .row = .{ .height = 30 } } }, .sizes = &.{ 25, 75 } },
        .{ .lines = &.{ .{ .row = .{ .share = 0.5 }, .content = &.{10}, .spans = tall }, .{ .content = &.{30} } }, .sizes = &.{ 25, 75 } },
        // A cell of fewer rows comes before the one around it, and of two that
        // overlap the first does.
        .{ .lines = &.{ .{ .content = &.{10}, .spans = &.{ .{ .rows = 4, .height = 100 }, .{ .rows = 2, .height = 60 } } }, .{ .content = &.{10} }, .{ .content = &.{10} }, .{ .content = &.{10} } }, .sizes = &.{ 37.5, 37.5, 12.5, 12.5 } },
        .{ .lines = &.{ .{ .content = &.{10}, .spans = &.{.{ .rows = 2, .height = 60 }} }, .{ .content = &.{10}, .spans = tall }, .{ .content = &.{10} } }, .sizes = &.{ 10, 250.0 / 3.0, 50.0 / 3.0 } },
        // The rows below the first in which another starts take it all.
        .{ .lines = &.{ .{ .content = &.{10}, .spans = &.{.{ .rows = 4, .height = 100 }} }, .{ .spans = &.{.{ .rows = 3, .height = 5 }} }, .{ .spans = low }, .{ .content = &.{10} } }, .sizes = &.{ 10, 40, 40, 10 } },
        // A table with room to spare stretches the rows as they came out.
        .{ .lines = &.{ .{ .content = &.{10}, .spans = tall }, .{ .content = &.{30} } }, .sizes = &.{ 50, 150 }, .height = 200 },
        // A cell as tall as its rows, and one that ends with its group.
        .{ .lines = &.{ .{ .content = &.{10}, .spans = low }, .{ .content = &.{30} } }, .sizes = &.{ 10, 30 } },
        .{ .lines = &.{ .{ .content = &.{10} }, .{ .content = &.{30}, .spans = tall } }, .sizes = &.{ 10, 100 } },
    };
    for (cases) |case| {
        var table = testTable(.{ .spacing = .{ .horizontal = 0, .vertical = case.spacing } });
        defer table.deinit(gpa);
        try table.startGroup(gpa, .{ .node = none, .first = 0 });
        for (case.lines) |line| {
            try table.startRow(gpa, line.row);
            for (line.content) |height| _ = try table.addCell(gpa, .{ .content = height });
            for (line.spans) |span| _ = try table.addCell(gpa, .{ .rows = span.rows, .content = span.height });
        }
        try table.finish(gpa);
        table.sizeRows();
        table.stretchRows(case.height);
        for (case.sizes, table.rows.items) |expected, row| try testing.expectApproxEqAbs(expected, row.size, 0.001);
    }
}

test "the extra height of a table goes to percents first, then in proportion to the rows that declare no height (css-tables-3 §height-distribution-algorithm)" {
    const gpa = testing.allocator;
    const fixed: Row = .{ .height = 10 };
    const cases = [_]struct { rows: [3]Row, content: [3]f32, sizes: [3]f32 }{
        .{ .rows = @splat(.{}), .content = .{ 10, 30, 0 }, .sizes = .{ 25, 75, 0 } },
        .{ .rows = @splat(.{}), .content = .{ 0, 0, 0 }, .sizes = .{ 100.0 / 3.0, 100.0 / 3.0, 100.0 / 3.0 } },
        .{ .rows = .{ fixed, .{}, .{} }, .content = .{ 10, 10, 30 }, .sizes = .{ 10, 22.5, 67.5 } },
        // A row with no content takes it all beside rows that declare a height.
        .{ .rows = .{ fixed, fixed, .{} }, .content = .{ 10, 10, 0 }, .sizes = .{ 10, 10, 80 } },
        .{ .rows = @splat(fixed), .content = .{ 10, 20, 20 }, .sizes = .{ 20, 40, 40 } },
        .{ .rows = .{ .{ .share = 0.25 }, .{}, .{} }, .content = .{ 10, 10, 30 }, .sizes = .{ 25, 18.75, 56.25 } },
        .{ .rows = .{ .{ .share = 0.25 }, .{}, .{} }, .content = .{ 40, 10, 10 }, .sizes = .{ 40, 30, 30 } },
        // The first percent takes what it asks for before the next.
        .{ .rows = .{ .{ .share = 0.6 }, .{ .share = 0.6 }, .{} }, .content = .{ 10, 10, 10 }, .sizes = .{ 60, 30, 10 } },
        // A collapsed row takes none.
        .{ .rows = .{ .{}, .{ .is_collapsed = true }, .{} }, .content = .{ 10, 10, 30 }, .sizes = .{ 25, 0, 75 } },
    };
    for (cases) |case| {
        var table = testTable(.{});
        defer table.deinit(gpa);
        try table.startGroup(gpa, .{ .node = none, .first = 0 });
        for (case.rows, case.content) |row, content| {
            try table.startRow(gpa, row);
            _ = try table.addCell(gpa, .{ .content = content });
        }
        try table.finish(gpa);
        table.sizeRows();
        table.stretchRows(100);
        for (case.sizes, table.rows.items) |expected, row| try testing.expectApproxEqAbs(expected, row.size, 0.001);
        try testing.expectApproxEqAbs(100, table.height, 0.001);
    }
}

test "a group of rows shares out the height it declares, and counts as one part of its table (CSS 2.2 §10.5, css-tables-3 §height-distribution-algorithm)" {
    const gpa = testing.allocator;
    const fixed: Row = .{ .height = 10 };
    const Group = struct { height: Width = .auto, rows: []const Row, content: []const f32, sizes: []const f32 };
    const cases = [_]struct { height: f32 = 0, spacing: f32 = 0, groups: []const Group, total: f32 }{
        .{ .total = 100, .groups = &.{.{ .height = .{ .fixed = 100 }, .rows = &.{ .{}, .{} }, .content = &.{ 10, 30 }, .sizes = &.{ 25, 75 } }} },
        // A height less than its rows need counts for nothing.
        .{ .total = 40, .groups = &.{.{ .height = .{ .fixed = 20 }, .rows = &.{ .{}, .{} }, .content = &.{ 10, 30 }, .sizes = &.{ 10, 30 } }} },
        .{ .total = 100, .groups = &.{.{ .height = .{ .fixed = 100 }, .rows = &.{ fixed, .{} }, .content = &.{ 10, 30 }, .sizes = &.{ 10, 90 } }} },
        .{ .total = 100, .groups = &.{.{ .height = .{ .fixed = 100 }, .rows = &.{ .{ .share = 0.25 }, .{ .share = 0.5 }, .{} }, .content = &.{ 10, 10, 10 }, .sizes = &.{ 25, 50, 25 } }} },
        // The spacing between its rows is part of it, and that around it is not.
        .{ .total = 120, .spacing = 10, .groups = &.{.{ .height = .{ .fixed = 100 }, .rows = &.{ .{}, .{} }, .content = &.{ 10, 30 }, .sizes = &.{ 22.5, 67.5 } }} },
        // A collapsed row takes its part along.
        .{ .total = 80, .groups = &.{.{ .height = .{ .fixed = 100 }, .rows = &.{ .{}, .{ .is_collapsed = true }, .{} }, .content = &.{ 10, 10, 30 }, .sizes = &.{ 20, 0, 60 } }} },
        .{ .total = 20, .groups = &.{
            .{ .height = .{ .fixed = 100 }, .rows = &.{.{ .is_collapsed = true }}, .content = &.{10}, .sizes = &.{0} },
            .{ .rows = &.{.{}}, .content = &.{20}, .sizes = &.{20} },
        } },
        // The extra height of the table goes to the rows of the other groups.
        .{ .height = 200, .total = 200, .groups = &.{
            .{ .height = .{ .fixed = 60 }, .rows = &.{ .{}, fixed }, .content = &.{ 10, 10 }, .sizes = &.{ 50, 10 } },
            .{ .rows = &.{.{}}, .content = &.{20}, .sizes = &.{140} },
        } },
        .{ .height = 200, .total = 200, .groups = &.{
            .{ .height = .{ .fixed = 60 }, .rows = &.{ .{}, fixed }, .content = &.{ 10, 10 }, .sizes = &.{ 110, 10 } },
            .{ .height = .{ .fixed = 40 }, .rows = &.{.{}}, .content = &.{20}, .sizes = &.{80} },
        } },
        // The percent of a row is a part of its group where that has a height,
        // and of the table elsewhere.
        .{ .height = 200, .total = 200, .groups = &.{
            .{ .height = .{ .percent = 0.4 }, .rows = &.{ .{}, .{ .share = 0.3 } }, .content = &.{ 10, 10 }, .sizes = &.{ 56, 24 } },
            .{ .rows = &.{ .{ .share = 0.4 }, .{} }, .content = &.{ 10, 20 }, .sizes = &.{ 80, 40 } },
        } },
        // A percent of a table with no height is none.
        .{ .total = 10, .groups = &.{.{ .height = .{ .percent = 0.5 }, .rows = &.{.{}}, .content = &.{10}, .sizes = &.{10} }} },
        // A group whose rows all collapse takes no part.
        .{ .height = 100, .total = 100, .groups = &.{
            .{ .height = .{ .percent = 0.5 }, .rows = &.{.{ .is_collapsed = true }}, .content = &.{10}, .sizes = &.{0} },
            .{ .rows = &.{.{}}, .content = &.{20}, .sizes = &.{100} },
        } },
    };
    for (cases) |case| {
        var table = testTable(.{ .spacing = .{ .horizontal = 0, .vertical = case.spacing } });
        defer table.deinit(gpa);
        for (case.groups) |group| {
            try table.startGroup(gpa, .{ .node = none, .first = 0, .height = group.height });
            for (group.rows, group.content) |row, content| {
                try table.startRow(gpa, row);
                _ = try table.addCell(gpa, .{ .content = content });
            }
        }
        try table.finish(gpa);
        table.sizeRows();
        table.stretchRows(case.height);
        var r: usize = 0;
        for (case.groups) |group| for (group.sizes) |expected| {
            try testing.expectApproxEqAbs(expected, table.rows.items[r].size, 0.001);
            r += 1;
        };
        try testing.expectApproxEqAbs(case.total, table.height, 0.001);
    }
}

test "the collapsed borders of the example in CSS 2.2 §17.6.2.1" {
    // table { border: 5px solid yellow } #col1 { border: 3px solid black }
    // td { border: 1px solid red } td.cell5 { border: 5px dashed blue }
    // td.cell6 { border: 5px solid green }, in five rows of three cells.
    const gpa = testing.allocator;
    const yellow: Color = .rgb(0xffff00);
    const black: Color = .rgb(0x000000);
    const red: Color = .rgb(0xff0000);
    const blue: Color = .rgb(0x0000ff);
    const green: Color = .rgb(0x008000);
    const sides = struct {
        fn all(width: f32, border_style: style.BorderStyle, color: Color) Border {
            const side: Side = .{ .width = width, .style = border_style, .color = color };
            return .{ .top = side, .right = side, .bottom = side, .left = side };
        }
    };
    var table = testTable(.{ .is_collapsed = true });
    defer table.deinit(gpa);
    table.node = 0;
    table.border = sides.all(5, .solid, yellow);
    try table.addColumn(gpa, .{ .border = sides.all(3, .solid, black) }, 1, false);
    try table.addColumn(gpa, .{}, 2, false);
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    for (0..5) |r| {
        try table.startRow(gpa, .{});
        for (0..3) |c| {
            const border = if (r == 1 and c == 1)
                sides.all(5, .dashed, blue)
            else if (r == 1 and c == 2)
                sides.all(5, .solid, green)
            else
                sides.all(1, .solid, red);
            _ = try table.addCell(gpa, .{ .border = border });
        }
    }
    try table.finish(gpa);
    try table.collapse(gpa);
    // The table's border wins at every outer edge, over the column's.
    try testing.expectEqual(yellow, table.edgeDown(0, 0).side.color);
    try testing.expectEqual(yellow, table.edgeAcross(0, 1).side.color);
    try testing.expectEqual(yellow, table.edgeDown(4, 3).side.color);
    // The column's border wins over the cells' between columns 1 and 2.
    try testing.expectEqual(black, table.edgeDown(0, 1).side.color);
    try testing.expectEqual(3, table.edgeDown(0, 1).side.width);
    // Cell 5's dashed border wins on its left over the column's, and on
    // top and bottom over the red ones.
    try testing.expectEqual(blue, table.edgeDown(1, 1).side.color);
    try testing.expectEqual(blue, table.edgeAcross(1, 1).side.color);
    try testing.expectEqual(blue, table.edgeAcross(2, 1).side.color);
    // Between cells 5 and 6, solid wins over dashed of one width.
    try testing.expectEqual(green, table.edgeDown(1, 2).side.color);
    try testing.expectEqual(style.BorderStyle.solid, table.edgeDown(1, 2).side.style);
    try testing.expectEqual(red, table.edgeAcross(3, 2).side.color);
    // The 5 pixels of the table's edges split 2 inside the table and 3
    // inside the cell at the left and the top, and the other way at the
    // right and the bottom.
    try testing.expectEqual(2, table.used.left);
    try testing.expectEqual(3, table.used.right);
    try testing.expectEqual(2, table.used.top);
    try testing.expectEqual(3, table.used.bottom);
    const cell5 = table.cells.items[table.cellAt(1, 1)];
    try testing.expectEqual(geometry.Edges{ .top = 3, .right = 2, .bottom = 2, .left = 3 }, cell5.used);
    const cell1 = table.cells.items[table.cellAt(0, 0)];
    try testing.expectEqual(geometry.Edges{ .top = 3, .right = 1, .bottom = 0, .left = 3 }, cell1.used);
}

test "hidden wins over every border, and none loses to every one (§17.6.2.1, rules 1 and 2)" {
    const hidden: Side = .{ .width = 1, .style = .hidden };
    const wide: Side = .{ .width = 9, .style = .double };
    const plain: Side = .{ .width = 1, .style = .solid };
    const nothing: Side = .{ .width = 4, .style = .none };
    try testing.expect(beats(hidden, .table, wide, .cell));
    try testing.expect(!beats(wide, .cell, hidden, .table));
    try testing.expect(beats(plain, .table, nothing, .cell));
    try testing.expect(!beats(nothing, .cell, plain, .table));
    // Of one width and style, a cell's wins over a row's, and of one kind,
    // the one before wins.
    try testing.expect(beats(plain, .cell, plain, .row));
    try testing.expect(!beats(plain, .cell, plain, .cell));
    var chosen: Chosen = .{};
    chosen.offer(wide, .cell);
    chosen.offer(hidden, .table);
    try testing.expect(!chosen.result().isShown());
}

test "a cell keeps its slots where another overlaps it, and no border runs through it (CSS 2.2 §17.5, §17.6.2)" {
    const gpa = testing.allocator;
    var table = testTable(.{ .is_collapsed = true });
    defer table.deinit(gpa);
    const side: Side = .{ .width = 4, .style = .solid };
    const line: Border = .{ .top = side, .right = side, .bottom = side, .left = side };
    try table.startGroup(gpa, .{ .node = none, .first = 0 });
    // The second cell spans the three rows, the one cell of the second row
    // goes over it, and the cells of the third row stand around it.
    try table.startRow(gpa, .{ .border = line });
    _ = try table.addCell(gpa, .{});
    _ = try table.addCell(gpa, .{ .rows = 3 });
    try table.startRow(gpa, .{ .border = line });
    _ = try table.addCell(gpa, .{ .columns = 2 });
    try table.startRow(gpa, .{ .border = line });
    _ = try table.addCell(gpa, .{});
    const last = try table.addCell(gpa, .{});
    try testing.expectEqual(2, table.cells.items[last].column);
    try table.finish(gpa);
    try table.collapse(gpa);
    try testing.expect(table.edgeAcross(1, 0).isShown());
    try testing.expect(!table.edgeAcross(1, 1).isShown());
    try testing.expect(!table.edgeDown(1, 1).isShown());
}

test "a collapsed border splits on a device pixel, the odd one after the line" {
    const edge: Edge = .{ .side = .{ .width = 3, .style = .solid } };
    try testing.expectEqual(1, halfBefore(edge, 1));
    try testing.expectEqual(2, halfAfter(edge, 1));
    try testing.expectEqual(1.5, halfBefore(edge, 2));
    try testing.expectEqual(1.5, halfAfter(edge, 2));
}

const Harness = @import("../testing.zig").Harness;
const hit = @import("../hit.zig");
const Ui = @import("../Ui.zig");
const scene = @import("../scene.zig");

fn fixedBox(ui: *Ui, id: Tape.Id, w: f32, h: f32) void {
    ui.close(ui.open(.{ .id = id, .width = .{ .fixed = w }, .height = .{ .fixed = h } }));
}

fn expectRect(driver: *const Harness.Driver, id: Tape.Id, expected: geometry.Rect) !void {
    const found = try driver.find(.{ .id = id });
    try testing.expectEqual(expected, found.rect);
}

const Grid = struct {
    pub const Props = struct {};

    pub fn render(_: *Grid, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{ .id = .named("table"), .display = .table, .border_spacing = .all(4), .padding = .all(2), .border = .{ .widths = .all(1) } });
        defer ui.close(table);
        inline for (.{ "a", "b" }, .{ 20, 30 }) |name, h| {
            const row = ui.open(.{ .id = .named(name), .display = .table_row });
            defer ui.close(row);
            {
                const cell = ui.open(.{ .id = .named(name ++ "1"), .display = .table_cell, .padding = .all(1) });
                defer ui.close(cell);
                fixedBox(ui, .named(name ++ "x"), 40, h);
            }
            {
                const cell = ui.open(.{ .id = .named(name ++ "2"), .display = .table_cell });
                defer ui.close(cell);
                fixedBox(ui, .named(name ++ "y"), if (h == 20) 10 else 60, 10);
            }
        }
    }
};

test "a table puts its cells in columns and rows, border-spacing apart (CSS 2.2 §17.5, §17.6.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Grid, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    // The columns are 42 and 60 wide at their largest, 4 apart and 4 in
    // from the table's padding, which its border and padding hold in.
    try expectRect(driver, .named("table"), .{ .w = 3 + 4 + 42 + 4 + 60 + 4 + 3, .h = 3 + 4 + 22 + 4 + 32 + 4 + 3 });
    try expectRect(driver, .named("a1"), .{ .x = 7, .y = 7, .w = 42, .h = 22 });
    try expectRect(driver, .named("a2"), .{ .x = 53, .y = 7, .w = 60, .h = 22 });
    try expectRect(driver, .named("b1"), .{ .x = 7, .y = 33, .w = 42, .h = 32 });
    // A row spans the columns, not the spacing around them.
    try expectRect(driver, .named("a"), .{ .x = 7, .y = 7, .w = 106, .h = 22 });
    // A cell's content sits on the cell's baseline, which is the bottom
    // of its first box here, so the short box drops to the tall one's.
    try expectRect(driver, .named("ax"), .{ .x = 8, .y = 8, .w = 40, .h = 20 });
    try expectRect(driver, .named("ay"), .{ .x = 53, .y = 18, .w = 10, .h = 10 });
}

const Stray = struct {
    pub const Props = struct {};

    pub fn render(_: *Stray, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        {
            // Cells with no row, then a row with no group, then a box that
            // is no cell: CSS makes a row around the first two cells, a
            // group around everything, and a cell around the box.
            const table = ui.open(.{ .id = .named("table"), .display = .table });
            defer ui.close(table);
            inline for (.{ "c1", "c2" }) |name| {
                const cell = ui.open(.{ .id = .named(name), .display = .table_cell });
                defer ui.close(cell);
                fixedBox(ui, .named(name ++ "x"), 30, 10);
            }
            const row = ui.open(.{ .id = .named("row"), .display = .table_row });
            defer ui.close(row);
            fixedBox(ui, .named("loose"), 50, 15);
        }
        // A block that holds only rows holds a table CSS makes.
        const host = ui.open(.{ .id = .named("host"), .display = .block, .padding = .all(5), .width = .{ .fixed = 200 } });
        defer ui.close(host);
        inline for (.{ "r1", "r2" }, .{ 10, 70 }) |name, w| {
            const row = ui.open(.{ .display = .table_row });
            defer ui.close(row);
            const cell = ui.open(.{ .id = .named(name), .display = .table_cell });
            defer ui.close(cell);
            fixedBox(ui, .named(name ++ "x"), w, 10);
        }
    }
};

test "CSS makes the rows, groups, cells and table that stray parts lack (CSS 2.2 §17.2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Stray, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    // The box that is no cell takes the first column of the second row,
    // which grows to hold it.
    try expectRect(driver, .named("loose"), .{ .y = 10, .w = 50, .h = 15 });
    try expectRect(driver, .named("c1"), .{ .w = 50, .h = 10 });
    try expectRect(driver, .named("c2"), .{ .x = 50, .w = 30, .h = 10 });
    try expectRect(driver, .named("row"), .{ .y = 10, .w = 80, .h = 15 });
    try expectRect(driver, .named("table"), .{ .w = 80, .h = 25 });
    // The table in the host shrinks to fit its widest row, at the start
    // of the host's content box, which keeps its own width.
    try expectRect(driver, .named("host"), .{ .y = 25, .w = 200, .h = 30 });
    try expectRect(driver, .named("r1"), .{ .x = 5, .y = 30, .w = 70, .h = 10 });
    try expectRect(driver, .named("r2"), .{ .x = 5, .y = 40, .w = 70, .h = 10 });
}

const TextCells = struct {
    pub const Props = struct {};

    pub fn render(_: *TextCells, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table });
        defer ui.close(table);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        inline for (.{ "one", "two" }) |name| {
            const cell = ui.openParagraph(.{ .id = .named(name), .display = .table_cell, .width = .{ .fixed = 40 } }, .{});
            defer ui.closeParagraph(cell);
            ui.write(name, .{});
        }
    }
};

const WordyCells = struct {
    pub const Props = struct {};

    pub fn render(_: *WordyCells, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .display = .block });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table });
        defer ui.close(table);
        for (0..2) |i| {
            const row = ui.open(.{ .display = .table_row });
            defer ui.close(row);
            const cell = ui.openParagraph(.{ .id = .index(i), .display = .table_cell }, .{});
            defer ui.closeParagraph(cell);
            ui.write("Filler Text", .{});
        }
        const line = ui.openParagraph(.{ .id = .named("line") }, .{});
        defer ui.closeParagraph(line);
        ui.write("Filler Text", .{});
    }
};

test "a table is as wide as the one line of a cell that is a paragraph (CSS 2.2 §17.5.2.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(WordyCells, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const cell = (try driver.find(.{ .id = .index(1) })).rect;
    const line = (try driver.find(.{ .id = .named("line") })).rect;
    try testing.expectEqual(line.h, cell.h);
}

test "a cell that is a paragraph takes a column of its own (css-tables-3 §2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(TextCells, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const one = (try driver.find(.{ .id = .named("one") })).rect;
    const two = (try driver.find(.{ .id = .named("two") })).rect;
    try testing.expectEqual(one.x + one.w, two.x);
    try testing.expectEqual(one.y, two.y);
}

/// A collapsing table whose second row has a border of `width` over its one
/// cell, a paragraph.
const TextUnderLine = struct {
    pub const Props = struct { width: f32 };

    pub fn render(_: *TextUnderLine, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table, .border_collapse = .collapse });
        defer ui.close(table);
        for ([_]f32{ 0, props.width }) |width| {
            const row = ui.open(.{ .display = .table_row, .border = .{ .widths = .{ .top = width }, .color = .rgb(0xff0000) } });
            defer ui.close(row);
            const cell = ui.openParagraph(.{ .id = .index(@intFromBool(width != 0)), .display = .table_cell, .padding = .all(3) }, .{});
            defer ui.closeParagraph(cell);
            ui.write("one", .{});
        }
    }
};

test "the text of a cell stands under the half of a collapsed border that lies in the cell (CSS 2.2 §17.6.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(TextUnderLine, .{ .width = 8 }, .{ .size = .{ .w = 300, .h = 200 } });
    const cell = try driver.find(.{ .id = .index(1) });
    const nodes = driver.window.core.views.items(.tape)[0].nodes;
    const n = std.mem.findScalar(Tape.Key, nodes.items(.key), cell.key).?;
    // Each layout starts from the padding that the body declared.
    for (0..3) |_| {
        try testing.expectEqual(3 + 4, nodes.items(.layout)[n].padding.top);
        driver.window.invalidate();
        try driver.window.frame();
    }
}

/// A table 200 pixels wide with a caption of words over and one under a
/// cell of a fixed size.
const TextCaptions = struct {
    pub const Props = struct { cell_width: f32 = 200 };

    pub fn render(_: *TextCaptions, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .display = .block });
        defer ui.close(root);
        const table = ui.open(.{ .id = .named("table"), .display = .table });
        defer ui.close(table);
        inline for (.{ .{ "over", style.CaptionSide.top }, .{ "under", style.CaptionSide.bottom } }) |caption| {
            const name, const side = caption;
            const words = ui.openParagraph(.{ .id = .named(name), .display = .table_caption, .caption_side = side, .padding = .all(3) }, .{});
            defer ui.closeParagraph(words);
            ui.write(name, .{});
        }
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        ui.close(ui.open(.{ .id = .named("cell"), .display = .table_cell, .width = .{ .fixed = props.cell_width }, .height = .{ .fixed = 50 } }));
    }
};

test "a caption that is a paragraph goes over the table box or under it, as wide as it (CSS 2.2 §17.4)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(TextCaptions, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const over = (try driver.find(.{ .id = .named("over") })).rect;
    const cell = (try driver.find(.{ .id = .named("cell") })).rect;
    const under = (try driver.find(.{ .id = .named("under") })).rect;
    try testing.expectEqual(0, over.y);
    try testing.expect(over.h > 6);
    try testing.expectEqual(200, over.w);
    try testing.expectEqual(over.h, cell.y);
    try testing.expectEqual(cell.y + cell.h, under.y);
    try testing.expectEqual(200, under.w);
}

test "a table is no narrower than the longest word of its captions (css-tables-3 §computing-the-table-width)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const wide = try harness.openWindow(TextCaptions, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const line = (try wide.find(.{ .id = .named("under") })).rect.h;
    const driver = try harness.openWindow(TextCaptions, .{ .cell_width = 10 }, .{ .size = .{ .w = 300, .h = 200 } });
    const over = (try driver.find(.{ .id = .named("over") })).rect;
    const under = (try driver.find(.{ .id = .named("under") })).rect;
    const cell = (try driver.find(.{ .id = .named("cell") })).rect;
    try testing.expect(under.w > 20 and under.w < 200);
    try testing.expectEqual(under.w, over.w);
    try testing.expectEqual(under.w, cell.w);
    try testing.expectEqual(line, under.h);
}

const Spans = struct {
    pub const Props = struct {
        layout: style.TableLayout = .auto,
        collapse: style.BorderCollapse = .separate,
    };

    pub fn render(_: *Spans, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{
            .id = .named("table"),
            .display = .table,
            .table_layout = props.layout,
            .border_collapse = props.collapse,
            .width = if (props.layout == .fixed) .{ .fixed = 200 } else .auto,
            .border = .{ .widths = .all(3), .color = .rgb(0x000000) },
        });
        defer ui.close(table);
        {
            const caption = ui.open(.{ .id = .named("under"), .display = .table_caption, .caption_side = .bottom });
            defer ui.close(caption);
            fixedBox(ui, .none, 10, 8);
        }
        {
            const caption = ui.open(.{ .id = .named("over"), .display = .table_caption });
            defer ui.close(caption);
            fixedBox(ui, .none, 10, 6);
        }
        {
            const row = ui.open(.{ .display = .table_row });
            defer ui.close(row);
            {
                const cell = ui.open(.{ .id = .named("tall"), .display = .table_cell, .row_span = 2, .vertical_align = .middle, .border = .{ .widths = .all(1) } });
                defer ui.close(cell);
                fixedBox(ui, .named("tallx"), 20, 10);
            }
            inline for (.{ "p", "q" }) |name| {
                const cell = ui.open(.{ .id = .named(name), .display = .table_cell, .border = .{ .widths = .all(1) } });
                defer ui.close(cell);
                fixedBox(ui, .none, 30, 20);
            }
        }
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        const wide = ui.open(.{ .id = .named("wide"), .display = .table_cell, .column_span = 2, .vertical_align = .bottom, .border = .{ .widths = .all(1) } });
        defer ui.close(wide);
        fixedBox(ui, .named("widex"), 100, 30);
    }
};

test "a cell spans the columns and rows it says, captions go outside the table box, and cells align their content (§17.4, §17.5.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Spans, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    // The wide cell's 102 goes to its two columns by their 32 each.
    try expectRect(driver, .named("p"), .{ .x = 25, .y = 9, .w = 51, .h = 22 });
    try expectRect(driver, .named("q"), .{ .x = 76, .y = 9, .w = 51, .h = 22 });
    try expectRect(driver, .named("wide"), .{ .x = 25, .y = 31, .w = 102, .h = 32 });
    try expectRect(driver, .named("widex"), .{ .x = 26, .y = 32, .w = 100, .h = 30 });
    try expectRect(driver, .named("tall"), .{ .x = 3, .y = 9, .w = 22, .h = 54 });
    try expectRect(driver, .named("tallx"), .{ .x = 4, .y = 31, .w = 20, .h = 10 });
    // The table box lies between its captions, which are as wide as it.
    try expectRect(driver, .named("over"), .{ .w = 130, .h = 6 });
    try expectRect(driver, .named("table"), .{ .y = 6, .w = 130, .h = 60 });
    try expectRect(driver, .named("under"), .{ .y = 66, .w = 130, .h = 8 });
}

const Aligned = struct {
    pub const Props = struct {};

    pub fn render(_: *Aligned, ui: *Ui, _: Props) !void {
        const table = ui.open(.{ .display = .table });
        defer ui.close(table);
        const row = ui.open(.{ .display = .table_row, .height = .{ .fixed = 60 } });
        defer ui.close(row);
        inline for (.{ "normal", "center", "end" }, .{ .stretch, .center_auto, .flow_end_auto }) |name, alignment| {
            const cell = ui.open(.{ .display = .table_cell, .vertical_align = .top, .align_content = alignment });
            defer ui.close(cell);
            fixedBox(ui, .named(name), 20, 10);
        }
        const cell = ui.open(.{ .display = .table_cell, .height = .{ .fixed = 40 }, .vertical_align = .middle });
        defer ui.close(cell);
        fixedBox(ui, .named("declared"), 20, 10);
    }
};

test "the align-content of a cell wins over its vertical-align, and a height the cell declares leaves its content room (css-align-3 5.1.1, CSS 2.2 17.5.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Aligned, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    try expectRect(driver, .named("normal"), .{ .w = 20, .h = 10 });
    try expectRect(driver, .named("center"), .{ .x = 20, .y = 25, .w = 20, .h = 10 });
    try expectRect(driver, .named("end"), .{ .x = 40, .y = 50, .w = 20, .h = 10 });
    try expectRect(driver, .named("declared"), .{ .x = 60, .y = 25, .w = 20, .h = 10 });
}

test "in the collapsing model a cell holds the half of each border after its line, and the table the half before (§17.6.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Spans, .{ .collapse = .collapse }, .{ .size = .{ .w = 300, .h = 200 } });
    // The table's 3-pixel border wins at its edges: 1 inside the table and
    // 2 inside the cells at its left and top, and the other way at its
    // right and bottom. Between cells, the 1-pixel borders put nothing
    // before their line and 1 after it. So the columns are 22, 31 and 32
    // at their largest, and the wide cell's 102 widens the last two.
    try expectRect(driver, .named("table"), .{ .y = 6, .w = 127, .h = 1 + 22 + 32 + 2 });
    try expectRect(driver, .named("tall"), .{ .x = 1, .y = 7, .w = 22, .h = 54 });
    // 13 of the tall cell's 54 hold its content and borders, and the
    // content goes down half of the 41 left.
    try expectRect(driver, .named("tallx"), .{ .x = 3, .y = 30, .w = 20, .h = 10 });
    try expectRect(driver, .named("p"), .{ .x = 23, .y = 7, .w = 50, .h = 22 });
    try expectRect(driver, .named("widex"), .{ .x = 24, .y = 30, .w = 100, .h = 30 });
}

test "fixed layout takes the first row's widths and shares the rest equally (§17.5.2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Spans, .{ .layout = .fixed }, .{ .size = .{ .w = 300, .h = 200 } });
    // No cell of the first row declares a width, so the three columns
    // share the 194 inside the table's border, whatever the cells hold.
    const p = (try driver.find(.{ .id = .named("p") })).rect;
    try testing.expectApproxEqAbs(64.67, p.w, 1);
    try expectRect(driver, .named("table"), .{ .y = 6, .w = 200, .h = 60 });
}

test "a warm frame of a table allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var harness: Harness = .init(failing.allocator(), testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Spans, .{ .collapse = .collapse }, .{ .size = .{ .w = 300, .h = 200 } });
    driver.window.invalidate();
    try driver.window.frame();
    driver.window.invalidate();
    try driver.window.frame();
    const before = failing;
    driver.window.invalidate();
    try driver.window.frame();
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

const Collapsed = struct {
    pub const Props = struct {};

    pub fn render(_: *Collapsed, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{
            .display = .table,
            .border_collapse = .collapse,
            .background = .rgb(0xffffff),
            .border = .{ .widths = .all(2), .color = .rgb(0x0000ff) },
        });
        defer ui.close(table);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        for (0..2) |i| {
            const cell = ui.open(.{ .id = .index(i), .display = .table_cell, .background = .rgb(0xffff00), .border = .{ .widths = .all(1), .color = .rgb(0xff0000) } });
            defer ui.close(cell);
            fixedBox(ui, .none, 20, 10);
        }
    }
};

test "a collapsing table paints each edge's border once, the wider over the narrower at a joint (§17.6.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Collapsed, .{}, .{ .size = .{ .w = 100, .h = 50 } });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    const Expected = struct { rect: geometry.Rect, color: Color };
    const blue: Color = .rgb(0x0000ff);
    const red: Color = .rgb(0xff0000);
    const yellow: Color = .rgb(0xffff00);
    // The table's background with no border of its own, each cell's over
    // its border box, under the halves of its borders, and then the
    // borders: the 1-pixel red one between the cells first, under the
    // 2-pixel blue ones of the table's edges.
    const expected = [_]Expected{
        .{ .rect = .{ .w = 45, .h = 14 }, .color = .rgb(0xffffff) },
        .{ .rect = .{ .x = 1, .y = 1, .w = 21, .h = 12 }, .color = yellow },
        .{ .rect = .{ .x = 22, .y = 1, .w = 22, .h = 12 }, .color = yellow },
        .{ .rect = .{ .x = 22, .w = 1, .h = 14 }, .color = red },
        .{ .rect = .{ .w = 23, .h = 2 }, .color = blue },
        .{ .rect = .{ .x = 22, .w = 23, .h = 2 }, .color = blue },
        .{ .rect = .{ .y = 12, .w = 23, .h = 2 }, .color = blue },
        .{ .rect = .{ .x = 22, .y = 12, .w = 23, .h = 2 }, .color = blue },
        .{ .rect = .{ .w = 2, .h = 14 }, .color = blue },
        .{ .rect = .{ .x = 43, .w = 2, .h = 14 }, .color = blue },
    };
    try testing.expectEqual(expected.len, records.len);
    for (expected, records) |want, record| {
        try testing.expectEqual(want.rect, record.rect);
        try testing.expectEqual(want.color, record.color);
        try testing.expectEqual([4]u16{ 0, 0, 0, 0 }, record.b);
    }
}

test "at a joint of collapsed borders that tie, the border of the earlier cell is over the others (CSS 2.2 §17.6.2.1)" {
    const colors = [_]Color{ .rgb(0x0000ff), .rgb(0xff0000), .rgb(0xffff00), .rgb(0x008000) };
    const cell = struct {
        fn of(color: Color) Node {
            return .{ .box = .{ .display = .table_cell, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .border = .{ .widths = .all(4), .color = color } } };
        }
    };
    const Cells = Boxes(&.{.{ .box = .{ .display = .table, .border_collapse = .collapse }, .inside = &.{
        .{ .box = .{ .display = .table_row }, .inside = &.{ cell.of(.rgb(0x0000ff)), cell.of(.rgb(0xff0000)) } },
        .{ .box = .{ .display = .table_row }, .inside = &.{ cell.of(.rgb(0xffff00)), cell.of(.rgb(0x008000)) } },
    } }});
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Cells, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    // Each cell is 10 pixels wide and high with half of each border, 4 pixels
    // wide, so the joints stand 10 pixels apart.
    const expected = [3][3]usize{ .{ 0, 0, 1 }, .{ 0, 0, 1 }, .{ 2, 2, 3 } };
    for (expected, 0..) |line, y| {
        for (line, 0..) |over, x| {
            const at: geometry.Point = .{ .x = 2 + 10 * @as(f32, @floatFromInt(x)), .y = 2 + 10 * @as(f32, @floatFromInt(y)) };
            var top: ?Color = null;
            for (records) |record| {
                const beside: geometry.Point = .{ .x = at.x - record.rect.x, .y = at.y - record.rect.y };
                if (beside.x >= 0 and beside.x < record.rect.w and beside.y >= 0 and beside.y < record.rect.h) top = record.color;
            }
            errdefer std.debug.print("at joint {d}, {d}\n", .{ x, y });
            try testing.expectEqual(colors[over], top.?);
        }
    }
}

test "a height of its own content is no limit to a table (css-sizing-3 §3.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const Tables = Boxes(&.{.{ .box = .{ .id = .named("table"), .display = .table, .classes = &.{.named("table")} }, .inside = &.{
        .{ .box = .{ .display = .table_row }, .inside = &.{.{ .box = .{ .display = .table_cell }, .inside = &.{comptime blockOf("content", 20, 10)} }} },
    } }});
    const driver = try harness.openWindow(Tables, .{}, .{ .size = .{ .w = 100, .h = 100 }, .sheet = ".table { height: 50px; max-height: min-content }" });
    try testing.expectEqual(50, (try driver.find(.{ .id = .named("table") })).rect.h);
}

test "a child as high as a percent past its cell overflows the cell, whose row does not grow (css-tables-3 §computing-the-table-height)" {
    const child: Node = comptime .{ .box = .{ .id = .named("child"), .display = .block, .width = .{ .fixed = 10 }, .height = .{ .percent = 2 } } };
    const Cells = Boxes(&.{.{ .box = .{ .display = .table }, .inside = &.{
        .{ .box = .{ .display = .table_row }, .inside = &.{.{ .box = .{ .id = .named("cell"), .display = .table_cell, .height = .{ .fixed = 40 } }, .inside = &.{child} }} },
    } }});
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Cells, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    try testing.expectEqual(40, (try driver.find(.{ .id = .named("cell") })).rect.h);
    try testing.expectEqual(80, (try driver.find(.{ .id = .named("child") })).rect.h);
}

const Shares = struct {
    pub const Props = struct {};

    pub fn render(_: *Shares, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table, .height = .{ .fixed = 60 } });
        defer ui.close(table);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        const half: style.Box = .{ .width = .{ .fixed = 10 }, .height = .{ .percent = 0.5 } };
        inline for (.{ .top, .middle, .bottom }, 0..) |vertical_align, i| {
            const cell: style.Box = .{ .display = .table_cell, .vertical_align = vertical_align };
            {
                const blocks = ui.open(cell);
                defer ui.close(blocks);
                var block = half;
                block.id = .index(2 * i);
                block.display = .block;
                ui.close(ui.open(block));
            }
            const lines = ui.openParagraph(cell, .{});
            defer ui.closeParagraph(lines);
            var inline_block = half;
            inline_block.id = .index(2 * i + 1);
            inline_block.display = .inline_block;
            inline_block.classes = comptime &.{.fromName("half")};
            ui.close(ui.open(inline_block));
        }
    }
};

test "a block and an inline block take their part of the height that the rows give a cell, which then aligns them (css-tables-3 §computing-the-table-height, CSS 2.2 §17.5.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Shares, .{}, .{ .size = .{ .w = 100, .h = 100 }, .sheet = ".half { vertical-align: top }" });
    // A second layout measures the columns by the same widths.
    for ([_]f32{ 100, 90 }) |width| {
        try driver.act(&.{.{ .resize = .{ .size = .{ .w = width, .h = 100 }, .scale = 1 } }});
        for ([_]f32{ 0, 0, 15, 15, 30, 30 }, 0..) |y, i| {
            try expectRect(driver, .index(i), .{ .x = @floatFromInt(10 * i), .y = y, .w = 10, .h = 30 });
        }
    }
}

/// A box that a test declares as a value, and the boxes inside it.
const Node = struct {
    box: style.Box,
    visibility: ?style.Visibility = null,
    inside: []const Node = &.{},
};

/// A view that declares `nodes` in a block container.
fn Boxes(comptime nodes: []const Node) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
            defer ui.close(root);
            try declare(ui, nodes);
        }

        fn declare(ui: *Ui, comptime all: []const Node) !void {
            inline for (all) |node| {
                const opened = ui.open(node.box);
                defer ui.close(opened);
                if (node.visibility) |own| ui.styleVisibility(own);
                try declare(ui, node.inside);
            }
        }
    };
}

/// A table of one row that holds `cells`.
fn rowOf(comptime table: style.Box, comptime cells: []const Node) Node {
    return .{ .box = table, .inside = &.{.{ .box = .{ .display = .table_row }, .inside = cells }} };
}

test "a cell's own size counts its half of each collapsed border, and the table has no padding (CSS 2.2 §17.6.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Boxes(&.{rowOf(
        .{ .id = .named("table"), .display = .table, .border_collapse = .collapse, .padding = .all(7), .border = .{ .widths = .all(4) } },
        &.{.{
            .box = .{ .id = .named("cell"), .display = .table_cell, .box_sizing = .content_box, .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 }, .padding = .all(3), .border = .{ .widths = .all(10) } },
            .inside = &.{.{ .box = .{ .id = .named("inside"), .width = .{ .fixed = 5 }, .height = .{ .fixed = 5 } } }},
        }},
    )}), .{}, .{ .size = .{ .w = 200, .h = 100 } });
    // A second layout finds what the elements declared.
    for ([_]f32{ 200, 150 }) |width| {
        try driver.window.resize(.{ .w = width, .h = 100 }, 1);
        try driver.window.frame();
        try expectRect(driver, .named("table"), .{ .w = 5 + 5 + 3 + 50 + 3 + 5 + 5, .h = 5 + 5 + 3 + 20 + 3 + 5 + 5 });
        try expectRect(driver, .named("cell"), .{ .x = 5, .y = 5, .w = 5 + 3 + 50 + 3 + 5, .h = 5 + 3 + 20 + 3 + 5 });
        try expectRect(driver, .named("inside"), .{ .x = 13, .y = 13, .w = 5, .h = 5 });
    }
}

test "a percentage of a content box in fixed layout has the cell's border and padding beside it (CSS 2.2 §17.5.2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const side: style.Box = comptime .{ .display = .table_cell, .padding = .symmetric(25, 0) };
    const middle: style.Box = comptime .{ .id = .named("middle"), .display = .table_cell, .padding = .symmetric(25, 0), .box_sizing = .content_box, .width = .{ .percent = 0.25 } };
    const driver = try harness.openWindow(Boxes(&.{rowOf(
        .{ .display = .table, .table_layout = .fixed, .width = .{ .fixed = 200 } },
        &.{ .{ .box = side }, .{ .box = middle }, .{ .box = side } },
    )}), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try expectRect(driver, .named("middle"), .{ .x = 50, .w = 100, .h = 0 });
}

test "the lines between columns that a collapsed border runs along stand on whole device pixels, and the table keeps its width" {
    const gpa = testing.allocator;
    // Each case is the border right of the middle cell, and the columns.
    for ([_]struct { f32, [3][2]f32 }{
        .{ 0, .{ .{ 0, 12.5 }, .{ 12.5, 75.75 }, .{ 88.25, 12.5 } } },
        .{ 1, .{ .{ 0, 12.5 }, .{ 12.5, 75.5 }, .{ 88, 12.75 } } },
    }) |case| {
        const width, const expected = case;
        var table = testTable(.{ .layout = .fixed, .is_collapsed = true });
        defer table.deinit(gpa);
        try table.startGroup(gpa, .{ .node = none, .first = 0 });
        try table.startRow(gpa, .{});
        _ = try table.addCell(gpa, .{});
        _ = try table.addCell(gpa, .{ .width = .{ .fixed = 75.75 }, .border = .{ .right = .{ .width = width, .style = .solid } } });
        _ = try table.addCell(gpa, .{});
        try table.finish(gpa);
        try table.collapse(gpa);
        table.measure();
        table.sizeColumns(100.75);
        for (expected, table.columns.items) |sizes, column| try testing.expectEqual(sizes, .{ column.offset, column.size });
    }
}

test "a table is no narrower than its columns and its caption, whatever it declares (CSS 2.2 §17.5.2, css-tables-3 §3.8.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const cell: Node = comptime .{ .box = .{ .id = .named("cell"), .display = .table_cell, .width = .{ .fixed = 60 }, .height = .{ .fixed = 10 } } };
    const filled: Node = comptime .{ .box = .{ .display = .table_cell }, .inside = &.{.{ .box = .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 10 } } }} };
    const fixed: style.Box = comptime .{ .id = .named("fixed"), .display = .table, .table_layout = .fixed, .width = .{ .fixed = 30 } };
    const driver = try harness.openWindow(Boxes(&.{
        rowOf(fixed, &.{cell}),
        .{ .box = .{ .id = .named("around"), .display = .block, .width = .min_content }, .inside = &.{rowOf(.{ .display = .table, .width = .{ .fixed = 30 } }, &.{filled})} },
        .{ .box = .{ .id = .named("under"), .display = .table }, .inside = &.{
            .{ .box = .{ .display = .table_caption, .width = .{ .fixed = 70 }, .height = .{ .fixed = 10 }, .margin = .{ .left = .{ .fixed = 5 } } } },
            .{ .box = .{ .display = .table_row }, .inside = &.{.{ .box = .{ .id = .named("narrow"), .display = .table_cell, .height = .{ .fixed = 10 } } }} },
        } },
    }), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try expectRect(driver, .named("fixed"), .{ .w = 60, .h = 10 });
    try expectRect(driver, .named("around"), .{ .y = 10, .w = 60, .h = 10 });
    try expectRect(driver, .named("under"), .{ .y = 30, .w = 75, .h = 10 });
    try expectRect(driver, .named("narrow"), .{ .y = 30, .w = 75, .h = 10 });
}

test "a table that floats or is out of flow is no narrower than its columns (CSS 2.2 §17.5.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const filled: Node = comptime .{ .box = .{ .display = .table_cell }, .inside = &.{.{ .box = .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 10 } } }} };
    const driver = try harness.openWindow(Boxes(&.{.{ .box = .{ .display = .block, .width = .{ .fixed = 200 }, .height = .{ .fixed = 50 } }, .inside = &.{
        rowOf(.{ .id = .named("floated"), .display = .table, .float = .left, .width = .{ .fixed = 30 } }, &.{filled}),
        .{ .box = .{ .id = .named("after"), .float = .left, .width = .{ .fixed = 5 }, .height = .{ .fixed = 5 } } },
        rowOf(.{ .id = .named("placed"), .display = .table, .position = .absolute, .inset = &.{ .top = .{ .fixed = 20 }, .left = .{ .fixed = 0 } }, .width = .{ .fixed = 30 } }, &.{filled}),
    } }}), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try expectRect(driver, .named("floated"), .{ .w = 60, .h = 10 });
    try expectRect(driver, .named("after"), .{ .x = 60, .w = 5, .h = 5 });
    try expectRect(driver, .named("placed"), .{ .y = 20, .w = 60, .h = 10 });
}

test "a part of a table that floats is a block in the cell that the table makes around it (css-display-3 §2.7, CSS 2.2 §17.2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const cell: Node = comptime .{ .box = .{ .display = .table_cell, .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 } } };
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = .{ .id = .named("table"), .display = .table, .width = .{ .fixed = 200 } }, .inside = &.{
            rowOf(.{ .id = .named("row"), .display = .table_row, .float = .right }, &.{ cell, cell }),
        } },
        rowOf(.{ .display = .table, .width = .{ .fixed = 200 } }, &.{
            .{ .box = .{ .id = .named("cell"), .display = .table_cell, .float = .right, .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 } } },
        }),
    }), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try expectRect(driver, .named("table"), .{ .w = 200, .h = 10 });
    try expectRect(driver, .named("row"), .{ .x = 140, .w = 60, .h = 10 });
    try expectRect(driver, .named("cell"), .{ .x = 180, .y = 10, .w = 20, .h = 10 });
}

test "a table out of flow takes no more room than its containing block has, wherever its insets put it (css-tables-3 §abspos)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const floated: Node = comptime .{ .box = .{ .display = .block, .float = .left, .width = .{ .fixed = 40 }, .height = .{ .fixed = 10 } } };
    const filled: Node = comptime .{ .box = .{ .display = .table_cell }, .inside = &.{ floated, floated, floated } };
    const driver = try harness.openWindow(Boxes(&.{.{ .box = .{ .display = .block, .position = .relative, .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .margin = .{ .left = .{ .fixed = 80 } } }, .inside = &.{
        rowOf(.{ .id = .named("table"), .display = .table, .position = .absolute, .inset = &.{ .top = .{ .fixed = 0 }, .left = .{ .fixed = -80 } } }, &.{filled}),
    } }}), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    // Its three floats take 120, and it has 180 before the right edge of the
    // containing block.
    try expectRect(driver, .named("table"), .{ .w = 100, .h = 20 });
}

test "a table out of flow gets the row and the cell that its content lacks (CSS 2.2 §17.2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Boxes(&.{.{ .box = .{ .display = .block, .position = .relative, .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 } }, .inside = &.{.{
        .box = .{ .id = .named("table"), .display = .table, .position = .absolute, .inset = &.{ .right = .{ .fixed = 0 }, .top = .{ .fixed = 10 } } },
        .inside = &.{blockOf("content", 30, 20)},
    }} }}), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try expectRect(driver, .named("table"), .{ .x = 70, .y = 10, .w = 30, .h = 20 });
    try expectRect(driver, .named("content"), .{ .x = 70, .y = 10, .w = 30, .h = 20 });
}

test "a percent inset of a group of rows is of the height that its table declares (CSS 2.2 §9.3.2, §10.5)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const rows: []const Node = comptime &.{.{
        .box = .{ .display = .table_row_group, .position = .relative, .inset = &.{ .top = .{ .percent = 1 } } },
        .inside = &.{.{ .box = .{ .display = .table_row }, .inside = &.{.{ .box = .{ .display = .table_cell }, .inside = &.{blockOf("content", 20, 50)} }} }},
    }};
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = .{ .display = .table, .height = .{ .fixed = 10 } }, .inside = rows },
    }), .{}, .{ .size = .{ .w = 100, .h = 100 } });
    try expectRect(driver, .named("content"), .{ .y = 10, .w = 20, .h = 50 });
}

test "a percent width of a table counts as auto in a box that shrinks to fit it (css-sizing-3 §5.2.1), and a fixed layout fills the room" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const floating: style.Box = comptime .{ .display = .block, .float = .left };
    const cell: Node = comptime .{ .box = .{ .display = .table_cell }, .inside = &.{blockOf("content", 40, 10)} };
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = floating, .inside = &.{rowOf(.{ .id = .named("auto"), .display = .table, .width = .{ .percent = 0.5 } }, &.{ cell, cell })} },
        .{ .box = floating, .inside = &.{rowOf(.{ .id = .named("whole"), .display = .table, .width = .{ .percent = 1 } }, &.{ cell, cell })} },
        .{ .box = floating, .inside = &.{rowOf(.{ .id = .named("fixed"), .display = .table, .table_layout = .fixed, .width = .{ .percent = 1 } }, &.{ cell, cell })} },
    }), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    // Half of 80 is less than its two cells take.
    try testing.expectEqual(80, (try driver.find(.{ .id = .named("auto") })).rect.w);
    try testing.expectEqual(80, (try driver.find(.{ .id = .named("whole") })).rect.w);
    try testing.expectEqual(300, (try driver.find(.{ .id = .named("fixed") })).rect.w);
}

/// Two tables of a cell that holds "ab cd" in a block of a percent width, half
/// of the cell's in the second, and an empty cell beside it.
const PercentInCell = struct {
    pub const Props = struct {};

    pub fn render(_: *PercentInCell, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill });
        defer ui.close(root);
        inline for (.{ "whole", "half" }, .{ 1, 0.5 }) |name, share| {
            const table = ui.open(.{ .display = .table });
            defer ui.close(table);
            const row = ui.open(.{ .display = .table_row });
            defer ui.close(row);
            {
                const cell = ui.open(.{ .id = .named(name), .display = .table_cell });
                defer ui.close(cell);
                const block = ui.openParagraph(.{ .id = .named(name ++ " block"), .display = .block, .width = .{ .percent = share } }, .{});
                defer ui.closeParagraph(block);
                ui.write("ab cd", .{});
            }
            ui.close(ui.open(.{ .display = .table_cell, .width = .{ .fixed = 10 } }));
        }
    }
};

test "a block of a percent width counts in the width of its cell as an auto one does (css-sizing-3 §5.2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(PercentInCell, .{}, .{ .size = .{ .w = 300, .h = 100 } });
    const whole = (try driver.find(.{ .id = .named("whole") })).rect;
    const block = (try driver.find(.{ .id = .named("whole block") })).rect;
    try testing.expectEqual(whole.w, block.w);
    const half = (try driver.find(.{ .id = .named("half") })).rect;
    const narrow = (try driver.find(.{ .id = .named("half block") })).rect;
    try testing.expectEqual(whole.w, half.w);
    try testing.expectApproxEqAbs(whole.w / 2, narrow.w, 1);
    // Its text takes one line in the first and two in the second.
    try testing.expectEqual(whole.h * 2, half.h);
}

/// A table whose column and group of columns hold text, and one whose column
/// is a paragraph, beside an element that has `position`.
/// With `is_item` each column is an item of a flex container instead.
const TextInColumns = struct {
    pub const Props = struct { position: style.Position, is_item: bool };

    pub fn render(_: *TextInColumns, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        ui.close(ui.open(.{ .position = props.position }));
        for ([_]style.Display{ .table_column, .table_column_group }) |display| {
            for ([_]bool{ false, true }) |is_paragraph| {
                const table = ui.open(.{ .display = if (props.is_item) .flex else .table });
                defer ui.close(table);
                const column = if (is_paragraph) ui.openParagraph(.{ .display = display }, .{}) else ui.open(.{ .display = display });
                defer if (is_paragraph) ui.closeParagraph(column) else ui.close(column);
                const inner = if (is_paragraph) null else @as(?Tape.Node, ui.openParagraph(.{}, .{}));
                defer if (inner) |opened| ui.closeParagraph(opened);
                ui.write("text", .{});
            }
        }
    }
};

test "a column shows nothing of what it holds (css-tables-3 §2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    for ([_]style.Position{ .static, .relative }) |position| for ([_]bool{ false, true }) |is_item| {
        errdefer std.debug.print("{t}, {s}\n", .{ position, if (is_item) "an item" else "a column" });
        const driver = try harness.openWindow(TextInColumns, .{ .position = position, .is_item = is_item }, .{ .size = .{ .w = 300, .h = 100 } });
        const records = try driver.records(testing.allocator);
        defer testing.allocator.free(records);
        var glyphs: usize = 0;
        for (records) |record| glyphs += @intFromBool(record.kind == .glyph);
        try testing.expectEqual(if (is_item) 4 * "text".len else 0, glyphs);
    };
}

test "a table with no cell takes its border and padding, and no spacing (css-tables-3 §3.7)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const spacing: style.BorderSpacing = comptime .{ .horizontal = 9, .vertical = 9 };
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = .{ .id = .named("apart"), .display = .table, .border_spacing = spacing, .padding = .all(20) } },
        .{ .box = .{ .id = .named("joined"), .display = .table, .border_collapse = .collapse, .padding = .all(20), .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 } } },
    }), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try expectRect(driver, .named("apart"), .{ .w = 40, .h = 40 });
    try expectRect(driver, .named("joined"), .{ .y = 40, .w = 30, .h = 10 });
}

test "a column that no cell reaches and nothing gives a width takes no spacing (css-tables-3 §track-merging)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const spacing: style.BorderSpacing = comptime .{ .horizontal = 10, .vertical = 10 };
    const column: Node = comptime .{ .box = .{ .display = .table_column } };
    const wide: Node = comptime .{ .box = .{ .display = .table_column, .width = .{ .fixed = 30 } } };
    const half: Node = comptime .{ .box = .{ .display = .table_column, .width = .{ .percent = 0.5 } } };
    const group: Node = comptime .{ .box = .{ .display = .table_column_group } };
    const row: Node = comptime .{ .box = .{ .display = .table_row }, .inside = &.{.{ .box = .{ .display = .table_cell }, .inside = &.{.{ .box = .{ .display = .block, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 } } }} }} };
    const bordered: Node = comptime .{ .box = .{ .display = .table_column, .border = .{ .widths = .all(8), .color = .rgb(0xff0000) } } };
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = .{ .id = .named("columns"), .display = .table, .border_spacing = spacing }, .inside = &.{ column, column, column, row } },
        .{ .box = .{ .id = .named("groups"), .display = .table, .border_spacing = spacing }, .inside = &.{ group, group, row } },
        .{ .box = .{ .id = .named("wide"), .display = .table, .border_spacing = spacing }, .inside = &.{ column, wide, column, row } },
        .{ .box = .{ .id = .named("fixed"), .display = .table, .table_layout = .fixed, .width = .{ .fixed = 160 }, .border_spacing = spacing }, .inside = &.{ column, column, row } },
        .{ .box = .{ .id = .named("joined"), .display = .table, .border_collapse = .collapse }, .inside = &.{ column, bordered, row } },
        .{ .box = .{ .id = .named("share"), .display = .table, .border_spacing = spacing }, .inside = &.{ column, half, row } },
        .{ .box = .{ .id = .named("shared"), .display = .table, .width = .{ .fixed = 130 }, .border_spacing = spacing }, .inside = &.{ column, half, .{ .box = .{ .display = .table_row }, .inside = &.{.{ .box = .{ .id = .named("rest"), .display = .table_cell }, .inside = row.inside[0].inside }} } } },
    }), .{}, .{ .size = .{ .w = 300, .h = 300 } });
    try expectRect(driver, .named("columns"), .{ .w = 40, .h = 40 });
    try expectRect(driver, .named("groups"), .{ .y = 40, .w = 40, .h = 40 });
    try expectRect(driver, .named("wide"), .{ .y = 80, .w = 80, .h = 40 });
    try expectRect(driver, .named("fixed"), .{ .y = 120, .w = 160, .h = 40 });
    try expectRect(driver, .named("joined"), .{ .y = 160, .w = 20, .h = 20 });
    try expectRect(driver, .named("share"), .{ .y = 180, .w = 40, .h = 40 });
    try expectRect(driver, .named("shared"), .{ .y = 220, .w = 130, .h = 40 });
    try expectRect(driver, .named("rest"), .{ .x = 10, .y = 230, .w = 50, .h = 20 });
}

test "the limits of a cell and of a group of columns bound its column (css-tables-3 §computing-column-measures)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const group: Node = comptime .{ .box = .{ .display = .table_column_group, .min_width = .{ .fixed = 40 } } };
    const driver = try harness.openWindow(Boxes(&.{.{
        .box = .{ .display = .table },
        .inside = &.{ group, .{ .box = .{ .display = .table_row }, .inside = &.{
            .{ .box = .{ .id = .named("grouped"), .display = .table_cell } },
            .{ .box = .{ .id = .named("least"), .display = .table_cell, .min_width = .{ .fixed = 30 } } },
            .{ .box = .{ .id = .named("most"), .display = .table_cell, .width = .{ .fixed = 80 }, .max_width = .{ .fixed = 20 } } },
            .{ .box = .{ .id = .named("overflown"), .display = .table_cell, .max_width = .{ .fixed = 0 }, .padding = .all(3) }, .inside = &.{comptime blockOf("wide", 50, 10)} },
        } } },
    }}), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try expectRect(driver, .named("grouped"), .{ .w = 40, .h = 16 });
    try expectRect(driver, .named("least"), .{ .x = 40, .w = 30, .h = 16 });
    try expectRect(driver, .named("most"), .{ .x = 70, .w = 20, .h = 16 });
    try expectRect(driver, .named("overflown"), .{ .x = 90, .w = 6, .h = 16 });
}

const Snapped = struct {
    pub const Props = struct {};

    pub fn render(_: *Snapped, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table, .border_collapse = .collapse, .border = .{ .widths = .all(5.95), .color = .rgb(0xff0000) } });
        defer ui.close(table);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        const cell = ui.open(.{ .display = .table_cell, .border = .{ .widths = .all(5), .color = .rgb(0x008000) } });
        defer ui.close(cell);
        fixedBox(ui, .none, 20, 10);
    }
};

test "collapsed borders compare as whole device pixels, and of two of one width the cell's wins (§17.6.2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Snapped, .{}, .{ .size = .{ .w = 100, .h = 50 } });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(4, records.len);
    for (records) |record| try testing.expectEqual(Color.rgb(0x008000), record.color);
    try testing.expectEqual(geometry.Rect{ .w = 30, .h = 5 }, records[0].rect);
}

const Uneven = struct {
    pub const Props = struct {};

    pub fn render(_: *Uneven, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table, .border_collapse = .collapse });
        defer ui.close(table);
        for ([_]f32{ 0, 10 }) |width| {
            const row = ui.open(.{ .display = .table_row });
            defer ui.close(row);
            const cell = ui.open(.{ .display = .table_cell, .background = .rgb(0xffff00), .border = .{ .widths = .{ .left = width, .right = width } } });
            defer ui.close(cell);
            fixedBox(ui, .none, 20, 10);
        }
    }
};

test "a cell with no border at the side of a collapsing table leaves out what the borders of other rows take there" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Uneven, .{}, .{ .size = .{ .w = 100, .h = 50 } });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(geometry.Rect{ .x = 10, .w = 20, .h = 10 }, records[0].rect);
    try testing.expectEqual(geometry.Rect{ .x = 5, .y = 10, .w = 30, .h = 10 }, records[1].rect);
}

const Bounded = struct {
    pub const Props = struct {};

    pub fn render(_: *Bounded, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .display = .block });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table });
        defer ui.close(table);
        ui.close(ui.open(.{ .display = .table_column, .width = .{ .fixed = 80 }, .max_width = .{ .fixed = 50 } }));
        ui.close(ui.open(.{ .display = .table_column, .width = .{ .fixed = 10 }, .min_width = .{ .fixed = 40 } }));
        ui.close(ui.open(.{ .display = .table_column, .min_width = .{ .fixed = 30 } }));
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        for (0..3) |i| {
            const cell = ui.open(.{ .id = .index(i), .display = .table_cell });
            defer ui.close(cell);
            fixedBox(ui, .none, 5, 10);
        }
    }
};

test "a column's width keeps within the lengths of its limits (css-tables-3 §computing-column-measures)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Bounded, .{}, .{ .size = .{ .w = 300, .h = 50 } });
    for ([_]f32{ 50, 40, 30 }, 0..) |width, i| try testing.expectEqual(width, (try driver.find(.{ .id = .index(i) })).rect.w);
}

const NestedGroup = struct {
    pub const Props = struct {};

    pub fn render(_: *NestedGroup, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .display = .block });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table });
        defer ui.close(table);
        const outer = ui.open(.{ .display = .table_row_group });
        defer ui.close(outer);
        const inner = ui.open(.{ .display = .table_row_group });
        defer ui.close(inner);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        for (0..2) |i| {
            const cell = ui.open(.{ .id = .index(i), .display = .table_cell });
            defer ui.close(cell);
            fixedBox(ui, .none, 20, 10);
        }
    }
};

test "a row group inside another makes a table of its own in the cell that CSS makes (css-tables-3 §2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(NestedGroup, .{}, .{ .size = .{ .w = 300, .h = 50 } });
    const first = (try driver.find(.{ .id = .index(0) })).rect;
    const second = (try driver.find(.{ .id = .index(1) })).rect;
    try testing.expectEqual(first.y, second.y);
    try testing.expectEqual(20, second.x - first.x);
}

const cell_box: style.Box = .{ .display = .table_cell, .vertical_align = .top };
const row_box: style.Box = .{ .display = .table_row };

/// A row of one cell that holds `inside`.
fn rowIn(comptime inside: []const Node) Node {
    return .{ .box = row_box, .inside = &.{.{ .box = cell_box, .inside = inside }} };
}

fn blockOf(comptime id: []const u8, w: f32, h: f32) Node {
    return .{ .box = .{ .id = .named(id), .display = .block, .width = .{ .fixed = w }, .height = .{ .fixed = h } } };
}

test "CSS makes a table around the parts beside other boxes of a block, and the boxes stay in its flow (CSS 2.2 §17.2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Boxes(&.{
        comptime blockOf("before", 10, 10),
        .{ .box = row_box, .inside = &.{ .{ .box = cell_box, .inside = &.{comptime blockOf("a", 30, 20)} }, .{ .box = cell_box, .inside = &.{comptime blockOf("b", 40, 10)} } } },
        // An element that makes no box gives its row to the same table.
        .{ .box = .{ .display = .contents }, .inside = &.{.{ .box = .{ .id = .named("row"), .display = .table_row }, .inside = &.{.{ .box = cell_box, .inside = &.{comptime blockOf("c", 50, 5)} }} }} },
        comptime blockOf("between", 10, 10),
        .{ .box = cell_box, .inside = &.{comptime blockOf("d", 15, 15)} },
    }), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try expectRect(driver, .named("a"), .{ .y = 10, .w = 30, .h = 20 });
    try expectRect(driver, .named("b"), .{ .x = 50, .y = 10, .w = 40, .h = 10 });
    try expectRect(driver, .named("row"), .{ .y = 30, .w = 90, .h = 5 });
    try expectRect(driver, .named("between"), .{ .y = 35, .w = 10, .h = 10 });
    try expectRect(driver, .named("d"), .{ .y = 45, .w = 15, .h = 15 });
}

test "boxes in a row that are no cell share a cell, where their margins collapse (CSS 2.2 §17.2.1, §8.3.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Boxes(&.{rowOf(.{ .id = .named("table"), .display = .table }, &.{
        .{ .box = .{ .id = .named("first"), .display = .block, .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 }, .margin = .{ .bottom = .{ .fixed = 8 } } } },
        .{ .box = .{ .id = .named("second"), .display = .block, .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 }, .margin = .{ .top = .{ .fixed = 5 } } } },
        .{ .box = cell_box, .inside = &.{comptime blockOf("cell", 30, 5)} },
    })}), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try expectRect(driver, .named("table"), .{ .w = 50, .h = 28 });
    try expectRect(driver, .named("second"), .{ .y = 18, .w = 20, .h = 10 });
    try expectRect(driver, .named("cell"), .{ .x = 20, .w = 30, .h = 5 });
}

test "a table that reads from right to left has its first column on the right (CSS 2.2 §17.5)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const Reversed = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) Allocator.Error!void {
            const table = ui.open(.{ .id = .named("table"), .display = .table });
            defer ui.close(table);
            ui.styleDirection(.right_to_left);
            for ([_]f32{ 10, 20 }) |width| ui.close(ui.open(.{ .display = .table_column, .width = .{ .fixed = width } }));
            {
                const row = ui.open(.{ .display = .table_row });
                defer ui.close(row);
                ui.close(ui.open(.{ .id = .named("first"), .display = .table_cell, .height = .{ .fixed = 5 } }));
                ui.close(ui.open(.{ .id = .named("second"), .display = .table_cell }));
            }
            const row = ui.open(.{ .display = .table_row });
            defer ui.close(row);
            ui.close(ui.open(.{ .id = .named("both"), .display = .table_cell, .column_span = 2 }));
            ui.close(ui.open(.{ .id = .named("third"), .display = .table_cell, .width = .{ .fixed = 40 }, .height = .{ .fixed = 5 } }));
        }
    };
    const driver = try harness.openWindow(Reversed, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    try expectRect(driver, .named("first"), .{ .x = 60, .w = 10, .h = 5 });
    try expectRect(driver, .named("second"), .{ .x = 40, .w = 20, .h = 5 });
    try expectRect(driver, .named("both"), .{ .x = 40, .y = 5, .w = 30, .h = 5 });
    try expectRect(driver, .named("third"), .{ .y = 5, .w = 40, .h = 5 });
}

test "a table takes border-collapse and border-spacing from the element around it, and so does one CSS makes (CSS 2.2 §17.6)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const cell: style.Box = comptime .{ .display = .table_cell, .vertical_align = .top, .border = .{ .widths = .all(4) } };
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = .{ .id = .named("collapsing"), .display = .block, .border_collapse = .collapse }, .inside = &.{
            .{ .box = cell, .inside = &.{comptime blockOf("a", 10, 10)} },
            .{ .box = cell, .inside = &.{comptime blockOf("b", 10, 10)} },
        } },
        .{ .box = .{ .display = .block, .border_spacing = .all(5) }, .inside = &.{
            comptime rowOf(.{ .display = .table }, &.{.{ .box = cell_box, .inside = &.{blockOf("c", 10, 10)} }}),
            comptime rowOf(.{ .display = .table, .border_spacing = .all(1) }, &.{.{ .box = cell_box, .inside = &.{blockOf("d", 10, 10)} }}),
        } },
    }), .{}, .{ .size = .{ .w = 100, .h = 100 } });
    try expectRect(driver, .named("a"), .{ .x = 4, .y = 4, .w = 10, .h = 10 });
    try expectRect(driver, .named("b"), .{ .x = 18, .y = 4, .w = 10, .h = 10 });
    try expectRect(driver, .named("c"), .{ .x = 5, .y = 23, .w = 10, .h = 10 });
    try expectRect(driver, .named("d"), .{ .x = 1, .y = 39, .w = 10, .h = 10 });
}

test "a percent column makes a table as wide as it needs, but no table in a cell (css-tables-3 §computing-the-table-width)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const cells: []const Node = comptime &.{
        .{ .box = .{ .display = .table_cell, .width = .{ .percent = 0.25 } }, .inside = &.{blockOf("quarter", 20, 5)} },
        .{ .box = cell_box, .inside = &.{blockOf("rest", 30, 5)} },
    };
    const driver = try harness.openWindow(Boxes(&.{
        rowOf(.{ .id = .named("wide"), .display = .table }, cells),
        rowOf(.{ .display = .table }, &.{.{ .box = .{ .id = .named("around"), .display = .table_cell }, .inside = &.{rowOf(.{ .display = .table }, &.{
            .{ .box = .{ .display = .table_cell, .width = .{ .percent = 0.25 } }, .inside = &.{blockOf("inner", 20, 5)} },
        })} }}),
    }), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try expectRect(driver, .named("wide"), .{ .w = 80, .h = 5 });
    try expectRect(driver, .named("around"), .{ .y = 5, .w = 20, .h = 5 });
}

test "in a flex container a percent column widens a table to no infinite width" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const rest: Node = comptime .{ .box = cell_box, .inside = &.{blockOf("rest", 30, 5)} };
    const quarter: Node = comptime .{ .box = .{ .display = .table_cell, .width = .{ .percent = 0.25 } }, .inside = &.{blockOf("quarter", 20, 5)} };
    const whole: Node = comptime .{ .box = .{ .display = .table_cell, .width = .{ .percent = 1 } }, .inside = &.{blockOf("whole", 20, 5)} };
    const driver = try harness.openWindow(Boxes(&.{.{ .box = .{ .display = .flex, .direction = .column, .align_cross = .start }, .inside = &.{
        rowOf(.{ .id = .named("finite"), .display = .table }, &.{ quarter, rest }),
        rowOf(.{ .id = .named("infinite"), .display = .table }, &.{ whole, rest }),
    } }}), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try expectRect(driver, .named("finite"), .{ .w = 80, .h = 5 });
    try expectRect(driver, .named("infinite"), .{ .y = 5, .w = 50, .h = 5 });
}

test "a table in a cell has the baseline of its first row (CSS 2.2 §17.5.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const inner: Node = comptime rowOf(.{ .display = .table, .border_spacing = .all(4) }, &.{
        .{ .box = .{ .display = .table_cell }, .inside = &.{blockOf("low", 10, 10)} },
        .{ .box = .{ .display = .table_cell }, .inside = &.{blockOf("high", 10, 20)} },
    });
    const driver = try harness.openWindow(Boxes(&.{rowOf(.{ .display = .table }, &.{
        .{ .box = .{ .display = .table_cell }, .inside = &.{inner} },
        .{ .box = .{ .display = .table_cell }, .inside = &.{blockOf("beside", 10, 15)} },
    })}), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    // The row's baseline is 4 + 20 down, and that of the cell beside it 15.
    try expectRect(driver, .named("beside"), .{ .x = 32, .y = 9, .w = 10, .h = 15 });
}

test "a table in a flex container is no smaller than its content, and a height it declares is its grid's (css-tables-3 §computing-the-table-width)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const block: Node = comptime .{ .box = .{ .display = .block, .width = .{ .fixed = 80 }, .height = .{ .fixed = 10 } } };
    const cell: Node = comptime .{ .box = .{ .display = .table_cell }, .inside = &.{block} };
    const row: Node = comptime .{ .box = .{ .display = .table_row }, .inside = &.{cell} };
    const caption: Node = comptime .{ .box = .{ .display = .table_caption, .height = .{ .fixed = 7 } } };
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = .{ .display = .flex, .width = .{ .fixed = 50 } }, .inside = &.{
            .{ .box = .{ .id = .named("narrow"), .display = .table, .flex = .initial, .min_width = .{ .fixed = 0 } }, .inside = &.{row} },
        } },
        .{ .box = .{ .display = .flex, .direction = .column }, .inside = &.{
            .{ .box = .{ .id = .named("tall"), .display = .table, .flex = .initial, .height = .{ .fixed = 40 } }, .inside = &.{ caption, row } },
        } },
    }), .{}, .{ .size = .{ .w = 200, .h = 100 } });
    try testing.expectEqual(80, (try driver.find(.{ .id = .named("narrow") })).rect.w);
    // The caption stands above the grid, whose rect the table keeps.
    try expectRect(driver, .named("tall"), .{ .y = 17, .w = 80, .h = 40 });
}

test "a percent height that scrolls asks no height of its row (css-tables-3 §computing-the-table-height)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const list: Node = comptime .{ .box = .{ .id = .named("list"), .display = .block, .width = .{ .fixed = 20 }, .height = .{ .percent = 1 }, .clip = true, .scroll = .vertical }, .inside = &.{blockOf("long", 10, 200)} };
    const driver = try harness.openWindow(Boxes(&.{rowOf(.{ .display = .table, .height = .{ .fixed = 50 } }, &.{.{ .box = cell_box, .inside = &.{list} }})}), .{}, .{ .size = .{ .w = 300, .h = 300 } });
    try expectRect(driver, .named("list"), .{ .w = 20, .h = 50 });
}

test "of two borders that tie, the one nearer the first column wins (CSS 2.2 §17.6.2.1)" {
    const red: Side = .{ .width = 2, .color = comptime .rgb(0xff0000) };
    const blue: Side = .{ .width = 2, .color = comptime .rgb(0x0000ff) };
    for ([_]bool{ false, true }) |is_right_to_left| {
        var table = testTable(.{ .is_collapsed = true, .is_right_to_left = is_right_to_left });
        defer table.deinit(testing.allocator);
        try table.startGroup(testing.allocator, .{ .node = none, .first = 0 });
        try table.startRow(testing.allocator, .{});
        _ = try table.addCell(testing.allocator, .{ .border = .{ .left = red, .right = red } });
        _ = try table.addCell(testing.allocator, .{ .border = .{ .left = blue, .right = blue } });
        try table.finish(testing.allocator);
        try table.collapse(testing.allocator);
        try testing.expectEqual(red.color, table.edgeDown(0, 1).side.color);
    }
}

test "a cell that spans into a collapsed row keeps none of the spacing before it (CSS 2.2 §17.5.5)" {
    var table = testTable(.{ .spacing = .{ .horizontal = 0, .vertical = 10 } });
    defer table.deinit(testing.allocator);
    try table.startGroup(testing.allocator, .{ .node = none, .first = 0 });
    try table.startRow(testing.allocator, .{ .height = 5 });
    const tall = try table.addCell(testing.allocator, .{ .rows = 2 });
    try table.startRow(testing.allocator, .{ .is_collapsed = true });
    try table.finish(testing.allocator);
    table.sizeRows();
    try testing.expectEqual(5, table.cellHeight(tall));
}

test "a cell that declares a height puts its content where vertical-align says in it (CSS 2.2 §17.5.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Boxes(&.{rowOf(.{ .display = .table }, &.{
        .{ .box = .{ .display = .table_cell, .height = .{ .fixed = 50 }, .vertical_align = .middle }, .inside = &.{comptime blockOf("middle", 10, 10)} },
        .{ .box = .{ .display = .table_cell, .height = .{ .fixed = 50 }, .vertical_align = .bottom }, .inside = &.{comptime blockOf("bottom", 10, 10)} },
    })}), .{}, .{ .size = .{ .w = 100, .h = 100 } });
    try expectRect(driver, .named("middle"), .{ .y = 20, .w = 10, .h = 10 });
    try expectRect(driver, .named("bottom"), .{ .x = 10, .y = 40, .w = 10, .h = 10 });
}

const TallText = struct {
    pub const Props = struct {};

    pub fn render(_: *TallText, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block });
        defer ui.close(root);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        inline for (.{ .top, .middle, .bottom }) |vertical_align| {
            const cell = ui.openParagraph(.{ .display = .table_cell, .height = .{ .fixed = 60 }, .vertical_align = vertical_align }, .{});
            defer ui.closeParagraph(cell);
            ui.write("x", .{});
        }
    }
};

test "a cell that is a paragraph puts its lines where vertical-align says (CSS 2.2 §17.5.3)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(TallText, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    for ([_]f32{ 200, 220 }) |width| {
        try driver.act(&.{.{ .resize = .{ .size = .{ .w = width, .h = 100 }, .scale = 1 } }});
        const glyphs = try paintedOf(driver, .glyph);
        defer testing.allocator.free(glyphs);
        try testing.expect(glyphs[1].y > glyphs[0].y);
        try testing.expectApproxEqAbs((glyphs[2].y - glyphs[0].y) / 2, glyphs[1].y - glyphs[0].y, 1);
    }
}

const LooseText = struct {
    pub const Props = struct {};

    pub fn render(_: *LooseText, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table, .border_spacing = .all(4) });
        defer ui.close(table);
        const row = ui.openParagraph(.{ .id = .named("row"), .display = .table_row, .background = .rgb(0xff0000) }, .{});
        defer ui.closeParagraph(row);
        ui.write("ab", .{});
    }
};

test "a row that holds text alone has a cell around it, and paints its background under that (CSS 2.2 §17.2.1, §17.5.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(LooseText, .{}, .{ .size = .{ .w = 100, .h = 50 } });
    const row = (try driver.find(.{ .id = .named("row") })).rect;
    try testing.expectEqual(4, row.x);
    try testing.expect(row.w > 0 and row.h > 0);
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(Color.rgb(0xff0000), records[0].color);
    try testing.expectEqual(row, records[0].rect);
}

test "a row beside a block paints its background under a cell that CSS makes in it (CSS 2.2 §17.2.1, §17.5.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Boxes(&.{
        comptime blockOf("before", 10, 10),
        .{ .box = .{ .display = .table_row, .background = .rgb(0xff0000) }, .inside = &.{ .{ .box = cell_box, .inside = &.{comptime blockOf("a", 30, 20)} }, comptime blockOf("b", 40, 10) } },
    }), .{}, .{ .size = .{ .w = 300, .h = 100 } });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(2, records.len);
    try testing.expectEqual(geometry.Rect{ .y = 10, .w = 30, .h = 20 }, records[0].rect);
    try testing.expectEqual(geometry.Rect{ .x = 30, .y = 10, .w = 40, .h = 20 }, records[1].rect);
}

const Narrow = struct {
    pub const Props = struct {};

    pub fn render(_: *Narrow, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{ .id = .named("table"), .display = .table, .width = .{ .fixed = 120 } });
        defer ui.close(table);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        {
            const cell = ui.open(.{ .id = .named("long"), .display = .table_cell });
            defer ui.close(cell);
            ui.write("a cell with words that wrap", .{ .wrap = .words });
        }
        const cell = ui.open(.{ .id = .named("short"), .display = .table_cell });
        defer ui.close(cell);
        ui.write("short", .{ .wrap = .words });
    }
};

test "a table narrower than its columns' largest widths gives them less, and their text wraps (§17.5.2.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Narrow, .{}, .{ .size = .{ .w = 300, .h = 200 } });
    const long = (try driver.find(.{ .id = .named("long") })).rect;
    const short = (try driver.find(.{ .id = .named("short") })).rect;
    // The columns take their largest widths' shares of 120: the long one
    // wraps, and the short one keeps its one word.
    try testing.expectEqual(120, long.w + short.w);
    try testing.expect(short.w >= 35);
    // Both cells are as tall as their row, which the long one's wrapped
    // lines make taller than a line.
    try testing.expectEqual(long.h, short.h);
    try testing.expect(long.h >= 2 * 15);
    try testing.expectEqual(120, (try driver.find(.{ .id = .named("table") })).rect.w);
}

const StyledBorder = struct {
    pub const Props = struct { border_style: style.BorderStyle };

    pub fn render(_: *StyledBorder, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{
            .display = .table,
            .border_collapse = .collapse,
            .border = .{ .widths = .all(6), .color = .rgb(0x0000ff), .styles = .all(props.border_style) },
        });
        defer ui.close(table);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        const cell = ui.open(.{ .display = .table_cell });
        defer ui.close(cell);
        fixedBox(ui, .none, 20, 10);
    }
};

/// The records of the collapsed borders of a table whose 6-pixel border of
/// `border_style` wins every edge around its one cell of 20 by 10, and what
/// each draws: the top edge first, then the bottom, the left and the right.
fn styledBorders(border_style: style.BorderStyle) ![]scene.Record {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(StyledBorder, .{ .border_style = border_style }, .{ .size = .{ .w = 100, .h = 50 } });
    return driver.records(testing.allocator);
}

fn expectSide(record: scene.Record, rect: geometry.Rect, top: style.BorderStyle, left: style.BorderStyle) !void {
    try testing.expectEqual(rect, record.rect);
    try testing.expectEqual(style.BorderStyles{ .top = top, .right = if (top == .solid) .solid else .hidden, .bottom = if (top == .solid) .solid else .hidden, .left = left }, record.stylesOf());
}

test "a collapsed border draws in the style that won its edge (CSS 2.2 §17.6.2.1, §17.6.3)" {
    const blue: Color = .rgb(0x0000ff);
    {
        // A dashed edge is one side of a box, along the row line or down
        // the column line, so that its dashes run along the edge.
        const records = try styledBorders(.dashed);
        defer testing.allocator.free(records);
        try testing.expectEqual(4, records.len);
        try expectSide(records[0], .{ .w = 32, .h = 6 }, .dashed, .hidden);
        try testing.expectEqual(blue, records[0].border_color);
        try expectSide(records[1], .{ .y = 16, .w = 32, .h = 6 }, .dashed, .hidden);
        try expectSide(records[2], .{ .w = 6, .h = 22 }, .hidden, .dashed);
        try expectSide(records[3], .{ .x = 26, .w = 6, .h = 22 }, .hidden, .dashed);
    }
    {
        // A double edge is two solid lines, each a third of its width.
        const records = try styledBorders(.double);
        defer testing.allocator.free(records);
        try testing.expectEqual(8, records.len);
        try expectSide(records[0], .{ .w = 32, .h = 2 }, .solid, .solid);
        try testing.expectEqual(blue, records[0].color);
        try expectSide(records[1], .{ .y = 4, .w = 32, .h = 2 }, .solid, .solid);
        try expectSide(records[4], .{ .w = 2, .h = 22 }, .solid, .solid);
        try expectSide(records[5], .{ .x = 4, .w = 2, .h = 22 }, .solid, .solid);
    }
    {
        // A groove's outer half sinks and its inner half rises.
        const records = try styledBorders(.groove);
        defer testing.allocator.free(records);
        try testing.expectEqual(8, records.len);
        try expectSide(records[0], .{ .w = 32, .h = 3 }, .inset, .hidden);
        try expectSide(records[1], .{ .y = 3, .w = 32, .h = 3 }, .outset, .hidden);
        try expectSide(records[6], .{ .x = 26, .w = 3, .h = 22 }, .hidden, .inset);
        try expectSide(records[7], .{ .x = 29, .w = 3, .h = 22 }, .hidden, .outset);
    }
    {
        // A collapsed `inset` draws as `ridge`, raised and then sunk.
        const records = try styledBorders(.inset);
        defer testing.allocator.free(records);
        try testing.expectEqual(8, records.len);
        try expectSide(records[0], .{ .w = 32, .h = 3 }, .outset, .hidden);
        try expectSide(records[1], .{ .y = 3, .w = 32, .h = 3 }, .inset, .hidden);
    }
}

const RowUnderCells = struct {
    pub const Props = struct { collapse: style.BorderCollapse = .separate, radius: geometry.Corners = .{} };

    pub fn render(_: *RowUnderCells, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table, .border_spacing = .all(4), .border_collapse = props.collapse });
        defer ui.close(table);
        const row = ui.open(.{ .id = .named("row"), .display = .table_row, .background = .rgb(0xff0000), .hover = .{ .background = .rgb(0x0000ff) } });
        defer ui.close(row);
        inline for (.{ "a", "b" }) |name| {
            const cell = ui.open(.{ .id = .named(name), .display = .table_cell, .radius = props.radius });
            defer ui.close(cell);
            fixedBox(ui, .none, 20, 10);
        }
        // An empty cell that hides paints nothing, and its row nothing
        // under it, in the separated model.
        ui.close(ui.open(.{ .id = .named("empty"), .display = .table_cell, .empty_cells = .hide, .width = .{ .fixed = 8 } }));
    }
};

test "a row paints its background under each of its cells and not in the spacing (CSS 2.2 §17.5.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(RowUnderCells, .{}, .{ .size = .{ .w = 100, .h = 50 } });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    const red: Color = .rgb(0xff0000);
    const a = (try driver.find(.{ .id = .named("a") })).rect;
    const b = (try driver.find(.{ .id = .named("b") })).rect;
    try testing.expectEqual(geometry.Rect{ .x = 4, .y = 4, .w = 20, .h = 10 }, a);
    var painted: [4]geometry.Rect = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (!std.meta.eql(record.color, red)) continue;
        painted[count] = record.rect;
        count += 1;
    }
    try testing.expectEqual(2, count);
    try testing.expectEqual(a, painted[0]);
    try testing.expectEqual(b, painted[1]);
}

test "a row paints its background with the round corners of each cell (css-backgrounds-3 §corner-clipping)" {
    const radius: geometry.Corners = .{ .top_left = 4, .top_right = 1, .bottom_right = 2, .bottom_left = 3 };
    for ([_]style.BorderCollapse{ .separate, .collapse }) |collapse| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(RowUnderCells, .{ .collapse = collapse, .radius = radius }, .{ .size = .{ .w = 100, .h = 50 } });
        const records = try driver.records(testing.allocator);
        defer testing.allocator.free(records);
        const a = (try driver.find(.{ .id = .named("a") })).rect;
        const under: @import("../scene.zig").Record = .quad(.{ .rect = a, .background = .rgb(0xff0000), .corner_radii = radius });
        for (records) |record| {
            if (std.meta.eql(record, under)) break;
        } else return error.TestUnexpectedResult;
    }
}

test "a row under a cell that a column breaks has the round corners at the ends of the cell alone (css-break-3 §5.4)" {
    const columns: style.Lengths = .{ .columns = .{ .column_count = 2, .column_fill = .auto } };
    const red: Color = comptime .rgb(0xff0000);
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Boxes(&.{.{
        .box = .{ .display = .block, .height = .{ .fixed = 60 }, .lengths = &columns },
        .inside = &.{.{
            .box = .{ .display = .table, .width = .{ .fixed = 50 } },
            .inside = &.{.{
                .box = .{ .display = .table_row, .background = red },
                .inside = &.{.{ .box = .{ .display = .table_cell, .radius = .all(8) }, .inside = &.{comptime blockOf("tall", 20, 90)} }},
            }},
        }},
    }}), .{}, .{ .size = .{ .w = 200, .h = 100 } });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    const Record = @import("../scene.zig").Record;
    try testing.expectEqualSlices(Record, &.{
        .quad(.{ .rect = .{ .w = 50, .h = 60 }, .background = red, .corner_radii = .{ .top_left = 8, .top_right = 8 } }),
        .quad(.{ .rect = .{ .x = 100, .w = 50, .h = 30 }, .background = red, .corner_radii = .{ .bottom_left = 8, .bottom_right = 8 } }),
    }, records);
}

const RoundingRow = struct {
    pub const Props = struct { on: *const bool };

    pub fn render(_: *RoundingRow, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table });
        defer ui.close(table);
        const row = ui.open(.{ .display = .table_row, .background = .rgb(0xff0000) });
        defer ui.close(row);
        const cell = ui.open(.{ .display = .table_cell, .classes = &.{.named("cell")}, .states = .init(.{ .open = props.on.* }) });
        defer ui.close(cell);
        fixedBox(ui, .none, 40, 40);
    }
};

test "the background of a row follows the corners of a cell while a transition rounds them" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var on = false;
    const driver = try harness.openWindow(RoundingRow, .{ .on = &on }, .{
        .size = .{ .w = 100, .h = 50 },
        .sheet = ".cell { border-radius: 2px; transition: border-radius 1s linear } .cell:open { border-radius: 10px }",
    });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    const under: @import("../scene.zig").Record = .quad(.{ .rect = .{ .w = 40, .h = 40 }, .background = .rgb(0xff0000), .corner_radii = .all(6) });
    try testing.expectEqual(under, records[0]);
}

/// The records of `kind` that `driver` painted, in the order they paint. The
/// caller frees them.
fn paintedOf(driver: *const Harness.Driver, kind: @import("../scene.zig").Record.Kind) ![]geometry.Rect {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var found: std.ArrayList(geometry.Rect) = .empty;
    errdefer found.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == kind) try found.append(testing.allocator, record.rect);
    }
    return found.toOwnedSlice(testing.allocator);
}

test "a gradient of a row is as large as the row and shows under its cells alone (CSS 2.2 §17.5.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Boxes(&.{.{
        .box = .{ .display = .table, .border_spacing = .all(4) },
        .inside = &.{.{
            .box = .{ .display = .table_row, .gradient = .{ .angle = 90, .from = .rgb(0xff0000), .to = .rgb(0x0000ff) } },
            .inside = &.{ .{ .box = cell_box, .inside = &.{comptime blockOf("a", 20, 10)} }, .{ .box = cell_box, .inside = &.{comptime blockOf("b", 30, 10)} } },
        }},
    }}), .{}, .{ .size = .{ .w = 100, .h = 50 } });
    const painted = try paintedOf(driver, .gradient);
    defer testing.allocator.free(painted);
    try testing.expectEqualSlices(geometry.Rect, &.{ .{ .x = 4, .y = 4, .w = 20, .h = 10 }, .{ .x = 28, .y = 4, .w = 30, .h = 10 } }, painted);
}

test "a row, and a cell of one row, take the part of their table's height that they declare (css-tables-3 §height-distribution-algorithm)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const quarter: style.Box = comptime .{ .display = .table_row, .height = .{ .percent = 0.25 } };
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = .{ .display = .table, .height = .{ .fixed = 100 } }, .inside = &.{
            .{ .box = quarter, .inside = &.{.{ .box = .{ .id = .named("row"), .display = .table_cell }, .inside = &.{comptime blockOf("a", 20, 10)} }} },
            rowIn(&.{comptime blockOf("b", 20, 10)}),
        } },
        .{ .box = .{ .display = .table, .height = .{ .fixed = 100 } }, .inside = &.{
            .{ .box = row_box, .inside = &.{.{ .box = .{ .id = .named("cell"), .display = .table_cell, .height = .{ .percent = 0.25 } }, .inside = &.{comptime blockOf("c", 20, 10)} }} },
            rowIn(&.{comptime blockOf("d", 20, 10)}),
        } },
        // It is no part of a height that the table does not have.
        .{ .box = .{ .display = .table }, .inside = &.{
            .{ .box = quarter, .inside = &.{.{ .box = .{ .id = .named("alone"), .display = .table_cell }, .inside = &.{comptime blockOf("e", 20, 10)} }} },
        } },
        // With a length added to it, it is `auto`.
        .{ .box = .{ .display = .table, .height = .{ .fixed = 60 } }, .inside = &.{
            .{ .box = .{ .display = .table_row, .height = .{ .percent = 0.25 }, .lengths = &.{ .height = 5 } }, .inside = &.{.{ .box = .{ .id = .named("sum"), .display = .table_cell }, .inside = &.{comptime blockOf("f", 20, 10)} }} },
            rowIn(&.{comptime blockOf("g", 20, 10)}),
        } },
    }), .{}, .{ .size = .{ .w = 100, .h = 300 } });
    try expectRect(driver, .named("row"), .{ .x = 0, .y = 0, .w = 20, .h = 25 });
    try expectRect(driver, .named("cell"), .{ .x = 0, .y = 100, .w = 20, .h = 25 });
    try expectRect(driver, .named("alone"), .{ .x = 0, .y = 200, .w = 20, .h = 10 });
    try expectRect(driver, .named("sum"), .{ .x = 0, .y = 210, .w = 20, .h = 30 });
}

test "a group of rows is as tall as it declares, with the row that CSS makes in it (CSS 2.2 §10.5, §17.2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const group: style.Box = comptime .{ .id = .named("group"), .display = .table_row_group, .height = .{ .fixed = 60 } };
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = .{ .id = .named("table"), .display = .table }, .inside = &.{
            .{ .box = group, .inside = &.{comptime blockOf("a", 20, 10)} },
            .{ .box = .{ .display = .table_row_group }, .inside = &.{rowIn(&.{comptime blockOf("b", 20, 10)})} },
        } },
        .{ .box = .{ .display = .table, .height = .{ .fixed = 100 } }, .inside = &.{
            .{ .box = .{ .id = .named("part"), .display = .table_row_group, .height = .{ .percent = 0.4 } }, .inside = &.{rowIn(&.{comptime blockOf("c", 20, 10)})} },
            .{ .box = .{ .display = .table_row_group }, .inside = &.{rowIn(&.{comptime blockOf("d", 20, 10)})} },
        } },
    }), .{}, .{ .size = .{ .w = 100, .h = 200 } });
    try expectRect(driver, .named("table"), .{ .x = 0, .y = 0, .w = 20, .h = 70 });
    try expectRect(driver, .named("group"), .{ .x = 0, .y = 0, .w = 20, .h = 60 });
    try expectRect(driver, .named("b"), .{ .x = 0, .y = 60, .w = 20, .h = 10 });
    try expectRect(driver, .named("part"), .{ .x = 0, .y = 70, .w = 20, .h = 40 });
    try expectRect(driver, .named("d"), .{ .x = 0, .y = 110, .w = 20, .h = 10 });
}

test "the side borders of a collapsing table are the widest of any row, and not of the first alone (css-tables-3 §border-conflict-resolution-algorithm)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Boxes(&.{.{ .box = .{ .id = .named("table"), .display = .table, .border_collapse = .collapse }, .inside = &.{
        .{ .box = row_box, .inside = &.{.{ .box = .{ .id = .named("first"), .display = .table_cell }, .inside = &.{comptime blockOf("a", 20, 10)} }} },
        .{ .box = row_box, .inside = &.{.{ .box = .{ .id = .named("second"), .display = .table_cell, .border = .{ .widths = .all(10) } }, .inside = &.{comptime blockOf("b", 20, 10)} }} },
    } }}), .{}, .{ .size = .{ .w = 100, .h = 60 } });
    try expectRect(driver, .named("table"), .{ .x = 0, .y = 0, .w = 40, .h = 40 });
    try expectRect(driver, .named("first"), .{ .x = 5, .y = 0, .w = 30, .h = 15 });
    try expectRect(driver, .named("a"), .{ .x = 5, .y = 0, .w = 20, .h = 10 });
    try expectRect(driver, .named("b"), .{ .x = 10, .y = 20, .w = 20, .h = 10 });
}

test "a column has no outline, and a row has one (CSS 2.2 §17.2, css-ui-4 §outline-props)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const outline: *const style.Outline = comptime &.{ .width = 2, .color = .rgb(0xff0000) };
    const driver = try harness.openWindow(Boxes(&.{.{ .box = .{ .display = .table }, .inside = &.{
        .{ .box = .{ .display = .table_column_group, .outline = outline }, .inside = &.{.{ .box = .{ .display = .table_column, .outline = outline } }} },
        .{ .box = .{ .display = .table_row, .outline = outline }, .inside = &.{.{ .box = cell_box, .inside = &.{comptime blockOf("a", 20, 10)} }} },
    } }}), .{}, .{ .size = .{ .w = 100, .h = 50 } });
    const painted = try paintedOf(driver, .quad);
    defer testing.allocator.free(painted);
    try testing.expectEqualSlices(geometry.Rect, &.{.{ .x = -2, .y = -2, .w = 24, .h = 14 }}, painted);
}

test "a look on a cell whose borders collapse recolors its background and draws no border of its own (CSS 2.2 §17.6.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Boxes(&.{rowOf(.{ .display = .table, .border_collapse = .collapse }, &.{.{
        .box = .{ .id = .named("cell"), .display = .table_cell, .border = .{ .widths = .all(4), .color = .rgb(0xff0000) }, .hover = .{ .background = .rgb(0x0000ff) } },
        .inside = &.{comptime blockOf("a", 20, 10)},
    }})}), .{}, .{ .size = .{ .w = 100, .h = 50 } });
    try driver.hover(.{ .id = .named("cell") });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(5, records.len);
    try testing.expectEqual(Color.rgb(0x0000ff), records[0].color);
    try testing.expectEqual(Color.transparent, records[0].border_color);
}

test "collapsed borders paint over the backgrounds of the blocks in their cells and under what is in line (CSS 2.2 Appendix E)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const red: Color = comptime .rgb(0xff0000);
    const green: Color = comptime .rgb(0x008000);
    const driver = try harness.openWindow(Boxes(&.{rowOf(.{ .display = .table, .border_collapse = .collapse }, &.{.{
        .box = .{ .display = .table_cell, .width = .{ .fixed = 10 }, .border = .{ .widths = .{ .right = 20 }, .color = green } },
        // It is wider than its cell.
        .inside = &.{.{ .box = .{ .display = .block, .width = .{ .fixed = 5 } }, .inside = &.{.{ .box = .{ .display = .block, .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 }, .background = red } }} }},
    }})}), .{}, .{ .size = .{ .w = 100, .h = 50 } });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    try testing.expectEqual(2, records.len);
    try testing.expectEqual([2]Color{ red, green }, .{ records[0].color, records[1].color });
}

/// Tables whose columns come after what they lie under: a row with a group of
/// columns after it, a cell in no table, whose table CSS makes, a block beside
/// a cell, whose own cell CSS makes, and a row that paints above what is in
/// flow. A last one has its group of columns first.
const LateColumnTables = struct {
    pub const Props = struct { only: ?Kind = null, is_turned: bool = false };

    const Kind = enum { row, made_table, made_cell, stacked, first };

    const red: Color = .rgb(0xff0000);
    const blue: Color = .rgb(0x0000ff);

    pub fn render(_: *LateColumnTables, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill, .transform = if (props.is_turned) .rotationY(0.3) else null });
        defer ui.close(root);
        inline for (comptime std.enums.values(Kind)) |kind| {
            if (props.only == null or props.only == kind) declare(ui, kind);
        }
    }

    fn declare(ui: *Ui, comptime kind: Kind) void {
        const table = ui.open(.{ .display = if (kind == .made_table) .block else .table });
        defer ui.close(table);
        const column: style.Box = .{ .display = .table_column, .background = red, .hover = .{ .background = .rgb(0xffffff) } };
        if (kind == .first) declareGroup(ui, column);
        {
            const row = ui.open(.{
                .display = if (kind == .made_table or kind == .made_cell) .contents else .table_row,
                .position = if (kind == .stacked) .relative else .static,
            });
            defer ui.close(row);
            ui.close(ui.open(.{
                .id = .named(@tagName(kind)),
                .display = if (kind == .made_cell) .block else .table_cell,
                .width = .{ .fixed = 20 },
                .height = .{ .fixed = 10 },
                .background = .rgb(0x008000),
                .hover = .{ .background = blue },
            }));
            if (kind == .made_cell) ui.close(ui.open(.{ .display = .table_cell, .width = .{ .fixed = 5 } }));
        }
        if (kind == .row) declareGroup(ui, column);
        if (kind != .row and kind != .first) ui.close(ui.open(column));
    }

    fn declareGroup(ui: *Ui, column: style.Box) void {
        const group = ui.open(.{ .display = .table_column_group });
        defer ui.close(group);
        ui.close(ui.open(column));
    }
};

test "a column that comes after its cells paints under them and takes no hover from them (CSS 2.2 §17.5.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(LateColumnTables, .{}, .{ .size = .{ .w = 100, .h = 100 } });
    inline for (comptime std.enums.values(LateColumnTables.Kind)) |kind| {
        const cell = (try driver.find(.{ .id = .named(@tagName(kind)) })).rect;
        try driver.hover(.{ .id = .named(@tagName(kind)) });
        const records = try driver.records(testing.allocator);
        defer testing.allocator.free(records);
        var under: ?usize = null;
        var over: ?usize = null;
        for (records, 0..) |record, i| {
            if (!std.meta.eql(record.rect, cell) or record.color.a == 0) continue;
            if (std.meta.eql(record.color, LateColumnTables.red)) under = i else over = i;
        }
        try testing.expect(under.? < over.?);
        try testing.expectEqual(LateColumnTables.blue, records[over.?].color);
    }
}

test "the first frame of a table in a plane paints a column that comes after its cells under them" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(LateColumnTables, .{ .only = .row, .is_turned = true }, .{ .size = .{ .w = 100, .h = 100 } });
    const tape = &driver.window.core.views.items(.tape)[0];
    const positions = tape.positionScratch() orelse return error.TestUnexpectedResult;
    const tables = tape.layout_scratch.?.tables.?;
    const late = tables.late.items[0];
    const column = tables.tables.items[late.table].columns.items[0].node;
    try testing.expect(positions.rank.items[column] < positions.rank.items[late.before]);
}

test "a column and a group of columns paint under a cell in a row that CSS makes too (CSS 2.2 §17.5.1, §17.2.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const red: Color = comptime .rgb(0xff0000);
    const spaced: style.Box = comptime .{ .display = .table, .border_spacing = .all(4) };
    const column: Node = comptime .{ .box = .{ .display = .table_column, .background = red } };
    const group: Node = comptime .{ .box = .{ .display = .table_column_group, .background = red } };
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = spaced, .inside = &.{ column, comptime blockOf("alone", 20, 10) } },
        // A group with no column in it stands for one.
        .{ .box = spaced, .inside = &.{ group, comptime blockOf("grouped", 20, 10) } },
        // The rows CSS makes are the first and the last.
        .{ .box = spaced, .inside = &.{
            column,
            comptime blockOf("first", 20, 10),
            .{ .box = row_box, .inside = &.{.{ .box = cell_box, .inside = &.{comptime blockOf("cell", 20, 12)} }} },
            comptime blockOf("last", 20, 14),
        } },
        .{ .box = .{ .display = .table, .border_collapse = .collapse }, .inside = &.{ column, comptime blockOf("joined", 20, 10) } },
    }), .{}, .{ .size = .{ .w = 100, .h = 100 } });
    const painted = try paintedOf(driver, .quad);
    defer testing.allocator.free(painted);
    try testing.expectEqualSlices(geometry.Rect, &.{
        .{ .x = 4, .y = 4, .w = 20, .h = 10 },
        .{ .x = 4, .y = 22, .w = 20, .h = 10 },
        .{ .x = 4, .y = 40, .w = 20, .h = 10 },
        .{ .x = 4, .y = 54, .w = 20, .h = 12 },
        .{ .x = 4, .y = 70, .w = 20, .h = 14 },
        .{ .x = 0, .y = 88, .w = 20, .h = 10 },
    }, painted);
}

test "a table with columns and no row paints nothing, in either model (CSS 2.2 §17.5)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const red: Color = comptime .rgb(0xff0000);
    const column: Node = comptime .{ .box = .{ .display = .table_column, .background = red } };
    const group: Node = comptime .{ .box = .{ .display = .table_column_group, .background = red }, .inside = &.{column} };
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = .{ .display = .table, .border_collapse = .collapse }, .inside = &.{group} },
        .{ .box = .{ .display = .table }, .inside = &.{ column, column } },
    }), .{}, .{ .size = .{ .w = 100, .h = 100 } });
    const painted = try paintedOf(driver, .quad);
    defer testing.allocator.free(painted);
    try testing.expectEqualSlices(geometry.Rect, &.{}, painted);
}

test "a table whose columns come first paints in tree order" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    for (std.enums.values(LateColumnTables.Kind)) |kind| {
        const driver = try harness.openWindow(LateColumnTables, .{ .only = kind }, .{ .size = .{ .w = 100, .h = 100 } });
        const tape = &driver.window.core.views.items(.tape)[0];
        try testing.expectEqual(kind != .first, @import("position.zig").isLayered(tape));
    }
}

test "in the collapsing model a row paints its background under every cell, an empty one too" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(RowUnderCells, .{ .collapse = .collapse }, .{ .size = .{ .w = 100, .h = 50 } });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    // The row has no spacing, and the empty cell does not hide.
    var count: usize = 0;
    for (records) |record| count += @intFromBool(std.meta.eql(record.color, Color.rgb(0xff0000)));
    try testing.expectEqual(3, count);
}

test "a row's look recolors its background under every cell, and not across the spacing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var driver = try harness.openWindow(RowUnderCells, .{}, .{ .size = .{ .w = 100, .h = 50 } });
    try driver.hover(.{ .id = .named("a") });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    const blue: Color = .rgb(0x0000ff);
    var painted: [4]geometry.Rect = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (std.meta.eql(record.color, Color.rgb(0xff0000))) return error.TestUnexpectedResult;
        if (!std.meta.eql(record.color, blue)) continue;
        painted[count] = record.rect;
        count += 1;
    }
    try testing.expectEqual(2, count);
    try testing.expectEqual((try driver.find(.{ .id = .named("a") })).rect, painted[0]);
    try testing.expectEqual((try driver.find(.{ .id = .named("b") })).rect, painted[1]);
}

const FlexParts = struct {
    pub const Props = struct {};

    pub fn render(_: *FlexParts, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(root);
        {
            // A row in a flex container is a block, which stacks its
            // children whatever its own direction says.
            const part = ui.open(.{ .id = .named("part"), .display = .table_row, .direction = .row, .width = .{ .fixed = 60 } });
            defer ui.close(part);
            fixedBox(ui, .named("first"), 30, 10);
            fixedBox(ui, .named("second"), 40, 10);
        }
        // A group in a flex container is a block too, and the cells in it,
        // whose parent is then no table part, get the row and the table CSS
        // makes, which put them side by side.
        const group = ui.open(.{ .id = .named("group"), .display = .table_row_group, .direction = .column });
        defer ui.close(group);
        inline for (.{ "c1", "c2" }) |name| {
            const cell = ui.open(.{ .id = .named(name), .display = .table_cell });
            defer ui.close(cell);
            fixedBox(ui, .none, 30, 10);
        }
    }
};

test "a part of a table in a flex container is a block (css-display-3 §2.7)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(FlexParts, .{}, .{ .size = .{ .w = 300, .h = 100 } });
    try expectRect(driver, .named("first"), .{ .w = 30, .h = 10 });
    try expectRect(driver, .named("second"), .{ .y = 10, .w = 40, .h = 10 });
    try expectRect(driver, .named("part"), .{ .w = 60, .h = 20 });
    try expectRect(driver, .named("c1"), .{ .x = 60, .w = 30, .h = 10 });
    try expectRect(driver, .named("c2"), .{ .x = 90, .w = 30, .h = 10 });
}

const Inherited = struct {
    pub const Props = struct {};

    pub fn render(_: *Inherited, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        {
            // An element around a table sets both, and the table's caption
            // and its empty cell take them.
            const around = ui.open(.{ .caption_side = .bottom, .empty_cells = .hide });
            defer ui.close(around);
            const table = ui.open(.{ .id = .named("first"), .display = .table });
            defer ui.close(table);
            {
                const caption = ui.open(.{ .id = .named("under"), .display = .table_caption });
                defer ui.close(caption);
                fixedBox(ui, .none, 10, 6);
            }
            const row = ui.open(.{ .display = .table_row });
            defer ui.close(row);
            {
                const cell = ui.open(.{ .display = .table_cell });
                defer ui.close(cell);
                fixedBox(ui, .none, 20, 10);
            }
            ui.close(ui.open(.{ .display = .table_cell, .width = .{ .fixed = 10 }, .background = .rgb(0xff0000) }));
        }
        // A table sets both, and its caption and its empty cell each set
        // the initial value over it.
        const table = ui.open(.{ .id = .named("second"), .display = .table, .caption_side = .bottom, .empty_cells = .hide });
        defer ui.close(table);
        {
            const caption = ui.open(.{ .id = .named("over"), .display = .table_caption, .caption_side = .top });
            defer ui.close(caption);
            fixedBox(ui, .none, 10, 6);
        }
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        {
            const cell = ui.open(.{ .display = .table_cell });
            defer ui.close(cell);
            fixedBox(ui, .none, 20, 10);
        }
        ui.close(ui.open(.{ .display = .table_cell, .width = .{ .fixed = 10 }, .background = .rgb(0x0000ff), .empty_cells = .show }));
    }
};

test "caption-side and empty-cells inherit, and an element's own value holds over its parent's (CSS 2.2 §17.4.1, §17.6.1.1)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Inherited, .{}, .{ .size = .{ .w = 200, .h = 100 } });
    const first = (try driver.find(.{ .id = .named("first") })).rect;
    const under = (try driver.find(.{ .id = .named("under") })).rect;
    try testing.expectEqual(first.y + first.h, under.y);
    const second = (try driver.find(.{ .id = .named("second") })).rect;
    const over = (try driver.find(.{ .id = .named("over") })).rect;
    try testing.expectEqual(second.y, over.y + over.h);
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var red: usize = 0;
    var blue: usize = 0;
    for (records) |record| {
        red += @intFromBool(std.meta.eql(record.color, Color.rgb(0xff0000)));
        blue += @intFromBool(std.meta.eql(record.color, Color.rgb(0x0000ff)));
    }
    try testing.expectEqual(0, red);
    try testing.expectEqual(1, blue);
}

const Collapse = struct {
    pub const Props = struct {};

    fn row(ui: *Ui, comptime name: []const u8, widths: []const f32, is_collapsed: bool) void {
        const element = ui.open(.{ .id = .named(name), .display = .table_row });
        defer ui.close(element);
        if (is_collapsed) ui.styleVisibility(.collapse);
        for (widths) |w| {
            const cell = ui.open(.{ .display = .table_cell });
            defer ui.close(cell);
            fixedBox(ui, .none, w, 10);
        }
    }

    pub fn render(_: *Collapse, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .align_cross = .start, .gap = 10 });
        defer ui.close(root);
        {
            const table = ui.open(.{ .id = .named("rows"), .display = .table, .border_spacing = .all(4) });
            defer ui.close(table);
            row(ui, "r1", &.{ 20, 20 }, false);
            row(ui, "r2", &.{ 70, 20 }, true);
            {
                const group = ui.open(.{ .display = .table_row_group });
                defer ui.close(group);
                ui.styleVisibility(.collapse);
                row(ui, "r3", &.{ 20, 20 }, false);
            }
            row(ui, "r4", &.{ 20, 20 }, false);
        }
        {
            const table = ui.open(.{ .id = .named("columns"), .display = .table, .border_spacing = .all(4) });
            defer ui.close(table);
            ui.close(ui.open(.{ .display = .table_column }));
            {
                const column = ui.open(.{ .display = .table_column });
                defer ui.close(column);
                ui.styleVisibility(.collapse);
            }
            row(ui, "c1", &.{ 20, 70, 30 }, false);
        }
        const table = ui.open(.{ .id = .named("tall"), .display = .table, .height = .{ .fixed = 100 }, .border_spacing = .all(4) });
        defer ui.close(table);
        row(ui, "t1", &.{20}, false);
        row(ui, "t2", &.{20}, true);
        row(ui, "t3", &.{20}, false);
    }
};

test "visibility: collapse takes a row, a group or a column out of the table, which keeps their widths (CSS 2.2 §17.5.5)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Collapse, .{}, .{ .size = .{ .w = 400, .h = 200 } });
    // The collapsed row and group take no height and no spacing, and the
    // collapsed row's 70-wide cell still widens the first column.
    try expectRect(driver, .named("rows"), .{ .w = 4 + 70 + 4 + 20 + 4, .h = 4 + 10 + 4 + 10 + 4 });
    try expectRect(driver, .named("r1"), .{ .x = 4, .y = 4, .w = 94, .h = 10 });
    try testing.expectEqual(0, (try driver.find(.{ .id = .named("r2") })).rect.h);
    try testing.expectEqual(0, (try driver.find(.{ .id = .named("r3") })).rect.h);
    try expectRect(driver, .named("r4"), .{ .x = 4, .y = 18, .w = 94, .h = 10 });
    // The collapsed column takes no width and no spacing, and the table
    // narrows by them.
    const columns = (try driver.find(.{ .id = .named("columns") })).rect;
    try testing.expectEqual(4 + 20 + 4 + 30 + 4, columns.w);
    try expectRect(driver, .named("c1"), .{ .x = columns.x + 4, .y = 4, .w = 20 + 4 + 30, .h = 10 });
    // A table taller than its rows gives the room to the rows that show.
    const tall = (try driver.find(.{ .id = .named("tall") })).rect;
    try testing.expectEqual(100, tall.h);
    const first = (try driver.find(.{ .id = .named("t1") })).rect;
    const third = (try driver.find(.{ .id = .named("t3") })).rect;
    try testing.expectEqual((100 - 3 * 4) / 2, first.h);
    try testing.expectEqual(first.h, third.h);
    try testing.expectEqual(first.y + first.h + 4, third.y);
}

test "a cell whose columns or rows are all collapsed shows nothing, and the borders of its table stay (CSS 2.2 §17.5.5)" {
    const red: Color = comptime .rgb(0xff0000);
    const wide: Node = comptime .{ .box = .{ .display = .block, .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 }, .background = red } };
    const plain: Node = comptime .{ .box = .{ .display = .table_cell }, .inside = &.{blockOf("plain", 20, 10)} };
    // It would show in a collapsed row too, from which a cell inherits.
    const over: Node = comptime .{ .box = .{ .display = .table_cell }, .inside = &.{ wide, .{ .box = .{ .display = .none } } }, .visibility = .visible };
    const line: style.Box = comptime .{ .display = .table_row };
    const parts: []const Node = comptime &.{
        .{ .box = .{ .display = .table_column } },
        .{ .box = .{ .display = .table_column }, .visibility = .collapse },
        .{ .box = line, .inside = &.{ plain, over } },
        .{ .box = line, .inside = &.{over}, .visibility = .collapse },
    };
    inline for (.{ .separate, .collapse }, .{ false, true }) |collapse, has_borders| {
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Boxes(&.{
            .{ .box = .{ .display = .table, .border_collapse = collapse, .border = if (has_borders) .{ .widths = .all(2), .color = .rgb(0x0000ff) } else .{} }, .inside = parts },
        }), .{}, .{ .size = .{ .w = 100, .h = 50 } });
        const records = try driver.records(testing.allocator);
        defer testing.allocator.free(records);
        try testing.expectEqual(has_borders, records.len != 0);
        for (records) |record| try testing.expect(!std.meta.eql(record.color, red));
    }
}

test "a cell that spans past a collapsed column or row cuts what it holds at its box, for the pointer too (CSS 2.2 §17.5.5)" {
    const red: Color = comptime .rgb(0xff0000);
    const blue: Color = comptime .rgb(0x0000ff);
    const line: style.Box = comptime .{ .display = .table_row };
    const plain: Node = comptime .{ .box = .{ .display = .table_cell }, .inside = &.{blockOf("plain", 20, 10)} };
    const wide: style.Box = comptime .{ .display = .block, .width = .{ .fixed = 60 }, .height = .{ .fixed = 10 }, .background = red, .clickable = true };
    const moved: style.Box = comptime .{ .display = .block, .position = .relative, .width = .{ .fixed = 10 }, .height = .{ .fixed = 50 }, .background = blue, .clickable = true };
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = .{ .display = .table }, .inside = &.{
            .{ .box = .{ .display = .table_column } },
            .{ .box = .{ .display = .table_column }, .visibility = .collapse },
            .{ .box = .{ .display = .table_column } },
            .{ .box = line, .inside = &.{ plain, plain, plain } },
            .{ .box = line, .inside = &.{.{ .box = .{ .display = .table_cell, .column_span = 3 }, .inside = &.{.{ .box = wide }} }} },
        } },
        // A stacking context paints this one, inside a copy of the cut.
        .{ .box = .{ .display = .table }, .inside = &.{
            .{ .box = line, .inside = &.{ plain, .{ .box = .{ .display = .table_cell, .row_span = 2 }, .inside = &.{.{ .box = moved }} } } },
            .{ .box = line, .visibility = .collapse, .inside = &.{plain} },
        } },
    }), .{}, .{ .size = .{ .w = 100, .h = 100 } });
    const placed = try driver.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    try testing.expectEqual(2, placed.len);
    // The collapsed row takes half of what the two rows lack under the cell.
    const cells = [2]geometry.Rect{ .{ .y = 10, .w = 40, .h = 10 }, .{ .x = 20, .y = 20, .w = 10, .h = 25 } };
    for (cells, placed, [2]Color{ red, blue }) |cell, drawn, color| {
        try testing.expectEqual(color, drawn.record.color);
        try testing.expectEqual(cell, drawn.shown());
        const x = cell.x + cell.w;
        const y = cell.y + cell.h;
        try testing.expect(hit.find(&driver.window.core, .{ .x = x - 1, .y = y - 1 }, .pointer) != null);
        try testing.expectEqual(null, hit.find(&driver.window.core, .{ .x = if (drawn.record.rect.w > cell.w) x + 1 else x - 1, .y = if (drawn.record.rect.h > cell.h) y + 1 else y - 1 }, .pointer));
    }
}

test "a row collapses beside an element that makes no box, for which layout runs on a copy" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const cell: Node = comptime .{ .box = .{ .display = .table_cell, .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 } } };
    const driver = try harness.openWindow(Boxes(&.{
        .{ .box = .{ .display = .none } },
        .{ .box = .{ .id = .named("table"), .display = .table }, .inside = &.{
            .{ .box = .{ .display = .table_row }, .visibility = .collapse, .inside = &.{cell} },
            .{ .box = .{ .display = .table_row }, .inside = &.{cell} },
        } },
    }), .{}, .{ .size = .{ .w = 100, .h = 50 } });
    try expectRect(driver, .named("table"), .{ .w = 20, .h = 10 });
}

const Lines = struct {
    pub const Props = struct { has_hidden: bool };

    pub fn render(_: *Lines, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        // Layout copies a tape that hides an element once more.
        if (props.has_hidden) ui.close(ui.open(.{ .display = .none }));
        const table = ui.open(.{ .id = .named("table"), .display = .table, .border_collapse = .collapse, .border = .{ .widths = .all(4) } });
        defer ui.close(table);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        const cell = ui.openParagraph(.{
            .id = .named("cell"),
            .display = .table_cell,
            .padding = .all(1),
            .border = .{ .widths = .all(20), .styles = .all(.hidden) },
        }, .{});
        defer ui.closeParagraph(cell);
        ui.write("a", .{});
    }
};

const Letters = struct {
    pub const Props = struct {};

    /// A letter of a test's font is half its size wide.
    const look: style.Text = .{ .size = 17 };

    pub fn render(_: *Letters, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill, .height = .fill });
        defer ui.close(root);
        {
            const line = ui.openParagraph(.{ .id = .named("line"), .display = .table }, .{});
            defer ui.closeParagraph(line);
            for (0..5) |_| ui.write("a b", look);
        }
        inline for (.{ "texts", "blocks", "loose" }) |name| {
            const table = ui.open(.{ .id = .named(name), .display = .table });
            defer ui.close(table);
            const row = ui.open(.{ .display = .table_row });
            defer ui.close(row);
            for (0..5) |i| {
                if (comptime std.mem.eql(u8, name, "texts")) {
                    const cell = ui.openParagraph(.{ .display = .table_cell }, .{});
                    defer ui.closeParagraph(cell);
                    ui.write("a b", look);
                    continue;
                }
                // CSS makes the cell around a block of the row.
                const is_loose = comptime std.mem.eql(u8, name, "loose");
                const cell: ?Tape.Node = if (is_loose and i % 2 == 1) null else ui.open(.{ .display = .table_cell });
                defer if (cell) |opened| ui.close(opened);
                const text = ui.openParagraph(.{ .display = .block }, .{});
                defer ui.closeParagraph(text);
                ui.write("a b", look);
            }
        }
    }
};

test "the columns of a table are as wide as their texts, which stand as far apart as on one line (CSS 2.2 §17.5.2.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Letters, .{}, .{ .size = .{ .w = 300, .h = 100 } });
    const line = (try driver.find(.{ .id = .named("line") })).rect;
    inline for (.{ "texts", "blocks", "loose" }) |name| {
        const table = (try driver.find(.{ .id = .named(name) })).rect;
        try testing.expectApproxEqAbs(line.w, table.w, 1);
        // No text wraps in a cell whose edges round to fewer pixels than its
        // line takes.
        try testing.expectEqual(line.h, table.h);
    }
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var starts: [4][10]f32 = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        starts[count / 10][count % 10] = record.rect.x;
        count += 1;
    }
    try testing.expectEqual(40, count);
    for (starts[1..]) |others| try testing.expectEqual(starts[0], others);
}

/// A table in a box too narrow for the lines of its two cells, the first of
/// which holds its text in an inline block.
const InlineBlockInCell = struct {
    pub const Props = struct {};

    pub fn render(_: *InlineBlockInCell, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .{ .fixed = 60 } });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table });
        defer ui.close(table);
        const row = ui.open(.{ .display = .table_row });
        defer ui.close(row);
        inline for (.{ "first", "second" }) |name| {
            const cell = ui.openParagraph(.{ .id = .named(name), .display = .table_cell }, .{});
            defer ui.closeParagraph(cell);
            const block: ?Tape.Node = if (name.len == "first".len) ui.openParagraph(.{ .id = .named("block"), .display = .inline_block }, .{}) else null;
            defer if (block) |opened| ui.closeParagraph(opened);
            ui.write("ab cd", .{});
        }
    }
};

test "a column is as narrow as the inline blocks of its cells go, and they take its width (CSS 2.2 §17.5.2.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(InlineBlockInCell, .{}, .{ .size = .{ .w = 300, .h = 100 } });
    const first = (try driver.find(.{ .id = .named("first") })).rect;
    const block = (try driver.find(.{ .id = .named("block") })).rect;
    try testing.expectEqual(first.w, (try driver.find(.{ .id = .named("second") })).rect.w);
    try testing.expect(block.w <= first.w);
    // The first line of the second cell stands beside the last of the block's
    // two (§17.5.3).
    try testing.expectEqual(first.h * 2, block.h * 3);
}

/// Three tables of a row that ends in the text "f", after a cell whose block
/// holds two letters, which stand in an inline block in the second table. The
/// borders of the last collapse.
const InlineBlockAlone = struct {
    pub const Props = struct {};

    pub fn render(_: *InlineBlockAlone, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block });
        defer ui.close(root);
        ui.styleText(.{ .size = 15.5 });
        for ([_]bool{ false, true, false }, 0..) |has_inline_block, i| {
            const table = ui.open(.{ .display = .table, .border_collapse = if (i == 2) .collapse else null });
            defer ui.close(table);
            const row = ui.open(.{ .display = .table_row });
            defer ui.close(row);
            {
                const cell = ui.open(.{ .display = .table_cell });
                defer ui.close(cell);
                const block = ui.openParagraph(.{ .display = .block }, .{});
                defer ui.closeParagraph(block);
                const inside: ?Tape.Node = if (has_inline_block) ui.openParagraph(.{ .display = .inline_block }, .{}) else null;
                defer if (inside) |opened| ui.closeParagraph(opened);
                ui.write("de", .{});
            }
            const cell = ui.openParagraph(.{ .display = .table_cell }, .{});
            defer ui.closeParagraph(cell);
            ui.write("f", .{});
        }
    }
};

test "a cell is as wide as its text, between device pixels, also in an inline block or between borders that collapse (CSS 2.2 §10.3.9, §17.5.2.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(InlineBlockAlone, .{}, .{ .size = .{ .w = 300, .h = 100 } });
    const glyphs = try paintedOf(driver, .glyph);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(9, glyphs.len);
    try testing.expectEqual(15, glyphs[2].x);
    try testing.expectEqual(15, glyphs[5].x);
    try testing.expectEqual(15, glyphs[8].x);
}

/// A table of four rows whose borders collapse, in which each cell holds a few
/// words: as its own text, in a block, or across two columns. Beside a float or
/// in a flex container that wraps, layout places it across more than once.
const BorderedWords = struct {
    pub const Props = struct { border: f32, first: style.Sizing, place: enum { alone, beside_float, in_column } };

    pub fn render(_: *BorderedWords, ui: *Ui, props: Props) !void {
        const root = ui.open(switch (props.place) {
            .alone, .beside_float => .{ .display = .block },
            .in_column => .{ .display = .flex, .direction = .column, .wrap = .wrap, .height = .{ .fixed = 200 } },
        });
        defer ui.close(root);
        if (props.place == .beside_float) ui.close(ui.open(.{ .display = .block, .float = .left, .width = .{ .fixed = 20.3 }, .height = .{ .fixed = 10 } }));
        ui.styleText(.{ .size = 13.3 });
        const table = ui.open(.{ .display = .table, .border_collapse = .collapse });
        defer ui.close(table);
        for ([4][3][]const u8{ .{ "a bc de", "a", "ab cd" }, .{ "a", "a b cd ef gh", "" }, .{ "a b cd ef gh", "", "a b" }, .{ "ab", "ab c", "a b c d" } }, 0..) |texts, r| {
            const row = ui.open(.{ .display = .table_row });
            defer ui.close(row);
            for (texts, 0..) |text, c| {
                if (text.len == 0) continue;
                const is_wide = c < 2 and texts[c + 1].len == 0;
                const box: style.Box = .{
                    .display = .table_cell,
                    .padding = .symmetric(3, 1),
                    .border = .{ .widths = .all(props.border), .color = .rgb(0xff0000) },
                    .width = if (c == 0 and !is_wide) props.first else .auto,
                    .column_span = if (is_wide) 2 else 1,
                };
                if (r == 3) {
                    const cell = ui.open(box);
                    defer ui.close(cell);
                    const block = ui.openParagraph(.{ .display = .block }, .{});
                    defer ui.closeParagraph(block);
                    ui.write(text, .{});
                } else {
                    const cell = ui.openParagraph(box, .{});
                    defer ui.closeParagraph(cell);
                    ui.write(text, .{});
                }
            }
        }
    }
};

test "a text that fits its column stays on one line, though the collapsed borders beside it move to device pixels (CSS 2.2 §17.5.2, §17.6.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    for ([_]f32{ 1, 1.25, 1.5, 2 }) |scale| for ([_]f32{ 1, 2, 3 }) |border| for ([_]BorderedWords.Props{
        .{ .border = border, .first = .auto, .place = .alone },
        .{ .border = border, .first = .{ .fixed = 60.4 }, .place = .alone },
        .{ .border = border, .first = .{ .percent = 0.45 }, .place = .alone },
        .{ .border = border, .first = .auto, .place = .beside_float },
        .{ .border = border, .first = .auto, .place = .in_column },
    }) |props| {
        const driver = try harness.openWindow(BorderedWords, props, .{ .size = .{ .w = 300, .h = 200 }, .scale = scale });
        const glyphs = try paintedOf(driver, .glyph);
        defer testing.allocator.free(glyphs);
        var lines: usize = 0;
        for (glyphs, 0..) |glyph, i| {
            for (glyphs[0..i]) |other| {
                if (other.y == glyph.y) break;
            } else lines += 1;
        }
        try testing.expectEqual(4, lines);
    };
}

test "the lines of a cell go inside its half of the borders that collapse, of which a hidden one takes nothing (CSS 2.2 §17.6.2)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    for ([_]bool{ false, true }) |has_hidden| {
        const driver = try harness.openWindow(Lines, .{ .has_hidden = has_hidden }, .{ .size = .{ .w = 100, .h = 100 } });
        const table = (try driver.find(.{ .id = .named("table") })).rect;
        const cell = (try driver.find(.{ .id = .named("cell") })).rect;
        try testing.expectEqual(cell, table);
        const records = try driver.records(testing.allocator);
        defer testing.allocator.free(records);
        const glyph = for (records) |record| {
            if (record.kind == .glyph) break record.rect;
        } else return error.TestUnexpectedResult;
        try testing.expect(glyph.x >= cell.x and glyph.x + glyph.w <= cell.x + cell.w);
        try testing.expect(glyph.y >= cell.y and glyph.y + glyph.h <= cell.y + cell.h);
    }
}
