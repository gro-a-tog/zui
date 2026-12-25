//! The damage scene of `bench/scenes.md`: a page of another scene in a
//! window that works out what a frame changed, as the window of every
//! renderer does. The view's body runs again at every frame.
//!
//! - `rows`: a grid of 60 labels, of which one cell has another color, so
//!   the damage is that cell.
//! - `paragraph`: the paragraph at the other of two widths, so more records
//!   differ than damage names one by one, and it is the whole view.
//!
//! The pages are those of `grid.zig` and `paragraph.zig` and not its own. A
//! page that opened a paragraph here would give `Ui.openParagraph` a second
//! caller, which the compiler then no longer inlines into the first, and the
//! count of the paragraph scene would move.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const PixelRect = zui.scene.PixelRect;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");
const grid = @import("grid.zig");
const paragraph = @import("paragraph.zig");

/// The rows and the cells of `rows`, 60 of them.
pub const labels: grid.Grid = .{ .rows = 10, .cells = 6, .cell_h = 12, .row_pad = 2, .gap = 2, .fixed_w = 48, .root_pad = 8 };

pub const Variant = enum { rows, paragraph };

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

/// The element that frame number `frame` changes: the cell, after the page,
/// the rows up to its own and the cells and labels before it, or the
/// paragraph, after the page.
fn changingElement(variant: Variant, frame: usize) usize {
    const cell = frame % (labels.rows * labels.cells);
    return switch (variant) {
        .rows => 2 + (cell / labels.cells) + (2 * cell),
        .paragraph => 1,
    };
}

/// Measures `frames` frames of `variant` with `meter` after `warmup` more. The
/// damage is dropped after each sample, as a renderer drops it once it has
/// drawn. It fails the program when a measured frame did other work than the
/// first.
pub fn measure(gpa: std.mem.Allocator, io: Io, variant: Variant, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    const Window = zui.testing.Window;
    var state: grid.State = try .init(gpa, labels, .plain);
    defer state.deinit(gpa);
    var words: paragraph.Words = .{};
    words.fill(0);
    var width: f32 = paragraph.width;
    const options: Window.Options = .{ .has_damage = true, .size = .{ .w = 800, .h = 1200 } };
    var window: Window = switch (variant) {
        .rows => try .init(gpa, io, grid.Labelled, .{ .state = &state }, options),
        .paragraph => try .init(gpa, io, paragraph.Article, .{ .words = &words, .width = &width }, options),
    };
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
        switch (variant) {
            .rows => state.advance(.one_cell, frame),
            .paragraph => width = if (frame % 2 == 0) paragraph.other_width else paragraph.width,
        }
        window.invalidate();

        const mark = try meter.start();
        try window.frame();
        const sample = try meter.stop(mark);

        const damaged = scene.damage.bounds();
        scene.damage.clear();
        if (frame < warmup) continue;
        try samples.append(gpa, sample);
        const changed: PixelRect = .of(window.core.views.items(.tape)[0].nodes.items(.rect)[changingElement(variant, frame)], scene.scale, scene.pixelSize());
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
        try testing.expect(measurement.glyphs > 200);
    }
}
