//! The light scene of `bench/scenes.md`: a card that leans toward the
//! pointer under a light that follows it. Each frame moves the pointer, and
//! the sheet's animations on `pointer()` move the light's place, which is two
//! registered custom properties, and the card's turn about each axis.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

/// The card's place in the window, in whole pixels.
pub const card = struct {
    pub const left = 40;
    pub const top = 40;
    pub const width = 480;
    pub const height = 320;
};
/// The bars the card holds.
pub const bars = 8;

pub const source =
    \\@property --x { syntax: "<percentage>"; inherits: false; initial-value: 50% }
    \\@property --y { syntax: "<percentage>"; inherits: false; initial-value: 50% }
    \\@keyframes light-x { from { --x: 0% } to { --x: 100% } }
    \\@keyframes light-y { from { --y: 0% } to { --y: 100% } }
    \\@keyframes lean { from { rotate: y -12deg } to { rotate: y 12deg } }
    \\@keyframes nod { from { transform: rotateX(12deg) } to { transform: rotateX(-12deg) } }
    \\.page { padding: 40px; perspective: 800px }
    \\.card { gap: 8px; width: 480px; height: 320px; padding: 24px; border-radius: 16px; background-color: #1c1f26;
    \\  background-image: radial-gradient(circle 240px at var(--x) var(--y), #3b82f6, transparent);
    \\  animation: light-x linear both, light-y linear both, lean linear both, nod linear both;
    \\  animation-timeline: pointer(x), pointer(y), pointer(x), pointer(y) }
    \\.bar { height: 16px; border-radius: 4px; background-color: #3a4151 }
;

/// The root view: the page, the card, and its bars.
pub const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("page")} });
        defer ui.close(page);
        const lit = ui.open(.{ .classes = &.{.named("card")} });
        defer ui.close(lit);
        for (0..bars) |_| ui.close(ui.open(.{ .width = .fill, .classes = &.{.named("bar")} }));
    }
};

/// How far into the card the pointer is at frame `frame`: at another place
/// than in the frame before.
pub fn placeAt(frame: usize) zui.geometry.Point {
    return .{ .x = @floatFromInt((frame * 7) % card.width), .y = @floatFromInt((frame * 3) % card.height) };
}

/// What `measure` saw: how the frames spread, what each did, and whether each
/// lit the card where the pointer was.
pub const Measurement = struct {
    frames: usize,
    warmup: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    light_matches: bool,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const time = measurement.time;
        const instructions = measurement.instructions;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"light\",\"size\":\"-\",\"variant\":\"pointer\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"elements\":{d},\"light_matches\":{}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}}}\n",
            .{
                measurement.frames,                              measurement.warmup,                                 time.median,
                time.p10,                                        time.p90,                                           time.min,
                time.max,                                        if (instructions) |spread| spread.median else null, if (instructions) |spread| spread.min else null,
                if (instructions) |spread| spread.max else null, 2 + bars,                                           measurement.light_matches,
                measurement.stats.views_rendered,                measurement.stats.layouts,                          measurement.stats.segments_painted,
            },
        );
    }
};

/// Measures `frames` moves of the pointer with `meter` after `warmup` more. A
/// sample is what a program does at one: the event, the window's frame
/// timers, and the frame. It fails the program when a measured frame did
/// other work than the first.
pub fn measure(gpa: std.mem.Allocator, io: Io, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    const Window = zui.testing.Window;
    var window: Window = try .init(gpa, io, Page, .{}, .{ .size = .{ .w = 1920, .h = 1080 }, .sheet = source });
    defer window.deinit();
    try window.frame();

    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, frames);
    var measured: ?Window.FrameStats = null;
    var light_matches = true;
    for (1..warmup + frames + 1) |frame| {
        const place = placeAt(frame);
        const mark = try meter.start();
        try window.dispatch(.{ .pointer_move = .{ .x = card.left + place.x, .y = card.top + place.y } });
        try window.runFrameTimers();
        try window.frame();
        const sample = try meter.stop(mark);

        if (frame <= warmup) continue;
        try samples.append(gpa, sample);
        const stats = window.core.stats;
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a measured frame did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
        const light = lightOf(&window) orelse fail("the card has no light", .{});
        if (@abs(light.x - place.x) > 0.01 or @abs(light.y - place.y) > 0.01) light_matches = false;
    }
    return .{
        .frames = frames,
        .warmup = warmup,
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = measured.?,
        .light_matches = light_matches,
    };
}

/// Where in the card its gradient draws its center now, from its decor.
fn lightOf(window: *const zui.testing.Window) ?zui.geometry.Point {
    const tape = &window.core.views.items(.tape)[0];
    // The page is node 0 and the card follows it.
    const layers = tape.decors.items[tape.decorOf(1) orelse return null].effect.backgrounds;
    if (layers.len != 1 or layers[0].image != .radial) return null;
    const center = layers[0].image.radial.center;
    return .{ .x = center.x.resolve(card.width), .y = center.y.resolve(card.height) };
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

test "each frame lights the card where the pointer is, and runs no body and no layout" {
    const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
    const measurement = try measure(testing.allocator, testing.io, 6, 2, meter);
    try testing.expect(measurement.light_matches);
    try testing.expectEqual(0, measurement.stats.views_rendered);
    try testing.expectEqual(0, measurement.stats.layouts);
}
