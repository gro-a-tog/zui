//! The table scene of `bench/scenes.md`, written the way an app uses zui: a
//! virtual list of 100,000 rows of five cells, each row a view, scrolled by
//! a wheel a little in every frame.
//!
//! Most frames move the list's offset inside the rows it declared, and run
//! no body. Every few frames the offset leaves that margin, and the table's
//! body runs and mounts the rows around it. The two kinds of frame cost
//! different amounts, so `run` times and reports each kind apart.
//!
//! The JSON printing and the percentiles follow `main.zig`, which runs the
//! grid scene the same way.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Color = zui.geometry.Color;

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

/// One kind of frame's samples, and what the first of them did.
const Kind = struct {
    samples: std.ArrayList(u64) = .empty,
    views_rendered: u32 = 0,
    layouts: u32 = 0,
    segments_painted: u32 = 0,
    placements: u32 = 0,

    fn add(kind: *Kind, gpa: std.mem.Allocator, sample: u64, stats: zui.testing.Window.FrameStats) !void {
        try kind.samples.append(gpa, sample);
        // A frame that leaves the margin brings in eight or nine rows, so
        // the most of each count is what is kept.
        kind.views_rendered = @max(kind.views_rendered, stats.views_rendered);
        kind.layouts = @max(kind.layouts, stats.layouts);
        kind.segments_painted = @max(kind.segments_painted, stats.segments_painted);
        kind.placements = @max(kind.placements, stats.placements);
    }

    fn write(kind: *Kind, writer: *Io.Writer, name: []const u8) !void {
        const sorted = kind.samples.items;
        std.mem.sort(u64, sorted, {}, std.sort.asc(u64));
        try writer.print(
            "\"{s}\":{{\"frames\":{d},\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"views_rendered_most\":{d},\"layouts_most\":{d},\"segments_painted_most\":{d},\"placements_most\":{d}}}",
            .{
                name,                   sorted.len,             percentile(sorted, 50),
                percentile(sorted, 10), percentile(sorted, 90), sorted[0],
                sorted[sorted.len - 1], kind.views_rendered,    kind.layouts,
                kind.segments_painted,  kind.placements,
            },
        );
    }
};

/// The sample below which `percent` of the sorted samples fall, as the gpui
/// side computes it.
pub fn percentile(sorted: []const u64, percent: usize) u64 {
    return sorted[@max(std.math.divCeil(usize, sorted.len * percent, 100) catch unreachable, 1) - 1];
}

/// Times `frames` frames after `warmup` more, each a turn of the wheel and
/// the frame that follows, and prints one JSON object with the frames that
/// stayed inside the margin and those that left it apart.
pub fn run(gpa: std.mem.Allocator, io: Io, frames: usize, warmup: usize) !void {
    const Window = zui.testing.Window;
    var window: Window = try .init(gpa, io, Table, .{}, .{ .size = .{ .w = 1920, .h = 1080 } });
    defer window.deinit();
    try window.frame();

    var inside: Kind = .{};
    defer inside.samples.deinit(gpa);
    var past: Kind = .{};
    defer past.samples.deinit(gpa);
    try inside.samples.ensureTotalCapacity(gpa, frames);
    try past.samples.ensureTotalCapacity(gpa, frames);

    var scroller: Scroller = .{};
    for (0..warmup + frames) |frame| {
        const turn: zui.input.Event = .{ .scroll = .{ .position = scroll_point, .delta = .{ .y = scroller.next() } } };
        const start = Io.Clock.awake.now(io);
        try window.dispatch(turn);
        try window.frame();
        const elapsed = start.durationTo(Io.Clock.awake.now(io));
        if (frame < warmup) continue;
        const stats = window.core.stats;
        const kind = if (stats.views_rendered == 0) &inside else &past;
        try kind.add(gpa, @intCast(elapsed.toNanoseconds()), stats);
    }
    if (inside.samples.items.len == 0 or past.samples.items.len == 0) {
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

    var buffer: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    const out = &stdout.interface;
    try out.print("{{\"lib\":\"zui\",\"scene\":\"table\",\"rows\":{d},\"cells\":{d},\"frames\":{d},\"warmup\":{d},\"offset\":{d},\"rows_declared\":{d},\"views\":{d},\"quads\":{d},", .{
        rows,
        cells,
        frames,
        warmup,
        scroller.offset,
        list.rows.end - list.rows.first,
        window.core.by_key.count(),
        records.len,
    });
    try inside.write(out, "inside");
    try out.writeByte(',');
    try past.write(out, "past");
    try out.writeAll("}\n");
    try out.flush();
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
