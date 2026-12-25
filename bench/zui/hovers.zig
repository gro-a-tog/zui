//! The hovers scene of `bench/scenes.md`: a list of rows, each a view, whose
//! elements all have a transition at rest, and the pointer that goes from one
//! element to another, which restyles both and runs no body.
//!
//! - `rest`: between two notes, whose `:hover` rules show a mark and move
//!   nothing.
//! - `fade`: between two buttons that fade, with every frame of the fade.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Color = zui.geometry.Color;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

pub const rows = 40;
pub const buttons = 4;
/// The elements with a transition: each row and its buttons.
pub const moving = rows * (1 + buttons);
pub const notes = 2;
/// The rows of the buttons that `fade` goes between.
const faded_rows = [2]u32{ 12, 13 };

/// The frames of the screen in a second, by which each frame of a fade moves
/// the window's clock.
pub const rate = 60;
/// The frames after the pointer moved in which a fade of the sheet ends.
pub const fade_frames = 10;

pub const Variant = enum { rest, fade };

pub const source =
    \\.page { padding: 8px; gap: 4px }
    \\.note { height: 32px; border-radius: 8px; background-color: #ffffff }
    \\.note:hover { background-color: #e2e8f0 }
    \\.mark { width: 16px; height: 16px; background-color: #0f172a; opacity: 0 }
    \\.note:hover .mark { opacity: 1 }
    \\.row { flex-direction: row; gap: 4px; padding: 2px; border-radius: 8px; background-color: #f8fafc; transition: background-color 150ms ease }
    \\.button { width: 96px; height: 20px; border-radius: 6px; background-color: #cbd5e1; opacity: 0.8; transition: background-color 150ms ease, opacity 150ms ease }
    \\.button:hover { background-color: #3b82f6; opacity: 1 }
;

const note_hover: Color = .rgb(0xe2e8f0);
const button_hover: Color = .rgb(0x3b82f6);

/// The root view: the notes, and a view for each row.
pub const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("page")} });
        defer ui.close(page);
        for (0..notes) |_| {
            const note = ui.open(.{ .width = .fill, .classes = &.{.named("note")} });
            defer ui.close(note);
            ui.close(ui.open(.{ .classes = &.{.named("mark")} }));
        }
        for (0..rows) |index| _ = ui.mount(Row, .{}, .{ .id = .index(index), .width = .fill });
    }
};

pub const Row = struct {
    pub const Props = struct {};

    pub fn render(_: *Row, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .width = .fill, .classes = &.{.named("row")} });
        defer ui.close(row);
        for (0..buttons) |index| ui.close(ui.open(.{ .id = .index(index), .classes = &.{.named("button")} }));
    }
};

/// What `measure` saw: how the samples spread, what the frames of each did
/// together, and whether each ended with the look of a hover on the element
/// under the pointer alone.
pub const Measurement = struct {
    variant: Variant,
    frames: usize,
    warmup: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    looks_match: bool,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const time = measurement.time;
        const instructions = measurement.instructions;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"hovers\",\"size\":\"-\",\"variant\":\"{t}\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"elements\":{d},\"looks_match\":{}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}}}\n",
            .{
                measurement.variant,                             measurement.frames,                              measurement.warmup,
                time.median,                                     time.p10,                                        time.p90,
                time.min,                                        time.max,                                        if (instructions) |spread| spread.median else null,
                if (instructions) |spread| spread.min else null, if (instructions) |spread| spread.max else null, 1 + (2 * notes) + moving,
                measurement.looks_match,                         measurement.stats.views_rendered,                measurement.stats.layouts,
                measurement.stats.segments_painted,
            },
        );
    }
};

/// Measures `frames` moves of the pointer of `variant` with `meter` after
/// `warmup` more. A sample is the move and its frame, and for `fade` each
/// frame until the fade is over, with the clock moved and the window's frame
/// timers. It fails the program when a sample did other work than the first.
pub fn measure(gpa: std.mem.Allocator, io: Io, variant: Variant, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    const Window = zui.testing.Window;
    var window: Window = try .init(gpa, io, Page, .{}, .{ .has_damage = true, .size = .{ .w = 800, .h = 1300 }, .sheet = source });
    defer window.deinit();
    try window.frame();
    const scene = &window.core.scene;
    scene.damage.clear();

    // The page's tape holds the page, the notes, each with its mark, and the
    // slots of the rows.
    const slots = window.core.views.items(.tape)[0].nodes.items(.rect);
    var points: [2]zui.geometry.Point = undefined;
    for (&points, 0..) |*point, i| {
        const under = slots[if (variant == .rest) 1 + (2 * i) else 1 + (2 * notes) + faded_rows[i]];
        point.* = .{ .x = under.x + 40, .y = under.y + (under.h / 2) };
    }

    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, frames);
    var measured: ?Window.FrameStats = null;
    var looks_match = true;
    var tick: u64 = 0;
    for (0..warmup + frames) |frame| {
        const steps: usize = if (variant == .fade) fade_frames else 0;
        var stats: Window.FrameStats = .{};

        const mark = try meter.start();
        try window.dispatch(.{ .pointer_move = points[frame % 2] });
        try window.frame();
        scene.damage.clear();
        add(&stats, window.core.stats);
        for (0..steps) |_| {
            tick += 1;
            try window.runTimers(.fromNanoseconds(@intCast(tick * std.time.ns_per_s / rate)));
            try window.runFrameTimers();
            try window.frame();
            scene.damage.clear();
            add(&stats, window.core.stats);
        }
        const sample = try meter.stop(mark);

        if (zui.animation.isRunning(&scene.animations)) fail("{d} motions run on after sample {d} of {t}", .{ scene.animations.running, frame, variant });
        if (frame < warmup) continue;
        try samples.append(gpa, sample);
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a sample did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        if (!shows(records, variant, points[frame % 2])) looks_match = false;
    }
    if (window.core.styles.?.stats.alone < warmup + frames) fail("the pointer moved and restyled nothing", .{});
    return .{
        .variant = variant,
        .frames = frames,
        .warmup = warmup,
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = measured.?,
        .looks_match = looks_match,
    };
}

/// Adds what a frame did, `more`, to `stats`.
fn add(stats: *zui.testing.Window.FrameStats, more: zui.testing.Window.FrameStats) void {
    inline for (@typeInfo(zui.testing.Window.FrameStats).@"struct".field_names) |name| @field(stats, name) += @field(more, name);
}

/// Whether one record among `records` has the color of a hover of `variant`,
/// the one at `pointer`.
fn shows(records: []const zui.scene.Record, variant: Variant, pointer: zui.geometry.Point) bool {
    const color = if (variant == .rest) note_hover else button_hover;
    var found: usize = 0;
    for (records) |record| {
        if (record.kind != .quad or !std.meta.eql(record.color, color)) continue;
        const rect = record.rect;
        if (pointer.x < rect.x or pointer.x >= rect.x + rect.w or pointer.y < rect.y or pointer.y >= rect.y + rect.h) return false;
        found += 1;
    }
    return found == 1;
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

test "a hover runs no body and no layout, and a fade shows on the element under the pointer alone" {
    for (std.enums.values(Variant)) |variant| {
        const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
        const measurement = try measure(testing.allocator, testing.io, variant, 4, 2, meter);
        try testing.expect(measurement.looks_match);
        try testing.expectEqual(0, measurement.stats.views_rendered);
        try testing.expectEqual(0, measurement.stats.layouts);
    }
}
