//! The sheet scene of `bench/scenes.md`, written the way an app styles zui
//! from a sheet it reads while it runs: the large grid's 10,101 elements,
//! each row a view, declare classes and nothing else but the widths that
//! fill the window, and `source` gives them every size, gap, color, border
//! and corner.
//!
//! - `apply`: the sheet given to the grid that has none, and the frame
//!   after it, which restyles, lays out and paints every element.
//! - `class`: one cell gains or loses the class `on`, a different cell
//!   each frame, so the body of its row runs and the row's elements are
//!   matched and restyled again.
//! - `hover`: the pointer moves onto another cell, which a `:hover` rule
//!   colors, so its record takes the rule's look and nothing is restyled.
//!
//! The JSON printing follows `paragraph.zig`, and both take their samples
//! with `Samples.zig`.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Color = zui.geometry.Color;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

pub const rows = 100;
pub const cells = 100;

/// The sheet: layers, `!important`, `:nth-child()`, a descendant combinator
/// across views and a `:hover` rule, competing for every cell, as the sheets
/// of `.audit/probes/css-cascade/` do.
pub const source =
    \\@layer base, theme;
    \\@layer base {
    \\  .grid { padding: 8px; gap: 2px }
    \\  .row { padding: 1px; background-color: #202020; border-radius: 4px }
    \\  .cells { flex-direction: row; gap: 2px }
    \\  .cell { height: 6px; border: 1px solid #ffffff; border-radius: 3px; background-color: #e5e7eb }
    \\}
    \\@layer theme {
    \\  .c1 { background-color: #3b82f6 }
    \\  .c2 { background-color: #10b981 }
    \\  .c3 { background-color: #f59e0b }
    \\  .c4 { background-color: #b91c1c }
    \\}
    \\.cell:nth-child(2n+1) { flex-grow: 1 }
    \\.cell:nth-child(2n) { width: 8px }
    \\.row:nth-child(2n) .c5 { background-color: #8b5cf6 }
    \\.cell.hot { border-color: #111827 }
    \\.grid .row .c6 { background-color: #ec4899 !important }
    \\.cell.on { background-color: #ff0000 }
    \\.cell:hover { background-color: #ffff00 }
;

pub const row_background: Color = .rgb(0x202020);
pub const hover_color: Color = .rgb(0xffff00);

/// The background the sheet gives the cell at index `index` of row `row`,
/// with the class `on` or without it, as its cascade decides.
pub fn cellColor(row: usize, index: usize, is_on: bool) Color {
    const kind = index % 7;
    if (kind == 6) return .rgb(0xec4899);
    // The first row is the first child, so the second is the first that
    // `:nth-child(2n)` takes. Its rule is more specific than `.cell.on`.
    if (kind == 5 and row % 2 == 1) return .rgb(0x8b5cf6);
    if (is_on) return .rgb(0xff0000);
    return switch (kind) {
        1 => .rgb(0x3b82f6),
        2 => .rgb(0x10b981),
        3 => .rgb(0xf59e0b),
        4 => .rgb(0xb91c1c),
        else => .rgb(0xe5e7eb),
    };
}

/// What the app keeps: which cells hold the class `on`, and a number for
/// each row that goes up when one of its cells changes, which the row's
/// view takes in its props so that zui runs it again.
pub const State = struct {
    on: [rows * cells]bool = @splat(false),
    revisions: [rows]u32 = @splat(0),

    pub fn toggle(state: *State, cell: usize) void {
        state.on[cell] = !state.on[cell];
        state.revisions[cell / cells] +%= 1;
    }
};

/// The cell that `class` changes in frame `frame`, which steps through
/// rows and indices so that each frame changes another.
pub fn changedCell(frame: usize) usize {
    return (frame * 101) % (rows * cells);
}

/// The cell that `hover` moves the pointer onto in frame `frame`: one of
/// the first five kinds, which no rule more specific than the hover rule
/// colors.
pub fn hoveredCell(frame: usize) usize {
    var cell = (frame * 103) % (rows * cells);
    while ((cell % cells) % 7 >= 5) cell = (cell + 1) % (rows * cells);
    return cell;
}

/// The classes of each kind of cell: `c<kind>`, with `hot` and `on` or
/// without them.
const class_sets = sets: {
    @setEvalBranchQuota(20_000);
    var all: [7][2][2][]const zui.Tape.Class = undefined;
    for (0..7) |kind| {
        for (0..2) |hot| {
            for (0..2) |on| {
                const name = std.fmt.comptimePrint("c{d}", .{kind});
                const base = [_]zui.Tape.Class{ .named("cell"), .named(name) };
                const with_hot = if (hot == 1) base ++ [_]zui.Tape.Class{.named("hot")} else base;
                const final = if (on == 1) with_hot ++ [_]zui.Tape.Class{.named("on")} else with_hot;
                all[kind][hot][on] = &final;
            }
        }
    }
    break :sets all;
};

/// The root view: the grid, and a view for each row.
pub const Page = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("grid")} });
        defer ui.close(root);
        for (props.state.revisions, 0..) |revision, row| {
            _ = ui.mount(Row, .{ .state = props.state, .row = @intCast(row), .revision = revision }, .{
                .id = .index(row),
                .width = .fill,
                .classes = &.{.named("row")},
            });
        }
    }
};

pub const Row = struct {
    pub const Props = struct { state: *const State, row: u32, revision: u32 };

    pub fn render(_: *Row, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .width = .fill, .classes = &.{.named("cells")} });
        defer ui.close(box);
        for (0..cells) |index| {
            const is_hot = (index + props.row) % 10 == 0;
            const is_on = props.state.on[(props.row * cells) + index];
            ui.close(ui.open(.{ .classes = class_sets[index % 7][@intFromBool(is_hot)][@intFromBool(is_on)] }));
        }
    }
};

pub const Variant = enum { apply, class, hover };

/// The frames `zui-bench check` measures of `variant`, after a tenth as
/// many to warm up.
pub fn checkFrames(variant: Variant) usize {
    return switch (variant) {
        .apply => 20,
        .class => 100,
        .hover => 300,
    };
}

/// What `measure` saw: how the frames spread, what each did, and the scene
/// the last one left.
pub const Measurement = struct {
    variant: Variant,
    frames: usize,
    warmup: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    quads: usize,
    colors_match: bool,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const time = measurement.time;
        const instructions = measurement.instructions;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"sheet\",\"size\":\"large\",\"variant\":\"{t}\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"elements\":{d},\"quads\":{d},\"colors_match\":{}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}}}\n",
            .{
                measurement.variant,                             measurement.frames,                              measurement.warmup,
                time.median,                                     time.p10,                                        time.p90,
                time.min,                                        time.max,                                        if (instructions) |spread| spread.median else null,
                if (instructions) |spread| spread.min else null, if (instructions) |spread| spread.max else null, 1 + rows + (rows * cells),
                measurement.quads,                               measurement.colors_match,                        measurement.stats.views_rendered,
                measurement.stats.layouts,                       measurement.stats.segments_painted,
            },
        );
    }
};

/// Measures `frames` frames of `variant` with `meter` after `warmup` more.
/// It fails the program when a measured frame did other work than the
/// first, or the scene is not the one the state and the sheet describe.
pub fn measure(gpa: std.mem.Allocator, io: Io, variant: Variant, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    const Window = zui.testing.Window;
    const state = try gpa.create(State);
    defer gpa.destroy(state);
    state.* = .{};
    var window: Window = try .init(gpa, io, Page, .{ .state = state }, .{ .size = .{ .w = 1920, .h = 1080 }, .sheet = source });
    defer window.deinit();
    try window.frame();

    // Where the pointer goes onto each cell: the middle of its record, in
    // the first frame, which the hover moves nothing of.
    const centers = try gpa.alloc(zui.geometry.Point, rows * cells);
    defer gpa.free(centers);
    {
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        if (records.len != rows * (1 + cells)) fail("the styled grid holds {d} records", .{records.len});
        for (centers, 0..) |*center, cell| {
            const rect = records[((cell / cells) * (1 + cells)) + 1 + (cell % cells)].rect;
            center.* = .{ .x = rect.x + (rect.w / 2), .y = rect.y + (rect.h / 2) };
        }
    }

    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, frames);
    var measured: ?Window.FrameStats = null;
    for (0..warmup + frames) |frame| {
        switch (variant) {
            .apply => {
                try window.setSheet(null, null);
                try window.frame();
            },
            .class => {
                state.toggle(changedCell(frame));
                window.invalidate();
            },
            .hover => {},
        }

        const mark = try meter.start();
        switch (variant) {
            .apply => try window.setSheet(source, null),
            .class => {},
            .hover => try window.dispatch(.{ .pointer_move = centers[hoveredCell(frame)] }),
        }
        try window.frame();
        const sample = try meter.stop(mark);

        if (frame < warmup) continue;
        try samples.append(gpa, sample);
        const stats = window.core.stats;
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a measured frame did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
    }

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const hovered: ?usize = if (variant == .hover) hoveredCell(warmup + frames - 1) else null;
    return .{
        .variant = variant,
        .frames = frames,
        .warmup = warmup,
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = measured.?,
        .quads = records.len,
        .colors_match = matches(state, records, hovered),
    };
}

/// Whether `records` are each row's background and then its cells, in the
/// colors the sheet gives them, with the hover's on the cell `hovered`.
/// This is how a run shows that the frame it timed painted what the state
/// and the sheet say.
pub fn matches(state: *const State, records: []const zui.scene.Record, hovered: ?usize) bool {
    if (records.len != rows * (1 + cells)) return false;
    for (0..rows) |row| {
        const at = row * (1 + cells);
        if (records[at].kind != .quad or !std.meta.eql(records[at].color, row_background)) return false;
        for (0..cells) |index| {
            const cell = (row * cells) + index;
            const record = records[at + 1 + index];
            const color = if (hovered == cell) hover_color else cellColor(row, index, state.on[cell]);
            if (record.kind != .quad or !std.meta.eql(record.color, color)) return false;
            if (record.rect.h != 6 or record.rect.w <= 0) return false;
        }
    }
    return true;
}

fn fail(comptime format: []const u8, args: anytype) noreturn {
    std.debug.print("zui-bench: " ++ format ++ "\n", args);
    std.process.exit(1);
}

/// Runs `measure` with a meter that reads the clock, and `counter` when
/// there is one, and prints what it saw as one line of JSON.
pub fn run(gpa: std.mem.Allocator, io: Io, variant: Variant, frames: usize, warmup: usize, counter: ?Counter) !void {
    const measurement = try measure(gpa, io, variant, frames, warmup, try .init(io, counter, .{}));
    var buffer: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    try measurement.write(&stdout.interface);
    try stdout.interface.flush();
}

const testing = std.testing;

test "each variant paints the grid in the colors the sheet gives it, and only class runs a body" {
    const gpa = testing.allocator;
    for ([_]Variant{ .apply, .class, .hover }) |variant| {
        const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
        const measurement = try measure(gpa, testing.io, variant, 3, 1, meter);
        try testing.expect(measurement.colors_match);
        try testing.expectEqual(rows * (1 + cells), measurement.quads);
        try testing.expectEqual(@as(u32, if (variant == .class) 2 else 0), measurement.stats.views_rendered);
    }
}

test "the cells that class and hover pick differ from frame to frame, and hover leaves those a more specific rule colors" {
    for (0..200) |frame| {
        try testing.expect(changedCell(frame) != changedCell(frame + 1));
        try testing.expect(hoveredCell(frame) != hoveredCell(frame + 1));
        try testing.expect((hoveredCell(frame) % cells) % 7 < 5);
    }
}
