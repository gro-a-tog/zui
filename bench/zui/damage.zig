//! The damage scene of `bench/scenes.md`: one view in a window that works
//! out what a frame changed, as the window of every renderer does. Its body
//! runs again at every frame, and one of its texts changes.
//!
//! - `rows`: 60 texts, of which one has another digit, so the damage is that
//!   digit.
//! - `paragraph`: a paragraph of 1,500 words in 50 runs, of which one has
//!   another color, so more records differ than damage names one by one, and
//!   it is the whole view.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const PixelRect = zui.scene.PixelRect;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

pub const row_count = 60;
pub const run_count = 50;
/// The row and the run that change.
pub const changing = 7;
const words = "words that make a line of the column long enough for a few of them to go on to the next line and to the one that is after it ";

pub const Variant = enum { rows, paragraph };

/// The root view, whose texts are as `turn`, which the frames change between
/// bodies, says.
pub const Page = struct {
    pub const Props = struct {
        variant: Variant,
        turn: *const u1,
    };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .direction = .column, .width = .fill, .height = .fill });
        defer ui.close(page);
        const turn = props.turn.*;
        switch (props.variant) {
            .rows => for (0..row_count) |row| {
                ui.print("row {d:0>2} has the words of turn {d:0>2}", .{ row, if (row == changing) turn else 0 }, .{ .size = 14 });
            },
            .paragraph => {
                const paragraph = ui.openParagraph(.{ .width = .{ .fixed = 600 } }, .{});
                defer ui.closeParagraph(paragraph);
                for (0..run_count) |run_index| {
                    ui.write(words, .{ .size = 14, .color = if (run_index == changing and turn == 1) .rgb(0xff0000) else .rgb(0x000000) });
                }
            },
        }
    }
};

/// The element of the text that changes, after the page and, in `paragraph`,
/// after the paragraph and its anchor.
fn changingElement(variant: Variant) usize {
    return switch (variant) {
        .rows => 1 + changing,
        .paragraph => 3 + changing,
    };
}

/// What `measure` saw: how the frames spread, what each did, and whether
/// each damaged what its variant says.
pub const Measurement = struct {
    variant: Variant,
    frames: usize,
    warmup: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    glyphs: usize,
    damage_matches: bool,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const time = measurement.time;
        const instructions = measurement.instructions;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"damage\",\"size\":\"-\",\"variant\":\"{t}\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"glyph_sprites\":{d},\"damage_matches\":{}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}}}\n",
            .{
                measurement.variant,                             measurement.frames,                              measurement.warmup,
                time.median,                                     time.p10,                                        time.p90,
                time.min,                                        time.max,                                        if (instructions) |spread| spread.median else null,
                if (instructions) |spread| spread.min else null, if (instructions) |spread| spread.max else null, measurement.glyphs,
                measurement.damage_matches,                      measurement.stats.views_rendered,                measurement.stats.layouts,
                measurement.stats.segments_painted,
            },
        );
    }
};

/// Measures `frames` frames of `variant` with `meter` after `warmup` more. The
/// damage is dropped after each sample, as a renderer drops it once it has
/// drawn. It fails the program when a measured frame did other work than the
/// first.
pub fn measure(gpa: std.mem.Allocator, io: Io, variant: Variant, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    const Window = zui.testing.Window;
    var turn: u1 = 0;
    var window: Window = try .init(gpa, io, Page, .{ .variant = variant, .turn = &turn }, .{ .has_damage = true, .size = .{ .w = 800, .h = 1200 } });
    defer window.deinit();
    try window.frame();
    const scene = &window.core.scene;
    scene.damage.clear();

    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, frames);
    var measured: ?Window.FrameStats = null;
    var damage_matches = true;
    for (0..warmup + frames) |frame| {
        turn +%= 1;
        window.invalidate();

        const mark = try meter.start();
        try window.frame();
        const sample = try meter.stop(mark);

        const damaged = scene.damage.bounds();
        scene.damage.clear();
        if (frame < warmup) continue;
        try samples.append(gpa, sample);
        const changed: PixelRect = .of(window.core.views.items(.tape)[0].nodes.items(.rect)[changingElement(variant)], scene.scale, scene.pixelSize());
        // Two glyphs of the row differ, and so many of the run's that the
        // damage is the whole view.
        if (damaged.isEmpty() or !switch (variant) {
            .rows => changed.contains(damaged),
            .paragraph => damaged.contains(changed),
        }) damage_matches = false;
        const stats = window.core.stats;
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a measured frame did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
    }

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    return .{
        .variant = variant,
        .frames = frames,
        .warmup = warmup,
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = measured.?,
        .glyphs = records.len,
        .damage_matches = damage_matches,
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

test "a frame of each variant runs the body and damages what changed" {
    for (std.enums.values(Variant)) |variant| {
        const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
        const measurement = try measure(testing.allocator, testing.io, variant, 4, 2, meter);
        try testing.expect(measurement.damage_matches);
        try testing.expectEqual(1, measurement.stats.views_rendered);
        try testing.expectEqual(1, measurement.stats.segments_painted);
        try testing.expect(measurement.glyphs > 1000);
    }
}
