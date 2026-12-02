//! The paragraph scene of `bench/scenes.md`, written the way an app uses
//! zui: one view whose body declares a paragraph of 1,000 words in 50 runs,
//! in a column of a width its props give.
//!
//! - `cold`: new words in every frame, so the body runs and the paragraph
//!   is shaped, broken into lines, laid out and painted from nothing.
//! - `warm`: the same words, and a width that goes from one of two to the
//!   other, so the body runs and the paragraph is cut into lines again from
//!   the shapes it kept, and every line moves.
//! - `unchanged`: the same words at the same width, with the body run
//!   again, which finds the paragraph as it left it.
//!
//! It runs on the testing text stack, as the grid's `text` variant does,
//! whose glyphs are boxes half the font size wide. A frame of `warm` or
//! `unchanged` asks the stack nothing, and the JSON says how many calls the
//! measured frames made.
//!
//! The JSON printing follows `table.zig`, and both take their samples with
//! `Samples.zig`.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Color = zui.geometry.Color;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

/// The sizes `bench/scenes.md` gives the paragraph.
pub const run_count = 50;
pub const words_per_run = 20;
pub const font_size = 14;
/// The two widths of the column: `warm` goes from one to the other.
pub const width = 600;
pub const other_width = 640;

pub const red: Color = .rgb(0xb91c1c);
pub const blue: Color = .rgb(0x1d4ed8);

/// The words of one frame: the text of each run, end to end.
pub const Words = struct {
    /// Room for the most a frame can hold: each word is at most nine
    /// letters and a space.
    bytes: [run_count * words_per_run * 10]u8 = undefined,
    ends: [run_count]usize = undefined,

    /// The runs of the frame seeded with `seed`: each word two to nine
    /// letters, which a linear congruential generator picks, as
    /// `.audit/probes/layout-inline/cost.zig` and gpui's side pick them.
    pub fn fill(words: *Words, seed: u32) void {
        var state: u32 = seed *% 2654435761 +% 1;
        var len: usize = 0;
        for (0..run_count) |index| {
            for (0..words_per_run) |word| {
                if (word != 0 or index != 0) {
                    words.bytes[len] = ' ';
                    len += 1;
                }
                state = next(state);
                const letters = 2 + state % 8;
                for (0..letters) |_| {
                    state = next(state);
                    words.bytes[len] = @intCast('a' + state % 26);
                    len += 1;
                }
            }
            words.ends[index] = len;
        }
    }

    fn next(state: u32) u32 {
        return (state *% 1103515245 +% 12345) & 0x7fffffff;
    }

    pub fn runText(words: *const Words, index: usize) []const u8 {
        const start = if (index == 0) 0 else words.ends[index - 1];
        return words.bytes[start..words.ends[index]];
    }

    /// How many of the words' bytes are not spaces, which is how many glyph
    /// records the testing stack makes of them.
    pub fn letterCount(words: *const Words) usize {
        const all = words.bytes[0..words.ends[run_count - 1]];
        return all.len - std.mem.count(u8, all, " ");
    }
};

/// The color run `index` paints in.
pub fn runColor(index: usize) Color {
    return switch (index % 5) {
        2 => red,
        4 => blue,
        else => .rgb(0x000000),
    };
}

/// The root view: a column that fills the window, and in it the paragraph,
/// whose run `r` is regular, bold, red, italic, or bold and blue, by
/// `r % 5`. Its props point at the words and the width, which the frames
/// change between bodies, as `grid.zig` points at its state.
pub const Article = struct {
    pub const Props = struct {
        words: *const Words,
        width: *const f32,
    };

    pub fn render(_: *Article, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .{ .fixed = props.width.* } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = font_size });
        for (0..run_count) |index| {
            const look: zui.style.Text = switch (index % 5) {
                1 => .{ .weight = .bold },
                3 => .{ .font = .{ .italic = true } },
                4 => .{ .weight = .bold, .color = blue },
                else => .{ .color = runColor(index) },
            };
            ui.write(props.words.runText(index), look);
        }
    }
};

pub const Variant = enum { cold, warm, unchanged };

/// What `measure` saw: how the frames spread, what each did, and the scene
/// the last one left.
pub const Measurement = struct {
    variant: Variant,
    frames: usize,
    warmup: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    lines: usize,
    glyphs: usize,
    colors_match: bool,
    /// What the measured frames asked of the text stack and the atlas.
    stack_calls: usize,
    atlas_lookups: u64,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const time = measurement.time;
        const instructions = measurement.instructions;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"paragraph\",\"size\":\"-\",\"variant\":\"{t}\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"runs\":{d},\"words\":{d},\"lines\":{d},\"quads\":{d},\"glyph_sprites\":{d},\"colors_match\":{}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}," ++
                "\"font\":\"zui.testing.Text\",\"text_stack_calls\":{d},\"atlas_lookups\":{d}}}\n",
            .{
                measurement.variant,                             measurement.frames,                              measurement.warmup,
                time.median,                                     time.p10,                                        time.p90,
                time.min,                                        time.max,                                        if (instructions) |spread| spread.median else null,
                if (instructions) |spread| spread.min else null, if (instructions) |spread| spread.max else null, run_count,
                run_count * words_per_run,                       measurement.lines,                               measurement.glyphs,
                measurement.glyphs,                              measurement.colors_match,                        measurement.stats.views_rendered,
                measurement.stats.layouts,                       measurement.stats.segments_painted,              measurement.stack_calls,
                measurement.atlas_lookups,
            },
        );
    }
};

/// Measures `frames` frames of `variant` with `meter` after `warmup` more.
/// It fails the program when a measured frame did other work than the
/// first, or the scene does not hold the words of the last frame.
pub fn measure(gpa: std.mem.Allocator, io: Io, variant: Variant, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    const Window = zui.testing.Window;
    var words: Words = .{};
    words.fill(0);
    var column: f32 = width;
    var window: Window = try .init(gpa, io, Article, .{ .words = &words, .width = &column }, .{ .size = .{ .w = 1920, .h = 1080 } });
    defer window.deinit();
    try window.frame();

    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, frames);
    var measured: ?Window.FrameStats = null;
    var stack_calls: usize = 0;
    var atlas_lookups: u64 = 0;
    for (0..warmup + frames) |frame| {
        switch (variant) {
            .cold => {
                words.fill(@intCast(frame + 1));
                window.invalidate();
            },
            .warm => {
                column = if (frame % 2 == 0) other_width else width;
                window.invalidate();
            },
            .unchanged => window.invalidate(),
        }
        const stack = &window.text.stack;
        const calls_before = stack.match_calls + stack.shape_calls + stack.rasterize_calls;
        const lookups_before = window.text.atlas.lookups;

        const mark = try meter.start();
        try window.frame();
        const sample = try meter.stop(mark);

        if (frame < warmup) continue;
        try samples.append(gpa, sample);
        stack_calls += stack.match_calls + stack.shape_calls + stack.rasterize_calls - calls_before;
        atlas_lookups += window.text.atlas.lookups - lookups_before;
        const stats = window.core.stats;
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a measured frame did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
    }

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const kept = &window.core.tapeOf(0).paragraphScratch().?.kept.items[0];
    return .{
        .variant = variant,
        .frames = frames,
        .warmup = warmup,
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = measured.?,
        .lines = kept.lines.lines.items.len,
        .glyphs = records.len,
        .colors_match = matches(&words, records),
        .stack_calls = stack_calls,
        .atlas_lookups = atlas_lookups,
    };
}

/// Whether `records` are a glyph for each letter of `words`, in the order
/// of the text, each in the color of its run. This is how a run shows that
/// the frame it timed painted the words it declared.
pub fn matches(words: *const Words, records: []const zui.scene.Record) bool {
    if (records.len != words.letterCount()) return false;
    var at: usize = 0;
    for (0..run_count) |index| {
        const color = runColor(index);
        for (words.runText(index)) |byte| {
            if (byte == ' ') continue;
            const record = records[at];
            if (record.kind != .glyph or !std.meta.eql(record.color, color)) return false;
            at += 1;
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

test "a frame of each variant paints the words it declares, and only cold asks the text stack" {
    const gpa = testing.allocator;
    for ([_]Variant{ .cold, .warm, .unchanged }) |variant| {
        const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
        const measurement = try measure(gpa, testing.io, variant, 4, 2, meter);
        try testing.expect(measurement.colors_match);
        try testing.expectEqual(1, measurement.stats.views_rendered);
        // Each glyph box is 7 pixels wide, so a line of 600 holds 85 of them.
        try testing.expect(measurement.lines > 80 and measurement.lines < 110);
        switch (variant) {
            .cold => try testing.expect(measurement.stack_calls != 0),
            .warm, .unchanged => try testing.expectEqual(0, measurement.stack_calls),
        }
        // A frame that cuts no line again makes no record again.
        if (variant == .unchanged) try testing.expectEqual(0, measurement.atlas_lookups);
    }
}

test "the words of a frame are the probe's: 1,000 of two to nine letters, new with each seed" {
    var a: Words = .{};
    a.fill(1);
    var b: Words = .{};
    b.fill(2);
    const text_a = a.bytes[0..a.ends[run_count - 1]];
    try testing.expectEqual(run_count * words_per_run - 1, std.mem.count(u8, text_a, " "));
    try testing.expect(!std.mem.eql(u8, text_a, b.bytes[0..b.ends[run_count - 1]]));
    var it = std.mem.tokenizeScalar(u8, text_a, ' ');
    while (it.next()) |word| try testing.expect(word.len >= 2 and word.len <= 9);
}
