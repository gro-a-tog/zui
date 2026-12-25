//! The messages scene of `bench/scenes.md`: a list of messages on a surface
//! that blurs what is behind it, each a view with a paragraph and a bar of
//! tools, which a `:hover` rule shows on the message under the pointer. Every
//! frame moves the pointer from one of two messages to the other, in a window
//! that works out what the frame changed, and runs no body.
//!
//! The paragraphs are those of `paragraph.zig` cut short, whose body the row
//! calls: a paragraph opened here would give `Ui.openParagraph` a second
//! caller, as `damage.zig` says.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Color = zui.geometry.Color;
const PixelRect = zui.scene.PixelRect;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");
const paragraph = @import("paragraph.zig");

pub const rows = 12;
pub const tools = 6;
/// The runs of `paragraph.zig` that a message keeps, of 20 words each.
pub const runs = 3;
/// The messages the pointer goes between.
pub const hovered_rows = [2]usize{ 6, 7 };

pub const hover_color: Color = .rgb(0xe2e8f0);
pub const bar_color: Color = .rgb(0xfefce8);

/// The page is a group, for its filter, and each tool a plane of its own,
/// for its perspective, with no group in it.
pub const source =
    \\.page { padding: 12px; gap: 8px; background-color: #ffffffb0; backdrop-filter: blur(30px) saturate(1.6) }
    \\.message { position: relative; padding: 6px 12px; border-radius: 8px; color: #0f172a }
    \\.message:hover { background-color: #e2e8f0 }
    \\.bar { visibility: hidden; position: absolute; top: -14px; right: 6px; display: flex; flex-direction: row; padding: 2px; border: 1px solid #cbd5e1; border-radius: 8px; background-color: #fefce8; box-shadow: 0 2px 8px #0000001f }
    \\.message:hover .bar { visibility: visible }
    \\.tool { padding: 5px 6px; border-radius: 6px; color: #475569; transform: perspective(180px) translateZ(0) }
    \\.tool:hover { background-color: #0f172a17 }
;

/// The root view: the surface, and a view for each message.
pub const Page = struct {
    pub const Props = struct { texts: *const [rows]paragraph.Words };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("page")} });
        defer ui.close(root);
        for (props.texts, 0..) |*words, row| {
            _ = ui.mount(Message, .{ .words = words }, .{ .id = .index(row), .width = .fill });
        }
    }
};

const text_width: f32 = paragraph.width;

pub const Message = struct {
    text: paragraph.Article = .{},

    pub const Props = struct { words: *const paragraph.Words };

    pub fn render(message: *Message, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .width = .fill, .classes = &.{.named("message")} });
        defer ui.close(box);
        try message.text.render(ui, .{ .words = props.words, .width = &text_width });
        const bar = ui.open(.{ .classes = &.{.named("bar")} });
        defer ui.close(bar);
        for (0..tools) |index| {
            const tool = ui.open(.{ .id = .index(index), .clickable = true, .classes = &.{.named("tool")} });
            defer ui.close(tool);
            ui.icon(zui.icon.set.plus, .{ .size = 16 });
        }
    }
};

/// What `measure` saw: how the frames spread, what each did, and whether
/// each showed the bar of the message under the pointer and damaged both
/// messages.
pub const Measurement = struct {
    frames: usize,
    warmup: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    glyphs: usize,
    frames_match: bool,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const time = measurement.time;
        const instructions = measurement.instructions;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"messages\",\"size\":\"-\",\"variant\":\"hover\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"glyph_sprites\":{d},\"frames_match\":{}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}}}\n",
            .{
                measurement.frames,                              measurement.warmup,
                time.median,                                     time.p10,
                time.p90,                                        time.min,
                time.max,                                        if (instructions) |spread| spread.median else null,
                if (instructions) |spread| spread.min else null, if (instructions) |spread| spread.max else null,
                measurement.glyphs,                              measurement.frames_match,
                measurement.stats.views_rendered,                measurement.stats.layouts,
                measurement.stats.segments_painted,
            },
        );
    }
};

/// Measures `frames` frames with `meter` after `warmup` more. The damage is
/// dropped after each sample, as a renderer drops it once it has drawn. It
/// fails the program when a measured frame did other work than the first.
pub fn measure(gpa: std.mem.Allocator, io: Io, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    const Window = zui.testing.Window;
    const texts = try gpa.create([rows]paragraph.Words);
    defer gpa.destroy(texts);
    for (texts, 0..) |*words, row| {
        words.fill(@intCast(row));
        for (words.ends[runs..]) |*end| end.* = words.ends[runs - 1];
    }
    var window: Window = try .init(gpa, io, Page, .{ .texts = texts }, .{ .has_damage = true, .size = .{ .w = 800, .h = 1300 }, .sheet = source });
    defer window.deinit();
    try window.frame();
    const scene = &window.core.scene;
    scene.damage.clear();
    // The slots of the messages follow the surface in the page's tape.
    var messages: [2]zui.geometry.Rect = undefined;
    for (&messages, hovered_rows) |*message, row| message.* = window.core.views.items(.tape)[0].nodes.items(.rect)[1 + row];

    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, frames);
    var measured: ?Window.FrameStats = null;
    var frames_match = true;
    for (0..warmup + frames) |frame| {
        const under = messages[frame % 2];
        const pointer: zui.geometry.Point = .{ .x = under.x + (under.w / 2), .y = under.y + (under.h / 2) };

        const mark = try meter.start();
        try window.dispatch(.{ .pointer_move = pointer });
        try window.frame();
        const sample = try meter.stop(mark);

        const damaged = scene.damage.bounds();
        scene.damage.clear();
        if (frame < warmup) continue;
        try samples.append(gpa, sample);
        for (messages) |message| {
            if (!damaged.contains(.of(message, scene.scale, scene.pixelSize()))) frames_match = false;
        }
        const stats = window.core.stats;
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a measured frame did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
    }

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    if (!shows(records, messages[(warmup + frames - 1) % 2])) frames_match = false;
    return .{
        .frames = frames,
        .warmup = warmup,
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = measured.?,
        .glyphs = records.len,
        .frames_match = frames_match,
    };
}

/// Whether `records` color the message at `message` alone as the one under
/// the pointer, and show one bar, which reaches into it.
fn shows(records: []const zui.scene.Record, message: zui.geometry.Rect) bool {
    var bars: usize = 0;
    for (records) |record| {
        if (record.kind != .quad) continue;
        if (std.meta.eql(record.color, hover_color) and !std.meta.eql(record.rect, message)) return false;
        if (!std.meta.eql(record.color, bar_color)) continue;
        if (record.rect.y >= message.y or record.rect.y + record.rect.h <= message.y) return false;
        bars += 1;
    }
    return bars == 1;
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

test "the pointer shows the bar of the message it is on, paints two views and runs no body" {
    const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
    const measurement = try measure(testing.allocator, testing.io, 4, 2, meter);
    try testing.expect(measurement.frames_match);
    try testing.expectEqual(0, measurement.stats.views_rendered);
    try testing.expectEqual(0, measurement.stats.layouts);
    try testing.expectEqual(2, measurement.stats.segments_painted);
    try testing.expect(measurement.glyphs > rows * runs * paragraph.words_per_run);
}
