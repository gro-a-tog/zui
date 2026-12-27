//! The variables scene of `bench/scenes.md`: a list of messages whose sheet
//! declares a hundred custom properties on the root and writes most of its
//! values with `var()`.
//!
//! - `hover`: the pointer moves onto another message, which a `:hover` rule
//!   colors and shows the tools of, so that two messages restyle and no body
//!   runs.
//! - `accent`: the root declares another accent, which the sheet mixes four
//!   more colors from, so that every message computes its values again.
//! - `typing`: a letter goes into a text field under the messages, in a view
//!   of its own, so that its body and the root's run and every custom
//!   property stays what it was.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Color = zui.geometry.Color;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");
const grid = @import("grid.zig");

pub const messages = 24;
pub const tools = 4;
/// How many custom properties the sheet declares: the tones of the palette,
/// and the ones named after what they are for.
pub const tones = 64;
pub const variables = 100;

/// The palette's declarations, `--tone-00` to `--tone-63`.
const palette = declarations: {
    @setEvalBranchQuota(100_000);
    var text: []const u8 = "";
    for (0..tones) |tone| {
        const gray = tone * 4;
        text = text ++ std.fmt.comptimePrint("  --tone-{d:0>2}: #{x:0>2}{x:0>2}{x:0>2};\n", .{ tone, gray, gray, @min(gray + 8, 255) });
    }
    break :declarations text;
};

/// The sheet: the properties on the root, and the rules of a message, its
/// parts and its tools.
pub const source = ":root {\n" ++ palette ++
    \\  --accent: #357bd4;
    \\  --accent-fill: var(--accent);
    \\  --accent-line: color-mix(in srgb, var(--accent) 66%, #ffffff);
    \\  --accent-ink: color-mix(in srgb, var(--accent) 66%, #10202e);
    \\  --wash: color-mix(in srgb, var(--accent) 14%, transparent);
    \\  --on-accent: var(--tone-63);
    \\  --paper: light-dark(var(--tone-62), var(--tone-08));
    \\  --paper-raised: var(--tone-61);
    \\  --ink: var(--tone-02);
    \\  --ink-secondary: var(--tone-12);
    \\  --ink-tertiary: var(--tone-24);
    \\  --line: color-mix(in srgb, var(--ink) 12%, transparent);
    \\  --line-strong: color-mix(in srgb, var(--ink) 24%, transparent);
    \\  --row-hover: color-mix(in srgb, var(--ink) 5%, transparent);
    \\  --shadow: 0 2px 8px var(--line-strong);
    \\  --glass: linear-gradient(135deg, var(--wash), transparent 75%);
    \\  --space-1: 2px;
    \\  --space-2: 4px;
    \\  --space-3: 8px;
    \\  --space-4: 12px;
    \\  --space-5: 16px;
    \\  --space-6: 24px;
    \\  --radius-small: 4px;
    \\  --radius-medium: 8px;
    \\  --radius-large: 12px;
    \\  --radius-round: 999px;
    \\  --border: 1px;
    \\  --tool: 24px;
    \\  --avatar: 32px;
    \\  --size-small: 12px;
    \\  --size-body: 14px;
    \\  --size-title: 18px;
    \\  --leading: 1.4;
    \\  --gutter: var(--space-3);
    \\  --danger: #c01c28;
    \\  --success: #1b7d3b;
    \\}
    \\.page { color-scheme: light dark; padding: var(--gutter); gap: var(--space-2); background-color: var(--paper); color: var(--ink); font-size: var(--size-body); line-height: var(--leading) }
    \\.message { position: relative; flex-direction: row; padding: var(--space-2) var(--space-3); gap: var(--space-4); border-radius: var(--radius-medium); color: var(--ink) }
    \\.message:hover { background-color: var(--row-hover) }
    \\.avatar { width: var(--avatar); height: var(--avatar); border-radius: var(--radius-round); background-color: var(--accent-fill) }
    \\.body { flex-grow: 1; gap: var(--space-2) }
    \\.sender { width: 160px; height: var(--size-small); border-radius: var(--radius-small); background-color: var(--accent-ink); font-size: var(--size-small) }
    \\.words { width: 480px; height: var(--size-body); border-radius: var(--radius-small); background-color: var(--ink-secondary) }
    \\.chip { width: 96px; height: var(--size-title); border: var(--border) solid var(--line); border-radius: var(--radius-large); background-color: var(--wash); color: var(--ink-tertiary) }
    \\.tools { position: absolute; top: var(--space-2); right: var(--space-4); flex-direction: row; gap: var(--space-1); padding: var(--space-1); visibility: hidden; border: var(--border) solid var(--line); border-radius: var(--radius-medium); background-color: var(--paper-raised); box-shadow: var(--shadow) }
    \\.message:hover .tools { visibility: visible }
    \\.tool { width: var(--tool); height: var(--tool); border-radius: var(--radius-small); background-image: var(--glass); color: var(--ink-secondary) }
;

/// The message that `hover` moves the pointer onto in frame `frame`.
pub fn hoveredMessage(frame: usize) usize {
    return (frame * 7) % messages;
}

/// The accent the root declares in frame `frame` of `accent`, a color no
/// other frame of a run declares.
pub fn accentOf(frame: usize) u24 {
    return @intCast((0x357bd4 + (frame * 0x101)) % (1 << 24));
}

/// The letter that `typing` types in frame `frame`, not that of the frame
/// before.
fn letterOf(frame: usize) []const u8 {
    return if (frame % 2 == 0) "a" else "b";
}

/// The accent the sheet declares.
const sheet_accent: Color = .rgb(0x357bd4);

/// The root view: the page, and a view for each message.
pub const Page = struct {
    /// The accent, or null for the sheet's, and what `typing` types into,
    /// null for a page with no field.
    pub const Props = struct { accent: *const ?u24, draft: ?*Draft = null };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("page")} });
        defer ui.close(page);
        if (props.accent.*) |accent| {
            var buffer: [7]u8 = undefined;
            ui.setCustom(page, "--accent", std.mem.print(&buffer, "#{x:0>6}", .{accent}) catch unreachable);
        }
        for (0..messages) |index| {
            _ = ui.mount(Message, .{}, .{ .id = .index(index), .width = .fill });
        }
        if (props.draft) |draft| _ = ui.mount(Composer, .{ .draft = draft }, .{ .id = .named("composer"), .width = .fill });
    }
};

/// What the field of `typing` holds.
pub const Draft = std.ArrayList(u8);

/// A field that shows what is typed into it, whose one text goes through the
/// call that writes the grid's labels, so that no other scene is compiled
/// another way for it.
pub const Composer = struct {
    pub const Props = struct { draft: *Draft };

    pub fn render(_: *Composer, ui: *Ui, props: Props) !void {
        const field = ui.open(.{ .id = .named("field"), .width = .fill, .height = .{ .fixed = 24 }, .focusable = true });
        defer ui.close(field);
        if (ui.typedText(field)) |text| props.draft.appendSliceAssumeCapacity(text);
        ui.write(props.draft.items, grid.label_look);
    }
};

pub const Message = struct {
    pub const Props = struct {};

    pub fn render(_: *Message, ui: *Ui, _: Props) !void {
        const message = ui.open(.{ .width = .fill, .classes = &.{.named("message")} });
        defer ui.close(message);
        ui.close(ui.open(.{ .classes = &.{.named("avatar")} }));
        {
            const body = ui.open(.{ .classes = &.{.named("body")} });
            defer ui.close(body);
            ui.close(ui.open(.{ .classes = &.{.named("sender")} }));
            ui.close(ui.open(.{ .classes = &.{.named("words")} }));
        }
        ui.close(ui.open(.{ .classes = &.{.named("chip")} }));
        const bar = ui.open(.{ .classes = &.{.named("tools")} });
        defer ui.close(bar);
        for (0..tools) |_| ui.close(ui.open(.{ .classes = &.{.named("tool")} }));
    }
};

pub const Variant = enum { hover, accent, typing };

/// What `measure` saw: how the frames spread, what each did, and whether
/// the last showed what the sheet gives it.
pub const Measurement = struct {
    variant: Variant,
    frames: usize,
    warmup: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    quads: usize,
    looks_match: bool,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const time = measurement.time;
        const instructions = measurement.instructions;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"variables\",\"size\":\"-\",\"variant\":\"{t}\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"elements\":{d},\"quads\":{d},\"looks_match\":{}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}}}\n",
            .{
                measurement.variant,                             measurement.frames,                              measurement.warmup,
                time.median,                                     time.p10,                                        time.p90,
                time.min,                                        time.max,                                        if (instructions) |spread| spread.median else null,
                if (instructions) |spread| spread.min else null, if (instructions) |spread| spread.max else null, 1 + (messages * (8 + tools)),
                measurement.quads,                               measurement.looks_match,                         measurement.stats.views_rendered,
                measurement.stats.layouts,                       measurement.stats.segments_painted,
            },
        );
    }
};

/// Measures `frames` frames of `variant` with `meter` after `warmup` more.
/// It fails the program when a measured frame did other work than the
/// first.
pub fn measure(gpa: std.mem.Allocator, io: Io, variant: Variant, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    const Window = zui.testing.Window;
    var accent: ?u24 = null;
    var typed: [4]u8 = undefined;
    var draft: Draft = .initBuffer(&typed);
    // Taller for the field, which goes under the messages.
    const size: zui.geometry.Size = .{ .w = 1920, .h = if (variant == .typing) 1440 else 1080 };
    var window: Window = try .init(gpa, io, Page, .{ .accent = &accent, .draft = if (variant == .typing) &draft else null }, .{ .size = size, .sheet = source });
    defer window.deinit();
    try window.frame();

    // Where the pointer goes onto each message: a point of its avatar, whose
    // color no other element has in the first frame.
    var points: [messages]zui.geometry.Point = undefined;
    {
        const records = try window.renderer.records(gpa);
        defer gpa.free(records);
        var found: usize = 0;
        for (records) |record| {
            if (record.kind != .quad or !std.meta.eql(record.color, sheet_accent)) continue;
            if (found == messages) fail("more than {d} avatars", .{messages});
            points[found] = .{ .x = record.rect.x + (record.rect.w / 2), .y = record.rect.y + (record.rect.h / 2) };
            found += 1;
        }
        if (found != messages) fail("{d} avatars in place of {d}", .{ found, messages });
    }

    if (variant == .typing) {
        const at: zui.geometry.Point = .{ .x = 960, .y = fieldTop(&window) + 4 };
        try window.dispatch(.{ .pointer_move = at });
        for ([_]bool{ true, false }) |is_pressed| try window.dispatch(.{ .pointer_button = .{ .position = at, .button = .left, .pressed = is_pressed } });
        try window.frame();
    }

    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, frames);
    var measured: ?Window.FrameStats = null;
    for (0..warmup + frames) |frame| {
        if (variant == .accent) {
            accent = accentOf(frame);
            window.invalidate();
        }
        if (variant == .typing) {
            draft.clearRetainingCapacity();
            window.invalidate();
            try window.frame();
        }
        const mark = try meter.start();
        if (variant == .hover) try window.dispatch(.{ .pointer_move = points[hoveredMessage(frame)] });
        // The field still shows the letter of the frame before, as its own
        // body did not run since, and another letter changes what it shows.
        if (variant == .typing) try window.dispatch(.{ .text = .init(letterOf(frame)) });
        try window.frame();
        const sample = try meter.stop(mark);

        if (frame < warmup) continue;
        try samples.append(gpa, sample);
        const stats = window.core.stats;
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a measured frame did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
    }

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const last = warmup + frames - 1;
    return .{
        .variant = variant,
        .frames = frames,
        .warmup = warmup,
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = measured.?,
        .quads = records.len,
        .looks_match = switch (variant) {
            .hover => showsTools(records, points[hoveredMessage(last)].y),
            .accent => std.meta.eql(records[2].color, Color.rgb(accentOf(last))) and records.len == quads,
            .typing => std.mem.eql(u8, draft.items, letterOf(last)) and showsLetter(records),
        },
    };
}

/// The records of a frame with no message hovered: the page's, and those of
/// each message, its avatar, its sender, its words and its chip.
pub const quads = 1 + (messages * 5);

/// Whether `records` hold the shadow, the bar and the tools of the hovered
/// message, which is at the height `y`, and those of no other.
fn showsTools(records: []const zui.scene.Record, y: f32) bool {
    if (records.len != quads + 2 + tools) return false;
    var small: usize = 0;
    for (records) |record| {
        if (record.rect.w != 24 or record.rect.h != 24) continue;
        if (record.rect.y > y or record.rect.y + record.rect.h < y) return false;
        small += 1;
    }
    return small == tools;
}

/// Where the field of `typing` starts, under the last message.
fn fieldTop(window: *const zui.testing.Window) f32 {
    const tape = &window.core.views.items(.tape)[0];
    const rects = tape.nodes.items(.rect);
    return rects[rects.len - 1].y;
}

/// Whether `records` hold one letter, which only the field shows.
fn showsLetter(records: []const zui.scene.Record) bool {
    var letters: usize = 0;
    for (records) |record| {
        if (record.kind == .glyph) letters += 1;
    }
    return letters == 1;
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

test "a hover shows the tools of one message and runs no body, an accent colors every avatar and runs the root's, and a letter runs the field's too" {
    for (std.enums.values(Variant)) |variant| {
        const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
        const measurement = try measure(testing.allocator, testing.io, variant, 3, 1, meter);
        try testing.expect(measurement.looks_match);
        const bodies: u32 = switch (variant) {
            .hover => 0,
            .accent => 1,
            .typing => 2,
        };
        try testing.expectEqual(bodies, measurement.stats.views_rendered);
        // The letter lays out the field again, and the page around it.
        if (variant == .typing) try testing.expectEqual(2, measurement.stats.layouts);
    }
}

test "the sheet declares as many custom properties as it says" {
    try testing.expectEqual(variables, std.mem.count(u8, source, "\n  --"));
}
