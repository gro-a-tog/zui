//! The table scene of `bench/scenes.md`, written the way an app uses zui: a
//! virtual list of 100,000 rows of five cells, each row a view, scrolled by
//! a wheel a little in every frame.
//!
//! Most frames move the list's offset inside the rows it declared, and run
//! no body. Every few frames the offset leaves that margin, and the table's
//! body runs and mounts the rows around it. The two kinds of frame cost
//! different amounts, so `run` times and reports each kind apart.
//!
//! The JSON printing follows `main.zig`, which runs the grid scene the same
//! way, and both take their samples with `Samples.zig`.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Color = zui.geometry.Color;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

/// The sizes `bench/scenes.md` gives the table.
pub const rows = 100_000;
pub const cells = 5;
pub const row_height = 24;
pub const row_pad = 2;
pub const gap = 2;
/// How many rows zui declares past each edge of what shows, beyond the one
/// for the keyboard. A scene leaves this to each library.
pub const overscan = 8;

/// How far the wheel scrolls the table between two frames.
pub const scroll_step = 40;

/// Where the wheel turns: the middle of the window, inside the list.
pub const scroll_point: zui.geometry.Point = .{ .x = 960, .y = 540 };

/// The backgrounds of even and odd rows.
pub const even_row: Color = .rgb(0x202020);
pub const odd_row: Color = .rgb(0x262626);

/// The color of the cell at `row` and `index`.
pub fn cellColor(row: usize, index: usize) Color {
    return .rgb(@truncate((row * 31) + (index * 17)));
}

/// How far the table has scrolled, and the next turn of the wheel.
pub const Scroller = struct {
    offset: f32 = 0,
    /// How far the table scrolls at most: every row less the window.
    limit: f32 = (rows * row_height) - 1080,

    /// The scroll that moves the table on by `scroll_step`, or back to the
    /// top when that would pass the end.
    pub fn next(scroller: *Scroller) f32 {
        const to = if (scroller.offset + scroll_step > scroller.limit) 0 else scroller.offset + scroll_step;
        defer scroller.offset = to;
        return to - scroller.offset;
    }
};

/// The root view: a list that fills the window, and a view for each row it
/// declares. A row reads nothing through a pointer, so its index is all its
/// props.
pub const Table = struct {
    pub const Props = struct {};

    pub fn render(_: *Table, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const list = ui.scrollList(.named("table"), .{ .count = rows, .row_height = row_height, .overscan = overscan });
        defer ui.close(list.node);
        // `bench/scenes.md` has the list paint nothing but its rows, as
        // gpui's `uniform_list` draws no scrollbar.
        ui.styleScrollbar(.{ .width = .none });
        for (list.first..list.end) |row| {
            _ = ui.mount(Row, .{ .row = @intCast(row) }, .{ .id = .index(row), .width = .fill, .height = .{ .fixed = row_height } });
        }
    }
};

pub const Row = struct {
    pub const Props = struct { row: u32 };

    pub fn render(_: *Row, ui: *Ui, props: Props) !void {
        const node = ui.open(.{
            .direction = .row,
            .width = .fill,
            .height = .fill,
            .padding = .all(row_pad),
            .gap = gap,
            .background = if (props.row % 2 == 0) even_row else odd_row,
        });
        defer ui.close(node);
        for (0..cells) |index| {
            ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = row_height - (2 * row_pad) }, .background = cellColor(props.row, index) }));
        }
    }
};

/// Whether `records` are the rows that show in a window 1080 high when the
/// list is scrolled down by `offset`, in paint order, each row and then its
/// cells, in their colors and at their places. The rows declared past the
/// window's edges are not placed. This is how a run shows that the frame it
/// timed painted the rows the offset shows.
pub fn matches(records: []const zui.scene.Record, offset: f32) bool {
    const first: usize = @trunc(@floor(offset / row_height));
    const end: usize = @min(@as(usize, @trunc(@ceil((offset + 1080) / row_height))), rows);
    if (records.len != (end - first) * (1 + cells)) return false;
    for (first..end, 0..) |row, i| {
        const at = records[i * (1 + cells) ..][0 .. 1 + cells];
        if (!std.meta.eql(at[0].color, if (row % 2 == 0) even_row else odd_row)) return false;
        const top = (@as(f32, @floatFromInt(row)) * row_height) - offset;
        if (at[0].rect.y != top or at[0].rect.h != row_height) return false;
        for (at[1..], 0..) |cell, index| {
            if (!std.meta.eql(cell.color, cellColor(row, index))) return false;
            if (cell.rect.y != top + row_pad) return false;
        }
    }
    return true;
}

/// One kind of frame's samples, and the most of each thing its frames did.
pub const Kind = struct {
    samples: Samples = .{},
    views_rendered: u32 = 0,
    layouts: u32 = 0,
    segments_painted: u32 = 0,
    placements: u32 = 0,

    fn deinit(kind: *Kind, gpa: std.mem.Allocator) void {
        kind.samples.deinit(gpa);
    }

    fn add(kind: *Kind, gpa: std.mem.Allocator, sample: Samples.Sample, stats: zui.testing.Window.FrameStats) !void {
        try kind.samples.append(gpa, sample);
        // A frame that leaves the margin brings in eight or nine rows, so
        // the most of each count is what is kept.
        kind.views_rendered = @max(kind.views_rendered, stats.views_rendered);
        kind.layouts = @max(kind.layouts, stats.layouts);
        kind.segments_painted = @max(kind.segments_painted, stats.segments_painted);
        kind.placements = @max(kind.placements, stats.placements);
    }

    fn write(kind: *Kind, writer: *Io.Writer, name: []const u8) !void {
        const time = kind.samples.time();
        const instructions = kind.samples.instructionSpread();
        try writer.print(
            "\"{s}\":{{\"frames\":{d},\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"views_rendered_most\":{d},\"layouts_most\":{d},\"segments_painted_most\":{d},\"placements_most\":{d}}}",
            .{
                name,                                            kind.samples.ns.items.len,                          time.median,
                time.p10,                                        time.p90,                                           time.min,
                time.max,                                        if (instructions) |spread| spread.median else null, if (instructions) |spread| spread.min else null,
                if (instructions) |spread| spread.max else null, kind.views_rendered,                                kind.layouts,
                kind.segments_painted,                           kind.placements,
            },
        );
    }
};

/// What `measure` saw: the frames that stayed inside the margin and those
/// that left it, apart, and the scene the last frame left.
pub const Measurement = struct {
    frames: usize,
    warmup: usize,
    offset: f32,
    rows_declared: usize,
    views: usize,
    quads: usize,
    inside: Kind,
    past: Kind,

    pub fn deinit(measurement: *Measurement, gpa: std.mem.Allocator) void {
        measurement.inside.deinit(gpa);
        measurement.past.deinit(gpa);
        measurement.* = undefined;
    }

    /// Prints the measurement as one line of JSON.
    pub fn write(measurement: *Measurement, out: *Io.Writer) !void {
        try out.print("{{\"lib\":\"zui\",\"scene\":\"table\",\"rows\":{d},\"cells\":{d},\"frames\":{d},\"warmup\":{d},\"offset\":{d},\"rows_declared\":{d},\"views\":{d},\"quads\":{d},", .{
            rows,
            cells,
            measurement.frames,
            measurement.warmup,
            measurement.offset,
            measurement.rows_declared,
            measurement.views,
            measurement.quads,
        });
        try measurement.inside.write(out, "inside");
        try out.writeByte(',');
        try measurement.past.write(out, "past");
        try out.writeAll("}\n");
    }
};

/// Measures `frames` frames with `meter` after `warmup` more, each a turn of
/// the wheel and the frame that follows. It keeps the frames that stayed
/// inside the margin and those that left it apart.
pub fn measure(gpa: std.mem.Allocator, io: Io, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    const Window = zui.testing.Window;
    var window: Window = try .init(gpa, io, Table, .{}, .{ .size = .{ .w = 1920, .h = 1080 } });
    defer window.deinit();
    try window.frame();

    var inside: Kind = .{};
    errdefer inside.deinit(gpa);
    var past: Kind = .{};
    errdefer past.deinit(gpa);
    try inside.samples.ensureTotalCapacity(gpa, frames);
    try past.samples.ensureTotalCapacity(gpa, frames);

    var scroller: Scroller = .{};
    for (0..warmup + frames) |frame| {
        const turn: zui.input.Event = .{ .scroll = .{ .position = scroll_point, .delta = .{ .y = scroller.next() } } };
        const mark = try meter.start();
        try window.dispatch(turn);
        try window.frame();
        const sample = try meter.stop(mark);
        if (frame < warmup) continue;
        const stats = window.core.stats;
        const kind = if (stats.views_rendered == 0) &inside else &past;
        try kind.add(gpa, sample, stats);
    }
    if (inside.samples.ns.items.len == 0 or past.samples.ns.items.len == 0) {
        std.debug.print("zui-bench: the table's frames were all of one kind\n", .{});
        std.process.exit(1);
    }

    const list = window.core.views.items(.tape)[0].clips.items[0].list.?;
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    if (!matches(records, scroller.offset)) {
        std.debug.print("zui-bench: the table's scene does not show the rows at {d}\n", .{scroller.offset});
        std.process.exit(1);
    }
    return .{
        .frames = frames,
        .warmup = warmup,
        .offset = scroller.offset,
        .rows_declared = list.rows.end - list.rows.first,
        .views = window.core.by_key.count(),
        .quads = records.len,
        .inside = inside,
        .past = past,
    };
}

/// Runs `measure` with a meter that reads the clock, and `counter` when
/// there is one, and prints what it saw as one line of JSON.
pub fn run(gpa: std.mem.Allocator, io: Io, frames: usize, warmup: usize, counter: ?Counter) !void {
    var measurement = try measure(gpa, io, frames, warmup, try .init(io, counter, .{}));
    defer measurement.deinit(gpa);
    var buffer: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    try measurement.write(&stdout.interface);
    try stdout.interface.flush();
}

const testing = std.testing;

test "the table shows the rows its offset reaches, and runs a body only when a scroll leaves the margin" {
    const gpa = testing.allocator;
    var window: zui.testing.Window = try .init(gpa, testing.io, Table, .{}, .{ .size = .{ .w = 1920, .h = 1080 } });
    defer window.deinit();
    try window.frame();

    var scroller: Scroller = .{};
    var inside: u32 = 0;
    var past: u32 = 0;
    var declared = window.core.views.items(.tape)[0].clips.items[0].list.?.rows;
    for (0..200) |_| {
        try window.dispatch(.{ .scroll = .{ .position = scroll_point, .delta = .{ .y = scroller.next() } } });
        try window.frame();
        const stats = window.core.stats;
        const list = window.core.views.items(.tape)[0].clips.items[0].list.?;
        if (stats.views_rendered == 0) {
            inside += 1;
            try testing.expectEqual(0, stats.layouts);
            try testing.expectEqual(0, stats.segments_painted);
            try testing.expectEqual(declared, list.rows);
        } else {
            past += 1;
            // The table, and the rows that came in at the bottom.
            try testing.expectEqual(1 + list.rows.end - declared.end, stats.views_rendered);
            declared = list.rows;
        }
        // 45 rows show, or 46 when the top one is cut, and the list declares
        // nine more on each side, fewer at the top.
        try testing.expect(list.rows.end - list.rows.first <= 46 + 18);
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        try testing.expect(matches(records, scroller.offset));
    }
    // After a frame that leaves the margin, nine rows stand past the edge,
    // and the scroll leaves the margin again once the one past the edge is
    // not declared: after 216 pixels, which is six turns of 40, or five at
    // the first.
    try testing.expectEqual(167, inside);
    try testing.expectEqual(33, past);
}

test "the table's scroller goes back to the top once it would pass the end" {
    var scroller: Scroller = .{ .offset = (rows * row_height) - 1080 - 30 };
    try testing.expectEqual(-scroller.offset, scroller.next());
    try testing.expectEqual(0, scroller.offset);
    try testing.expectEqual(scroll_step, scroller.next());
}
