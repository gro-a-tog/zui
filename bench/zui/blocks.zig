//! The blocks scene: a thousand blocks in block flow, the page that
//! `.audit/probes/layout-block/cost.zig` lays out, in a window whose width
//! changes each frame, so that every frame lays the view out again, paints
//! it and composes the scene, and runs no body.
//!
//! A block container as wide as the window holds the blocks, each 20 high
//! with a top margin of 10 and a bottom margin of 6, which collapse between
//! siblings, every third half as wide and centered by `auto` margins. The
//! window is 800 wide in an even frame and 801 in an odd one.
//!
//! The benchmark had no scene that lays out block flow, so a cost that
//! landed there reached no count: between 2026-12-01 and 2026-12-18 a
//! layout of this page grew by 57%, and only the probe saw it
//! (`.audit/probes/block-cost-history/`). Modelled on `boxes.zig`, which
//! made the positioned boxes' page a scene for the same reason, and whose
//! JSON printing follows `gradients.zig`; both take their samples with
//! `Samples.zig`.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

pub const count = 1000;
pub const height = 600;
/// The height of a block, and its top and bottom margins.
pub const block_height = 20;
pub const margin_top = 10;
pub const margin_bottom = 6;

/// The width of the window in frame `frame`.
pub fn widthAt(frame: usize) f32 {
    return if (frame % 2 == 0) 800 else 801;
}

/// Whether block `index` is half as wide as the container and centered.
fn isHalf(index: usize) bool {
    return index % 3 == 2;
}

/// Block `index` of the page.
fn boxOf(index: usize) zui.style.Box {
    var box: zui.style.Box = .{
        .display = .block,
        .height = .{ .fixed = block_height },
        .margin = .{ .top = .{ .fixed = margin_top }, .bottom = .{ .fixed = margin_bottom } },
    };
    if (isHalf(index)) {
        box.width = .{ .percent = 0.5 };
        box.margin.left = .auto;
        box.margin.right = .auto;
    }
    return box;
}

/// The root view: the container, and the blocks inside it.
pub const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill });
        defer ui.close(root);
        for (0..count) |index| ui.close(ui.open(boxOf(index)));
    }
};

/// The rectangle that block `index` takes in a window `width` wide, with
/// its edges on whole pixels as layout puts them: the margins between two
/// blocks collapse into the larger, and the first block's top margin stays
/// inside the container, which is the view's root.
fn rectOf(index: usize, width: f32) zui.geometry.Rect {
    const top: f32 = @floatFromInt(margin_top + (block_height + margin_top) * index);
    if (!isHalf(index)) return .{ .x = 0, .y = top, .w = width, .h = block_height };
    const left = @floor(width / 4 + 0.5);
    const right = @floor(width * 3 / 4 + 0.5);
    return .{ .x = left, .y = top, .w = right - left, .h = block_height };
}

/// What `measure` saw: how the frames spread, what each did, and whether
/// the last frame placed every block where block flow puts it.
pub const Measurement = struct {
    frames: usize,
    warmup: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    /// The height of the container in the last frame.
    content_height: f32,
    places_match: bool,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const time = measurement.time;
        const instructions = measurement.instructions;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"blocks\",\"size\":\"-\",\"variant\":\"resize\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"elements\":{d},\"content_height\":{d},\"places_match\":{}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}}}\n",
            .{
                measurement.frames,                              measurement.warmup,                                 time.median,
                time.p10,                                        time.p90,                                           time.min,
                time.max,                                        if (instructions) |spread| spread.median else null, if (instructions) |spread| spread.min else null,
                if (instructions) |spread| spread.max else null, 1 + count,                                          measurement.content_height,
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
        if (!std.meta.eql(rects[1 + index], rectOf(index, width))) places_match = false;
    }
    return .{
        .frames = frames,
        .warmup = warmup,
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = measured.?,
        .content_height = rects[0].h,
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

test "each frame lays out every block where block flow puts it, and runs no body" {
    const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
    const measurement = try measure(testing.allocator, testing.io, 3, 1, meter);
    try testing.expect(measurement.places_match);
    try testing.expectEqual(0, measurement.stats.views_rendered);
    try testing.expectEqual(1, measurement.stats.layouts);
    try testing.expectEqual(1, measurement.stats.segments_painted);
    // The blocks stand 30 apart, the first 10 down and the last with its
    // bottom margin of 6 inside the container, which is the view's root.
    try testing.expectEqual(10 + 30 * (count - 1) + block_height + margin_bottom, measurement.content_height);
}

test "a half block takes half of an odd width, its edges on whole pixels" {
    try testing.expectEqual(zui.geometry.Rect{ .x = 200, .y = 70, .w = 401, .h = 20 }, rectOf(2, 801));
    try testing.expectEqual(zui.geometry.Rect{ .x = 200, .y = 70, .w = 400, .h = 20 }, rectOf(2, 800));
    try testing.expectEqual(zui.geometry.Rect{ .x = 0, .y = 100, .w = 801, .h = 20 }, rectOf(3, 801));
}
