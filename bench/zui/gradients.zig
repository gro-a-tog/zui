//! The gradients scene of `bench/scenes.md`: a hundred dots, each a radial
//! gradient whose radius a registered custom property `--r` sizes, and a
//! transition of `--r` that the sheet starts once, so that every frame
//! moves the window's clock and restyles each dot from the sheet with no
//! body run.
//!
//! The page takes the class `on` before the first frame measured, which
//! moves `--r` from `from` to `to` over `seconds` of the window's clock,
//! and each frame moves the clock by a second. The radius of frame `f`
//! after the change is `from + (to - from) * f / seconds`.
//!
//! The JSON printing follows `sheet.zig`, and both take their samples with
//! `Samples.zig`.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

pub const dots = 100;
/// The radius in pixels before the change and after it.
pub const from = 8;
pub const to = 48;
/// How long the transition runs, in seconds of the window's clock, which
/// each frame moves by one: longer than the frames of any run.
pub const seconds = 1000;
/// How many colors the dots take in turn.
pub const tints = [_][]const u8{ "#3b82f6", "#10b981", "#f59e0b", "#b91c1c", "#8b5cf6" };

/// The sheet: each tint's gradient reads `--r`, which a transition moves.
pub const source =
    \\@property --r { syntax: "<length>"; inherits: false; initial-value: 8px }
    \\.page { flex-direction: row; flex-wrap: wrap; padding: 8px; gap: 8px }
    \\.dot { width: 96px; height: 96px; --r: 8px; transition: --r 1000s linear }
    \\.on .dot { --r: 48px }
    \\.t0 { background-image: radial-gradient(circle var(--r) at 50% 50%, #3b82f6, transparent) }
    \\.t1 { background-image: radial-gradient(circle var(--r) at 50% 50%, #10b981, transparent) }
    \\.t2 { background-image: radial-gradient(circle var(--r) at 50% 50%, #f59e0b, transparent) }
    \\.t3 { background-image: radial-gradient(circle var(--r) at 50% 50%, #b91c1c, transparent) }
    \\.t4 { background-image: radial-gradient(circle var(--r) at 50% 50%, #8b5cf6, transparent) }
;

/// The classes of each dot, by its tint.
const dot_classes = classes: {
    var all: [tints.len][]const zui.Tape.Class = undefined;
    for (0..tints.len) |tint| {
        const set = [_]zui.Tape.Class{ .named("dot"), .named(std.fmt.comptimePrint("t{d}", .{tint})) };
        all[tint] = &set;
    }
    break :classes all;
};

/// The root view: the page, and the dots inside it.
pub const Page = struct {
    pub const Props = struct { is_on: *const bool };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const classes: []const zui.Tape.Class = if (props.is_on.*) &.{ .named("page"), .named("on") } else &.{.named("page")};
        const page = ui.open(.{ .width = .fill, .height = .fill, .classes = classes });
        defer ui.close(page);
        for (0..dots) |dot| ui.close(ui.open(.{ .classes = dot_classes[dot % tints.len] }));
    }
};

/// The radius that frame `frame` after the change shows.
pub fn radiusAt(frame: usize) f32 {
    const progress = @as(f32, @floatFromInt(frame)) / seconds;
    return from + ((to - from) * progress);
}

/// What `measure` saw: how the frames spread, what each did, and whether
/// the last showed the radius it should.
pub const Measurement = struct {
    frames: usize,
    warmup: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    radius: f32,
    radius_matches: bool,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const time = measurement.time;
        const instructions = measurement.instructions;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"gradients\",\"size\":\"-\",\"variant\":\"radius\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"elements\":{d},\"radius\":{d},\"radius_matches\":{}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}}}\n",
            .{
                measurement.frames,                              measurement.warmup,                                 time.median,
                time.p10,                                        time.p90,                                           time.min,
                time.max,                                        if (instructions) |spread| spread.median else null, if (instructions) |spread| spread.min else null,
                if (instructions) |spread| spread.max else null, 1 + dots,                                           measurement.radius,
                measurement.radius_matches,                      measurement.stats.views_rendered,                   measurement.stats.layouts,
                measurement.stats.segments_painted,
            },
        );
    }
};

/// Measures `frames` frames with `meter` after `warmup` more. A sample is
/// what the platform does at a frame: the clock moved by a second, the
/// window's frame timers, and the frame. It fails the program when a
/// measured frame did other work than the first, or the last frame's dots
/// show another radius than the transition's.
pub fn measure(gpa: std.mem.Allocator, io: Io, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    if (warmup + frames > seconds) fail("{d} frames run past the transition of {d} seconds", .{ warmup + frames, seconds });
    const Window = zui.testing.Window;
    var is_on = false;
    var window: Window = try .init(gpa, io, Page, .{ .is_on = &is_on }, .{ .size = .{ .w = 1920, .h = 1080 }, .sheet = source });
    defer window.deinit();
    try window.frame();
    // The change that starts the transition, at the clock's start.
    is_on = true;
    window.invalidate();
    try window.frame();

    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, frames);
    var measured: ?Window.FrameStats = null;
    for (1..warmup + frames + 1) |frame| {
        const now: Io.Timestamp = .fromNanoseconds(@intCast(frame * std.time.ns_per_s));
        const mark = try meter.start();
        try window.runTimers(now);
        try window.runFrameTimers();
        try window.frame();
        const sample = try meter.stop(mark);

        if (frame <= warmup) continue;
        try samples.append(gpa, sample);
        const stats = window.core.stats;
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a measured frame did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
    }

    const expected = radiusAt(warmup + frames);
    const radius = radiusOf(&window, 0);
    var radius_matches = true;
    for (0..dots) |dot| {
        if (@abs(radiusOf(&window, @intCast(dot)) - expected) > 0.001) radius_matches = false;
    }
    return .{
        .frames = frames,
        .warmup = warmup,
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = measured.?,
        .radius = radius,
        .radius_matches = radius_matches,
    };
}

/// The radius the gradient of dot `dot` draws now, from its decor.
fn radiusOf(window: *const zui.testing.Window, dot: u32) f32 {
    const tape = &window.core.views.items(.tape)[0];
    // The page is node 0 and its dots follow it.
    const index = tape.decorOf(1 + dot) orelse return -1;
    const layers = tape.decors.items[index].effect.backgrounds;
    if (layers.len != 1) return -1;
    return switch (layers[0].image) {
        .radial => |radial| switch (radial.extent) {
            .radii => |radii| radii.x.px,
            else => -1,
        },
        else => -1,
    };
}

fn fail(comptime format: []const u8, args: anytype) noreturn {
    std.debug.print("zui-bench: " ++ format ++ "\n", args);
    std.process.exit(1);
}

/// Runs `measure` with a meter that reads the clock, and `counter` when
/// there is one, and prints what it saw as one line of JSON.
pub fn run(gpa: std.mem.Allocator, io: Io, frames: usize, warmup: usize, counter: ?Counter) !void {
    const measurement = try measure(gpa, io, frames, warmup, try .init(io, counter, .{}));
    var buffer: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    try measurement.write(&stdout.interface);
    try stdout.interface.flush();
}

const testing = std.testing;

test "each frame moves every dot's radius as the transition does, and runs no body" {
    const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
    const measurement = try measure(testing.allocator, testing.io, 3, 1, meter);
    try testing.expect(measurement.radius_matches);
    try testing.expectApproxEqAbs(radiusAt(4), measurement.radius, 0.001);
    try testing.expectEqual(0, measurement.stats.views_rendered);
}
