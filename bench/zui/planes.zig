//! The planes scene of `bench/scenes.md`: a list of rows in one view, each
//! with a mounted view inside, and the pointer that goes from one row to
//! another and back, which restyles both.
//!
//! - `flat`: no row can move.
//! - `rest`: every row has a transition of its transform, at rest.
//! - `move`: the row under the pointer moves, with every frame of the motion.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Color = zui.geometry.Color;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

pub const rows = 12;
/// The rows the pointer goes between.
const hovered = [2]u32{ 4, 5 };

/// The frames of the screen in a second, by which each frame of a motion
/// moves the window's clock.
pub const rate = 60;
/// The frames after the pointer moved in which a motion of the sheet ends.
pub const motion_frames = 10;

pub const Variant = enum { flat, rest, move };

const base =
    \\.list { padding: 8px; gap: 2px }
    \\.row { flex-direction: row; gap: 8px; height: 40px; padding: 4px; border: 1px solid transparent; border-radius: 8px; background-image: linear-gradient(180deg, #f8fafc80, #e2e8f080) }
    \\.row:hover { background-color: #3b82f6 }
    \\.face { width: 28px; height: 28px; border-radius: 14px; background-color: #0f172a }
    \\.mark { width: 60px; height: 12px; background-color: #64748b }
    \\.tail { flex-direction: row; gap: 4px }
    \\
;
const transition = ".row { transition: transform 160ms ease }\n";
const motion = ".row:hover { transform: translateY(-2px) }\n";

pub fn sourceOf(variant: Variant) []const u8 {
    return switch (variant) {
        .flat => base,
        .rest => base ++ transition,
        .move => base ++ transition ++ motion,
    };
}

const row_hover: Color = .rgb(0x3b82f6);

/// The root view, which declares every row.
pub const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const list = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("list")} });
        defer ui.close(list);
        for (0..rows) |index| {
            const row = ui.open(.{ .id = .index(index), .width = .fill, .classes = &.{.named("row")} });
            defer ui.close(row);
            _ = ui.mount(Face, .{}, .{ .id = .index(index) });
            for (0..2) |_| ui.close(ui.open(.{ .classes = &.{.named("mark")} }));
            const tail = ui.open(.{ .classes = &.{.named("tail")} });
            defer ui.close(tail);
            for (0..2) |_| ui.close(ui.open(.{ .classes = &.{.named("mark")} }));
        }
    }
};

pub const Face = struct {
    pub const Props = struct {};

    pub fn render(_: *Face, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .classes = &.{.named("face")} }));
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
            "{{\"lib\":\"zui\",\"scene\":\"planes\",\"size\":\"-\",\"variant\":\"{t}\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"elements\":{d},\"looks_match\":{}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}}}\n",
            .{
                measurement.variant,                             measurement.frames,                              measurement.warmup,
                time.median,                                     time.p10,                                        time.p90,
                time.min,                                        time.max,                                        if (instructions) |spread| spread.median else null,
                if (instructions) |spread| spread.min else null, if (instructions) |spread| spread.max else null, 1 + (rows * 7),
                measurement.looks_match,                         measurement.stats.views_rendered,                measurement.stats.layouts,
                measurement.stats.segments_painted,
            },
        );
    }
};

/// Measures `frames` ways of the pointer of `variant` to the other row and
/// back with `meter` after `warmup` more. A sample is both moves with all
/// their frames, since the two rows cost a little apart. It fails the program
/// when a motion runs on after its frames, and when a sample did other work
/// than the first.
pub fn measure(gpa: std.mem.Allocator, io: Io, variant: Variant, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    const Window = zui.testing.Window;
    var window: Window = try .init(gpa, io, Page, .{}, .{ .has_damage = true, .size = .{ .w = 480, .h = 640 }, .sheet = sourceOf(variant) });
    defer window.deinit();
    try window.frame();
    const scene = &window.core.scene;
    scene.damage.clear();
    var points: [2]zui.geometry.Point = undefined;
    for (&points, hovered) |*point, row| point.* = .{ .x = 400, .y = 8 + (@as(f32, @floatFromInt(row)) * 42) + 20 };

    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, frames);
    var measured: ?Window.FrameStats = null;
    var looks_match = true;
    var tick: u64 = 0;
    const steps: usize = if (variant == .move) motion_frames else 0;
    for (0..warmup + frames) |frame| {
        var stats: Window.FrameStats = .{};
        const mark = try meter.start();
        for (points) |point| {
            try window.dispatch(.{ .pointer_move = point });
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
        }
        const sample = try meter.stop(mark);

        if (zui.animation.isRunning(&scene.animations)) fail("{d} motions run on after sample {d} of {t}", .{ scene.animations.running, frame, variant });
        if (frame < warmup) continue;
        try samples.append(gpa, sample);
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a sample did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
        if (!shows(scene)) looks_match = false;
    }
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

/// Whether one record of the segments of `scene` has the color of a hover.
fn shows(scene: *const zui.scene.Scene) bool {
    var found: usize = 0;
    for (scene.segments.items) |segment| for (segment.records.items) |record| {
        if (record.kind == .quad and std.meta.eql(record.color, row_hover)) found += 1;
    };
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

test "a hover runs no body, and no layout where no row moves" {
    for (std.enums.values(Variant)) |variant| {
        const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
        const measurement = try measure(testing.allocator, testing.io, variant, 4, 2, meter);
        try testing.expect(measurement.looks_match);
        try testing.expectEqual(0, measurement.stats.views_rendered);
        if (variant != .move) try testing.expectEqual(0, measurement.stats.layouts);
    }
}
