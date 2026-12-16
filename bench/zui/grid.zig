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

    /// The height of the root's content and padding, which is what the
    /// scroll container of `scroll` holds.
    pub fn contentHeight(grid: Grid) f32 {
        const rows: f32 = @floatFromInt(grid.rows);
        return (2 * grid.root_pad) + (rows * (grid.cell_h + (2 * grid.row_pad))) + ((rows - 1) * grid.gap);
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
    /// As `rebuild`, and every cell shows its label.
    text,
    /// Nothing changes but how far a wheel scrolled the grid, which is in a
    /// scroll container half as high as the window.
    scroll,
};

/// The height of the scroll container of `scroll`: half the window, so that
/// either grid runs past its bottom edge.
pub const scroll_height = 540;

/// How far `scroll` scrolls the grid between two frames.
pub const scroll_step = 3;

/// Where the wheel of `scroll` turns: inside the scroll container.
pub const scroll_point: zui.geometry.Point = .{ .x = 960, .y = 270 };

/// How far `scroll` has scrolled the grid, and the next turn of the wheel.
pub const Scroller = struct {
    offset: f32 = 0,
    /// How far the grid scrolls at most.
    limit: f32,

    pub fn init(grid: Grid) Scroller {
        return .{ .limit = grid.contentHeight() - scroll_height };
    }

    /// The scroll that moves the grid on by `scroll_step`, or back to the
    /// top when that would pass the end.
    pub fn next(scroller: *Scroller) f32 {
        const to = if (scroller.offset + scroll_step > scroller.limit) 0 else scroller.offset + scroll_step;
        defer scroller.offset = to;
        return to - scroller.offset;
    }
};

/// How a cell's label looks: 10 pixels of the sans-serif font on a line of
/// 12, which is the height of a cell of the small grid.
pub const label_look: zui.style.Text = .{ .size = 10, .line_height = 12 };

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
    /// The label of every cell, row by row: `r<row>c<index>`. A label never
    /// changes, so the app formats each once and not in every frame, as the
    /// gpui side keeps a string for each.
    labels: []const []const u8,
    /// What `labels` point into.
    label_bytes: []const u8,

    pub fn init(gpa: std.mem.Allocator, grid: Grid, style: Style) std.mem.Allocator.Error!State {
        const versions = try gpa.alloc(u32, grid.rows * grid.cells);
        errdefer gpa.free(versions);
        const revisions = try gpa.alloc(u32, grid.rows);
        errdefer gpa.free(revisions);
        @memset(versions, 0);
        @memset(revisions, 0);

        var len: usize = 0;
        for (0..grid.rows) |row| {
            for (0..grid.cells) |index| len += std.fmt.count(label_format, .{ row, index });
        }
        const label_bytes = try gpa.alloc(u8, len);
        errdefer gpa.free(label_bytes);
        const labels = try gpa.alloc([]const u8, grid.rows * grid.cells);
        var rest = label_bytes;
        for (labels, 0..) |*label, cell| {
            label.* = std.mem.print(rest, label_format, .{ cell / grid.cells, cell % grid.cells }) catch unreachable;
            rest = rest[label.len..];
        }
        return .{ .grid = grid, .style = style, .versions = versions, .revisions = revisions, .labels = labels, .label_bytes = label_bytes };
    }

    pub fn deinit(state: *State, gpa: std.mem.Allocator) void {
        gpa.free(state.versions);
        gpa.free(state.revisions);
        gpa.free(state.labels);
        gpa.free(state.label_bytes);
        state.* = undefined;
    }

    const label_format = "r{d}c{d}";

    /// How many glyphs the labels have between them. Every byte of a label
    /// is one letter or digit.
    pub fn labelGlyphs(state: *const State) usize {
        return state.label_bytes.len;
    }

    /// Changes the state as `variant` says for frame number `frame`.
    pub fn advance(state: *State, variant: Variant, frame: usize) void {
        switch (variant) {
            .rebuild, .text => {
                @memset(state.versions, @intCast(frame));
                for (state.revisions) |*revision| revision.* +%= 1;
            },
            .one_cell => {
                const cell = frame % state.versions.len;
                state.versions[cell] += 1;
                state.revisions[cell / state.grid.cells] +%= 1;
            },
            // A scroll changes no state of the app's.
            .scroll => {},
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

    /// Declares the cells of `row`, each with its label inside it when
    /// `with_labels` says so. The choice is made at compile time, so that a
    /// grid with no text runs the code it ran before text existed.
    fn declareCells(state: *const State, ui: *Ui, row: usize, comptime with_labels: bool) void {
        const grid = state.grid;
        const versions = state.versions[row * grid.cells ..][0..grid.cells];
        const labels = state.labels[row * grid.cells ..][0..grid.cells];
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
            const node = ui.open(cell);
            if (with_labels) ui.write(labels[index], label_look);
            ui.close(node);
        }
    }
};

/// The whole grid in one view, for `rebuild`: when every cell changes in
/// every frame, a view for each row would only add the cost of mounting it.
pub const Whole = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Whole, ui: *Ui, props: Props) !void {
        const state = props.state;
        const root = ui.open(state.rootBox());
        defer ui.close(root);
        for (0..state.grid.rows) |row| {
            const node = ui.open(state.rowBox());
            defer ui.close(node);
            state.declareCells(ui, row, false);
        }
    }
};

/// The whole grid in one view with a label in every cell, for `text`.
pub const Labelled = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Labelled, ui: *Ui, props: Props) !void {
        const state = props.state;
        const root = ui.open(state.rootBox());
        defer ui.close(root);
        for (0..state.grid.rows) |row| {
            const node = ui.open(state.rowBox());
            defer ui.close(node);
            state.declareCells(ui, row, true);
        }
    }
};

/// The grid with a view for each row, for `one_cell`: zui keeps every row
/// whose revision did not change.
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

pub const Row = struct {
    pub const Props = struct { state: *const State, row: u32, revision: u32 };

    pub fn render(_: *Row, ui: *Ui, props: Props) !void {
        const state = props.state;
        const node = ui.open(state.rowBox());
        defer ui.close(node);
        state.declareCells(ui, props.row, false);
    }
};

/// The whole grid in a scroll container of `scroll_height`, in one view, for
/// `scroll`. The rows are the root's children in the other variants, and
/// here they are the container's, with the root's padding and gap.
pub const Scrolled = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Scrolled, ui: *Ui, props: Props) !void {
        const state = props.state;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        var box = state.rootBox();
        box.id = .named("grid");
        box.height = .{ .fixed = scroll_height };
        const list = ui.scroll(box);
        defer ui.close(list);
        // `bench/scenes.md` has the container paint nothing, as gpui's
        // draws no scrollbar.
        ui.styleScrollbar(.{ .width = .none });
        for (0..state.grid.rows) |row| {
            const node = ui.open(state.rowBox());
            defer ui.close(node);
            state.declareCells(ui, row, false);
        }
    }
};

/// The viewport `bench/scenes.md` asks for, at a scale of 1.
pub const window_options: zui.testing.Window.Options = .{ .size = .{ .w = 1920, .h = 1080 } };

/// How many pixels left of its cell's painted edge a glyph's bitmap may
/// start. Paint rounds a quad's edge to the nearest pixel, and puts a
/// bitmap at the whole pixel under its pen with the rest of the pen in the
/// bitmap's quarter-pixel phase. So a label on the fractional edge of a cell
/// with no border has its bitmap a pixel left of the cell's background,
/// with its ink where layout put the cell's edge.
pub const glyph_slack = 1;

/// Whether `records` are the grid's rectangles in paint order, each row and
/// then its cells, in the colors the state gives them, and nothing else.
/// With `with_labels`, each cell is followed by one glyph inside it, within
/// `glyph_slack` on the left, for each byte of its label. This is how a run
/// shows that the frame it timed painted the state it was given.
pub fn matches(state: *const State, records: []const zui.scene.Record, with_labels: bool) bool {
    const grid = state.grid;
    var next: usize = 0;
    for (0..grid.rows) |row| {
        if (next == records.len or records[next].kind != .quad) return false;
        if (!std.meta.eql(records[next].color, row_background)) return false;
        next += 1;
        for (0..grid.cells) |index| {
            if (next == records.len or records[next].kind != .quad) return false;
            const cell = records[next];
            if (!std.meta.eql(cell.color, cellColor(row, index, state.versions[(row * grid.cells) + index]))) return false;
            next += 1;
            if (!with_labels) continue;
            for (state.labels[(row * grid.cells) + index]) |_| {
                if (next == records.len or records[next].kind != .glyph) return false;
                const glyph = records[next].rect;
                if (glyph.x + glyph_slack < cell.rect.x or glyph.x + glyph.w > cell.rect.x + cell.rect.w) return false;
                if (glyph.y < cell.rect.y or glyph.y + glyph.h > cell.rect.y + cell.rect.h) return false;
                next += 1;
            }
        }
    }
    return next == records.len;
}

/// How many of `records` are of `kind`.
pub fn countOf(records: []const zui.scene.Record, kind: zui.scene.Record.Kind) usize {
    var count: usize = 0;
    for (records) |record| count += @intFromBool(record.kind == kind);
    return count;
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
    try testing.expect(matches(&state, records, false));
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
        try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .elements_laid_out = 1051, .segments_painted = 1, .placements = 1 }, window.core.stats);
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expect(matches(&state, records, false));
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
        try testing.expectEqual(FrameStats{ .views_rendered = 51, .layouts = 51, .elements_laid_out = 1101, .segments_painted = 51, .placements = 50 }, window.core.stats);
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
        try testing.expectEqual(FrameStats{ .views_rendered = 2, .layouts = 2, .elements_laid_out = 72, .segments_painted = 2, .placements = 50 }, window.core.stats);
        // Frames 0 and 1 change the first row, whose segment is the second.
        try testing.expectEqual(frame < 20, segments[1].generation != generation);
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expect(matches(&state, records, false));
    }
}

test "text shows a label in every cell, 5,300 glyphs in all, and a warm frame asks the text stack nothing" {
    const gpa = testing.allocator;
    var state: State = try .init(gpa, .small, .styled);
    defer state.deinit(gpa);
    try testing.expectEqualStrings("r0c0", state.labels[0]);
    try testing.expectEqualStrings("r12c7", state.labels[(12 * 20) + 7]);
    try testing.expectEqualStrings("r49c19", state.labels[999]);
    try testing.expectEqual(5300, state.labelGlyphs());

    var window: Window = try .init(gpa, testing.io, Labelled, .{ .state = &state }, window_options);
    defer window.deinit();
    for (0..3) |frame| {
        const stack = window.text.stack;
        const lookups = window.text.atlas.lookups;
        state.advance(.text, frame);
        window.invalidate();
        try window.frame();
        try testing.expectEqual(FrameStats{ .views_rendered = 1, .layouts = 1, .elements_laid_out = 2051, .segments_painted = 1, .placements = 1 }, window.core.stats);

        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expect(matches(&state, records, true));
        try testing.expect(!matches(&state, records, false));
        try testing.expectEqual(Grid.small.rectangles(), countOf(records, .quad));
        try testing.expectEqual(5300, countOf(records, .glyph));
        if (frame == 0) {
            // A thousand labels, and the twelve glyphs they are made of,
            // each at the four quarters of a pixel, since a cell that
            // grows is 138.2 wide and the label in the next cell starts
            // that far off a pixel.
            try testing.expectEqual(1000, window.text.stack.shape_calls);
            try testing.expectEqual(4 * 12, window.text.stack.rasterize_calls);
        } else {
            try testing.expectEqual(stack, window.text.stack);
            try testing.expectEqual(lookups, window.text.atlas.lookups);
        }
    }

    // A label starts inside its cell's border, and its glyphs are the
    // stack's boxes of 5 by 8 on a baseline 8.5 below its top, half of
    // the pixel of leading above the text, which paint rounds down.
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expectEqual(zui.geometry.Rect{ .x = 10, .y = 10, .w = 138, .h = 12 }, records[1].rect);
    try testing.expectEqual(zui.geometry.Rect{ .x = 11, .y = 12, .w = 5, .h = 8 }, records[2].rect);
    try testing.expectEqual(zui.geometry.Rect{ .x = 26, .y = 12, .w = 5, .h = 8 }, records[5].rect);
    const tape = &window.core.views.items(.tape)[0];
    try testing.expectEqual(zui.geometry.Rect{ .x = 11, .y = 11, .w = 20, .h = 12 }, tape.nodes.items(.rect)[3]);
}

test "a label in a cell with no border lies in its cell to the pixel under its pen" {
    const gpa = testing.allocator;
    var state: State = try .init(gpa, .small, .plain);
    defer state.deinit(gpa);
    var window: Window = try .init(gpa, testing.io, Labelled, .{ .state = &state }, window_options);
    defer window.deinit();
    try window.frame();

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    try testing.expect(matches(&state, records, true));
    // The sixth cell starts at 530.6, after three cells of 138.2, two of
    // 48 and five gaps of 2 from the 10 of the root's and the row's
    // padding. Its background is painted from 531, and the bitmap of the
    // first glyph of its label from 530, with the pen's 0.6 in its phase.
    // The five labels before it are four glyphs each.
    const cell = 1 + (5 * 5);
    try testing.expectEqual(531, records[cell].rect.x);
    try testing.expectEqual(530, records[cell + 1].rect.x);
}

test "scroll moves the grid in its container, and renders, lays out and paints nothing" {
    const gpa = testing.allocator;
    for ([_]Grid{ .small, .large }) |grid| {
        var state: State = try .init(gpa, grid, .styled);
        defer state.deinit(gpa);
        var window: Window = try .init(gpa, testing.io, Scrolled, .{ .state = &state }, window_options);
        defer window.deinit();
        try window.frame();
        const first = try window.renderer.records(gpa);
        defer gpa.free(first);
        try testing.expect(matches(&state, first, false));

        var scroller: Scroller = .init(grid);
        // Far enough to pass the end once and start again from the top.
        const turns: usize = @intFromFloat(@ceil(scroller.limit / scroll_step) + 2);
        var went_back = false;
        for (0..turns) |_| {
            try window.dispatch(.{ .scroll = .{ .position = scroll_point, .delta = .{ .y = scroller.next() } } });
            try window.frame();
            try testing.expectEqual(0, window.core.stats.views_rendered);
            try testing.expectEqual(0, window.core.stats.layouts);
            try testing.expectEqual(0, window.core.stats.segments_painted);
            const records = try window.renderer.records(gpa);
            defer gpa.free(records);
            try testing.expect(matches(&state, records, false));
            // The first row moved up by the offset, from the container's
            // padding at y = 8.
            try testing.expectEqual(grid.root_pad - scroller.offset, records[0].rect.y);
            if (scroller.offset == 0) went_back = true;
        }
        try testing.expect(went_back);
        try testing.expectEqual(1 + turns, window.renderer.draws);
    }
}
