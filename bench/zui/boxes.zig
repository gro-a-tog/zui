//! The boxes scene: a thousand absolutely positioned boxes with mixed
//! `z-index`, the page that `.audit/probes/layout-position/cost.zig` lays
//! out, in a window whose width changes each frame, so that every frame
//! lays the view out again, paints it in the order of its stacking contexts
//! and composes the scene, and runs no body.
//!
//! A positioned container as wide as the window and 600 high holds the
//! boxes, 40 by 30, each placed by a `left` in percent, so that its place
//! follows the container's width, and a `top` in pixels. Every fifth box
//! has a `z-index` of `auto`, and the others levels from -5 to 5. The window
//! is 800 wide in an even frame and 801 in an odd one.
//!
//! The benchmark had no scene that positions anything, so a cost that
//! landed in positioning reached no count: between 2026-12-01 and
//! 2026-12-08 a frame of this page grew by a third, and only the probe saw
//! it. The JSON printing follows `gradients.zig`, and both take their
//! samples with `Samples.zig`.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

pub const count = 1000;
pub const height = 600;
const palette = [_]zui.geometry.Color{ .rgb(0xfca5a5), .rgb(0xfdba74), .rgb(0x86efac), .rgb(0x93c5fd), .rgb(0xc4b5fd) };

/// The width of the window in frame `frame`.
pub fn widthAt(frame: usize) f32 {
    return if (frame % 2 == 0) 800 else 801;
}

/// Where box `index` of the page is placed: its `left` as a fraction of the
/// container's width, and its `top` in pixels.
fn insetOf(index: usize) zui.style.Inset {
    const left: f32 = @floatFromInt((index * 37) % 95);
    const top: f32 = @floatFromInt((index * 53) % 570);
    return .{ .left = .{ .percent = left / 100 }, .top = .{ .fixed = top } };
}

/// Box `index` of the page, placed by `inset`, which must live until the
/// box is appended, as `zui.style.Box.inset` must.
fn boxOf(index: usize, inset: *const zui.style.Inset) zui.style.Box {
    const level: i32 = @intCast((index * 7) % 11);
    return .{
        .position = .absolute,
        .inset = inset,
        .z_index = if (index % 5 == 0) null else level - 5,
        .width = .{ .fixed = 40 },
        .height = .{ .fixed = 30 },
        .background = palette[index % palette.len],
    };
}

/// The root view: the container, and the boxes inside it.
pub const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .position = .relative, .width = .fill, .height = .{ .fixed = height } });
        defer ui.close(root);
        for (0..count) |index| {
            const inset = insetOf(index);
            ui.close(ui.open(boxOf(index, &inset)));
        }
    }
};

/// What `measure` saw: how the frames spread, what each did, and whether
/// the last frame placed every box where its insets say.
pub const Measurement = struct {
    frames: usize,
    warmup: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    /// The left edge of the last box in the last frame.
    last_x: f32,
    places_match: bool,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const time = measurement.time;
        const instructions = measurement.instructions;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"boxes\",\"size\":\"-\",\"variant\":\"resize\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"elements\":{d},\"last_x\":{d},\"places_match\":{}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}}}\n",
            .{
                measurement.frames,                              measurement.warmup,                                 time.median,
                time.p10,                                        time.p90,                                           time.min,
                time.max,                                        if (instructions) |spread| spread.median else null, if (instructions) |spread| spread.min else null,
                if (instructions) |spread| spread.max else null, 1 + count,                                          measurement.last_x,
                measurement.places_match,                        measurement.stats.views_rendered,                   measurement.stats.layouts,
                measurement.stats.segments_painted,
            },
        );
    }
};

/// Measures `frames` frames with `meter` after `warmup` more. A sample is
/// the window's new width and the frame it draws. It fails the program
/// when a measured frame did other work than the first, ran a body, or
/// laid nothing out.
pub fn measure(gpa: std.mem.Allocator, io: Io, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    const Window = zui.testing.Window;
    var window: Window = try .init(gpa, io, Page, .{}, .{ .size = .{ .w = widthAt(0), .h = height } });
    defer window.deinit();
    try window.frame();

    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, frames);
    var measured: ?Window.FrameStats = null;
    for (1..warmup + frames + 1) |frame| {
        const mark = try meter.start();
        window.core.setViewport(.{ .w = widthAt(frame), .h = height }, 1);
        try window.frame();
        const sample = try meter.stop(mark);

        if (frame <= warmup) continue;
        try samples.append(gpa, sample);
        const stats = window.core.stats;
        if (stats.views_rendered != 0 or stats.layouts == 0) fail("a measured frame ran {d} bodies and {d} layouts", .{ stats.views_rendered, stats.layouts });
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a measured frame did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
    }

    const width = widthAt(warmup + frames);
    const rects = window.core.views.items(.tape)[0].nodes.items(.rect);
    var places_match = true;
    for (0..count) |index| {
        const inset = insetOf(index);
        const rect = rects[1 + index];
        if (rect.x != @round(inset.left.percent * width) or rect.y != inset.top.fixed or rect.w != 40 or rect.h != 30) places_match = false;
    }
    return .{
        .frames = frames,
        .warmup = warmup,
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = measured.?,
        .last_x = rects[count].x,
        .places_match = places_match,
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

test "each frame lays out and paints every box where its insets say, and runs no body" {
    const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
    const measurement = try measure(testing.allocator, testing.io, 3, 1, meter);
    try testing.expect(measurement.places_match);
    try testing.expectEqual(0, measurement.stats.views_rendered);
    try testing.expectEqual(1, measurement.stats.layouts);
    try testing.expectEqual(1, measurement.stats.segments_painted);
    // The last box's left is 8% of the 800 that frame 4 is wide.
    try testing.expectEqual(64, measurement.last_x);
}
