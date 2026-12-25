//! The sizes scene of `bench/scenes.md`: a card of lines whose paddings and
//! marks are sized in `em`, under a transition over `seconds` of its width or
//! of its font size, which its width is a multiple of. Each frame moves the
//! clock by a second and runs no body, so the card is as wide in both.
//!
//! - `width`: the card's width moves, which lays out the view again.
//! - `font`: its font size moves, which every `em` and every text inside the
//!   card follow, so that the sheet gives the view its values again before the
//!   layout.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

pub const lines = 12;
/// How long the transition runs, in seconds of the window's clock, which
/// each frame moves by one: longer than the frames of any run.
pub const seconds = 1000;

pub const Variant = enum { width, font };

/// The width in pixels of the card at frame `frame` after the change, along
/// either transition.
fn widthAt(frame: usize) f32 {
    return 480 + (480 * @as(f32, @floatFromInt(frame)) / seconds);
}

pub const source =
    \\.page { padding: 8px; gap: 8px }
    \\.card { font-size: 10px; padding: 1em; gap: 0.5em; background-color: #ffffff }
    \\.width { width: 480px; transition: width 1000s linear }
    \\.font { width: 48em; transition: font-size 1000s linear }
    \\.on.width { width: 960px }
    \\.on.font { font-size: 20px }
    \\.line { flex-direction: row; padding: 0.25em 0.5em; gap: 0.5em }
    \\.mark { width: 1.25em; height: 1.25em; border-radius: 0.25em; background-color: #3b82f6 }
;

/// The root view: the page, and the card with its lines inside it.
pub const Page = struct {
    pub const Props = struct { variant: Variant, is_on: *const bool };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("page")} });
        defer ui.close(page);
        const moved: zui.Tape.Class = switch (props.variant) {
            .width => .named("width"),
            .font => .named("font"),
        };
        const card = ui.open(.{ .id = .named("card"), .classes = if (props.is_on.*) &.{ .named("card"), moved, .named("on") } else &.{ .named("card"), moved } });
        defer ui.close(card);
        for (0..lines) |line| {
            const row = ui.open(.{ .classes = &.{.named("line")} });
            defer ui.close(row);
            ui.close(ui.open(.{ .classes = &.{.named("mark")} }));
            ui.print("line {d} of a card that grows now", .{line}, .{});
        }
    }
};

/// What `measure` saw: how the frames spread, what each did, and whether
/// the last showed the size it should.
pub const Measurement = struct {
    variant: Variant,
    frames: usize,
    warmup: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    size_matches: bool,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const time = measurement.time;
        const instructions = measurement.instructions;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"sizes\",\"size\":\"-\",\"variant\":\"{t}\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"elements\":{d},\"size_matches\":{}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}}}\n",
            .{
                measurement.variant,                             measurement.frames,                              measurement.warmup,
                time.median,                                     time.p10,                                        time.p90,
                time.min,                                        time.max,                                        if (instructions) |spread| spread.median else null,
                if (instructions) |spread| spread.min else null, if (instructions) |spread| spread.max else null, 2 + (lines * 3),
                measurement.size_matches,                        measurement.stats.views_rendered,                measurement.stats.layouts,
                measurement.stats.segments_painted,
            },
        );
    }
};

/// Measures `frames` frames of `variant` with `meter` after `warmup` more. A
/// sample is what the platform does at a frame: the clock moved by a second,
/// the window's frame timers, and the frame. It fails the program when a
/// measured frame did other work than the first.
pub fn measure(gpa: std.mem.Allocator, io: Io, variant: Variant, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    if (warmup + frames > seconds) fail("{d} frames run past the transition of {d} seconds", .{ warmup + frames, seconds });
    const Window = zui.testing.Window;
    var is_on = false;
    var window: Window = try .init(gpa, io, Page, .{ .variant = variant, .is_on = &is_on }, .{ .size = .{ .w = 1920, .h = 1080 }, .sheet = source });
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
            if (first.views_rendered != stats.views_rendered or first.layouts != stats.layouts) fail("a measured frame did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
    }
    return .{
        .variant = variant,
        .frames = frames,
        .warmup = warmup,
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = measured.?,
        // The page is node 0 of its view, and the card is node 1. Layout puts
        // a box on whole pixels.
        .size_matches = @abs(window.core.views.items(.tape)[0].nodes.items(.rect)[1].w - widthAt(warmup + frames)) <= 0.5,
    };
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

test "a frame of either transition runs no body and shows the size of its time" {
    for (std.enums.values(Variant)) |variant| {
        const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
        const measurement = try measure(testing.allocator, testing.io, variant, 5, 3, meter);
        try testing.expect(measurement.size_matches);
        try testing.expectEqual(0, measurement.stats.views_rendered);
        try testing.expectEqual(1, measurement.stats.layouts);
    }
}
