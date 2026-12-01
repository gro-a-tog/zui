//! The grid scene of `bench/scenes.md`, written the way an app uses zui: a
//! column of rows of cells, declared from state the app owns.

const std = @import("std");
const zui = @import("zui");
const Ui = zui.Ui;
const Color = zui.geometry.Color;

pub const row_background: Color = .rgb(0x202020);

/// The sizes of one grid, as the table in `bench/scenes.md` names them.
pub const Grid = struct {
    rows: u32,
    cells: u32,
    cell_h: f32,
    row_pad: f32,
    gap: f32,
    fixed_w: f32,
    root_pad: f32,

    pub const small: Grid = .{ .rows = 50, .cells = 20, .cell_h = 12, .row_pad = 2, .gap = 2, .fixed_w = 48, .root_pad = 8 };
    pub const large: Grid = .{ .rows = 100, .cells = 100, .cell_h = 6, .row_pad = 1, .gap = 2, .fixed_w = 8, .root_pad = 8 };

    /// The root, the rows and the cells.
    pub fn elements(grid: Grid) u32 {
        return 1 + grid.rows + (grid.rows * grid.cells);
    }

    /// The rows and the cells, which are the elements that paint.
    pub fn rectangles(grid: Grid) u32 {
        return grid.rows + (grid.rows * grid.cells);
    }
};

/// `styled` cells have a border and round corners, and `styled` rows have
/// round corners. `plain` ones are flat color.
pub const Style = enum { styled, plain };

/// What changes between two frames.
pub const Variant = enum {
    /// Every cell's version is the frame number.
    rebuild,
    /// The version of one cell goes up, a different cell each frame.
    one_cell,
};

/// The color of the cell at `row` and `index` whose version is `version`.
pub fn cellColor(row: usize, index: usize, version: u32) Color {
    return .rgb(@truncate((row * 31) + (index * 17) + version));
}

/// What the app owns: the version of every cell.
pub const State = struct {
    grid: Grid,
    style: Style,
    /// One version for each cell, row by row.
    versions: []u32,
    /// One number for each row, which goes up when a cell of the row
    /// changes. A row view takes it beside the pointer it reads the versions
    /// through, so that zui runs the row again.
    revisions: []u32,

    pub fn init(gpa: std.mem.Allocator, grid: Grid, style: Style) std.mem.Allocator.Error!State {
        const versions = try gpa.alloc(u32, grid.rows * grid.cells);
        errdefer gpa.free(versions);
        const revisions = try gpa.alloc(u32, grid.rows);
        @memset(versions, 0);
        @memset(revisions, 0);
        return .{ .grid = grid, .style = style, .versions = versions, .revisions = revisions };
    }

    pub fn deinit(state: *State, gpa: std.mem.Allocator) void {
        gpa.free(state.versions);
        gpa.free(state.revisions);
        state.* = undefined;
    }

    /// Changes the state as `variant` says for frame number `frame`.
    pub fn advance(state: *State, variant: Variant, frame: usize) void {
        switch (variant) {
            .rebuild => {
                @memset(state.versions, @intCast(frame));
                for (state.revisions) |*revision| revision.* +%= 1;
            },
            .one_cell => {
                const cell = frame % state.versions.len;
                state.versions[cell] += 1;
                state.revisions[cell / state.grid.cells] +%= 1;
            },
        }
    }

    fn rootBox(state: *const State) zui.style.Box {
        return .{ .width = .fill, .height = .fill, .padding = .all(state.grid.root_pad), .gap = state.grid.gap };
    }

    fn rowBox(state: *const State) zui.style.Box {
        return .{
            .direction = .row,
            .width = .fill,
            .padding = .all(state.grid.row_pad),
            .gap = state.grid.gap,
            .background = row_background,
            .radius = if (state.style == .styled) .all(4) else .{},
        };
    }

    fn declareCells(state: *const State, ui: *Ui, row: usize) void {
        const grid = state.grid;
        const versions = state.versions[row * grid.cells ..][0..grid.cells];
        for (versions, 0..) |version, index| {
            var cell: zui.style.Box = .{
                .width = if (index % 2 == 0) .fill else .{ .fixed = grid.fixed_w },
                .height = .{ .fixed = grid.cell_h },
                .background = cellColor(row, index, version),
            };
            if (state.style == .styled) {
                cell.border = .{ .widths = .all(1), .color = .rgb(0xffffff) };
                cell.radius = .all(3);
            }
            ui.close(ui.open(cell));
        }
    }
};

/// The whole grid in one view, for `rebuild`: when every cell changes in
/// every frame, a view for each row would only add the cost of mounting it.
// zlinter-disable-next-line declaration_naming - a view is a type zui makes instances of, though this one keeps no state
pub const Whole = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Whole, ui: *Ui, props: Props) !void {
        const state = props.state;
        const root = ui.open(state.rootBox());
        defer ui.close(root);
        for (0..state.grid.rows) |row| {
            const node = ui.open(state.rowBox());
            defer ui.close(node);
            state.declareCells(ui, row);
        }
    }
};

/// The grid with a view for each row, for `one_cell`: zui keeps every row
/// whose revision did not change.
// zlinter-disable-next-line declaration_naming - a view is a type zui makes instances of, though this one keeps no state
pub const ByRow = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *ByRow, ui: *Ui, props: Props) !void {
        const state = props.state;
        const root = ui.open(state.rootBox());
        defer ui.close(root);
        for (state.revisions, 0..) |revision, row| {
            _ = ui.mount(Row, .{ .state = state, .row = @intCast(row), .revision = revision }, .{ .id = .index(row), .width = .fill });
        }
    }
};

// zlinter-disable-next-line declaration_naming - a view is a type zui makes instances of, though this one keeps no state
pub const Row = struct {
    pub const Props = struct { state: *const State, row: u32, revision: u32 };

    pub fn render(_: *Row, ui: *Ui, props: Props) !void {
        const state = props.state;
        const node = ui.open(state.rowBox());
        defer ui.close(node);
        state.declareCells(ui, props.row);
    }
};

/// The viewport `bench/scenes.md` asks for, at a scale of 1.
pub const window_options: zui.testing.Window.Options = .{ .size = .{ .w = 1920, .h = 1080 } };

/// Whether `records` are the grid's rectangles in paint order, each row and
/// then its cells, in the colors the state gives them. This is how a run
/// shows that the frame it timed painted the state it was given.
pub fn matches(state: *const State, records: []const zui.scene.Record) bool {
    const grid = state.grid;
    if (records.len != grid.rectangles()) return false;
    var next: usize = 0;
    for (0..grid.rows) |row| {
        if (!std.meta.eql(records[next].color, row_background)) return false;
        next += 1;
        for (0..grid.cells) |index| {
            if (!std.meta.eql(records[next].color, cellColor(row, index, state.versions[(row * grid.cells) + index]))) return false;
            next += 1;
        }
    }
    return true;
}

const testing = std.testing;
const Window = zui.testing.Window;
const FrameStats = Window.FrameStats;

fn expectScene(grid: Grid, style: Style, comptime View: type) !void {
    const gpa = testing.allocator;
    var state: State = try .init(gpa, grid, style);
    defer state.deinit(gpa);
    var window: Window = try .init(gpa, testing.io, View, .{ .state = &state }, window_options);
    defer window.deinit();
    try window.frame();

    try testing.expectEqual(grid.rectangles(), window.renderer.count());
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expect(matches(&state, records));
    // Every element is on screen.
    for (records) |record| {
        try testing.expect(record.rect.x >= 0 and record.rect.x + record.rect.w <= 1920);
        try testing.expect(record.rect.y >= 0 and record.rect.y + record.rect.h <= 1080);
        try testing.expect(record.rect.w > 0 and record.rect.h > 0);
    }
    const has_border = records[1].b[0] != 0;
    const has_round_corners = records[0].a[0] != 0 and records[1].a[0] != 0;
    try testing.expectEqual(style == .styled, has_border);
    try testing.expectEqual(style == .styled, has_round_corners);
}

test "the grid's scene holds 1,050 rectangles for small and 10,100 for large" {
    try testing.expectEqual(1050, Grid.small.rectangles());
    try testing.expectEqual(10100, Grid.large.rectangles());
    try testing.expectEqual(1051, Grid.small.elements());
    try testing.expectEqual(10101, Grid.large.elements());
    for ([_]Grid{ .small, .large }) |grid| {
        for ([_]Style{ .styled, .plain }) |style| {
            try expectScene(grid, style, Whole);
            try expectScene(grid, style, ByRow);
        }
    }
}

test "the first row and its first cells are where the scene's sizes put them" {
    const gpa = testing.allocator;
    var state: State = try .init(gpa, .small, .styled);
    defer state.deinit(gpa);
    var window: Window = try .init(gpa, testing.io, ByRow, .{ .state = &state }, window_options);
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);

    // The root's padding is 8, so a row is 1904 wide and a row's content
    // 1900. Ten cells of 48 and nineteen gaps of 2 leave 1382 for the ten
    // that grow, 138.2 each, with every edge on a whole pixel.
    try testing.expectEqual(zui.geometry.Rect{ .x = 8, .y = 8, .w = 1904, .h = 16 }, records[0].rect);
    try testing.expectEqual(zui.geometry.Rect{ .x = 10, .y = 10, .w = 138, .h = 12 }, records[1].rect);
    try testing.expectEqual(zui.geometry.Rect{ .x = 150, .y = 10, .w = 48, .h = 12 }, records[2].rect);
    try testing.expectEqual(zui.geometry.Rect{ .x = 8, .y = 26, .w = 1904, .h = 16 }, records[21].rect);
}

test "rebuild renders every view" {
    const gpa = testing.allocator;
    var state: State = try .init(gpa, .small, .styled);
    defer state.deinit(gpa);
    var window: Window = try .init(gpa, testing.io, Whole, .{ .state = &state }, window_options);
    defer window.deinit();
    for (0..3) |frame| {
        state.advance(.rebuild, frame);
        window.invalidate();
        try window.frame();
        try testing.expectEqual(window.core.by_key.count(), window.core.stats.views_rendered);
        try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .segments_painted = 1, .placements = 1 }, window.core.stats);
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expect(matches(&state, records));
    }
}

test "rebuild renders every view when each row is a view as well" {
    const gpa = testing.allocator;
    var state: State = try .init(gpa, .small, .styled);
    defer state.deinit(gpa);
    var window: Window = try .init(gpa, testing.io, ByRow, .{ .state = &state }, window_options);
    defer window.deinit();
    for (0..3) |frame| {
        state.advance(.rebuild, frame);
        window.invalidate();
        try window.frame();
        try testing.expectEqual(51, window.core.by_key.count());
        try testing.expectEqual(FrameStats{ .views_rendered = 51, .layouts = 51, .segments_painted = 51, .placements = 50 }, window.core.stats);
    }
}

test "one-cell renders the root and one row" {
    const gpa = testing.allocator;
    var state: State = try .init(gpa, .small, .styled);
    defer state.deinit(gpa);
    var window: Window = try .init(gpa, testing.io, ByRow, .{ .state = &state }, window_options);
    defer window.deinit();
    try window.frame();

    const segments = window.core.scene.segments.items;
    for ([_]usize{ 0, 1, 20, 999 }) |frame| {
        const generation = segments[1].generation;
        state.advance(.one_cell, frame);
        window.invalidate();
        try window.frame();
        try testing.expectEqual(FrameStats{ .views_rendered = 2, .layouts = 2, .segments_painted = 2, .placements = 50 }, window.core.stats);
        // Frames 0 and 1 change the first row, whose segment is the second.
        try testing.expectEqual(frame < 20, segments[1].generation != generation);
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expect(matches(&state, records));
    }
}
