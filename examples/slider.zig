//! Opens one window of sliders, each a call of `ui.slider` with its value
//! in a line beside it: one that stops anywhere, one that stops at whole
//! numbers from 0 to 10, one that reads right to left, a disabled one, one
//! with a class that the sheet restyles, and an upright one.
//!
//! Drag a thumb, click on a track, or give a slider the focus with Tab and
//! use the keys of HTML's range input: the arrows step, Page Up and Page
//! Down step ten times as far, and Home and End go to the ends. The view
//! keeps each value and hands it back to its slider.
//!
//! The sheet is `examples/slider.css`, which lays the page out and
//! restyles the slider with the class `warm`. zui's own look of a slider
//! is under it with nothing for the program to name. `--plain` gives the
//! window no sheet, and zui then draws the same look from fields, and the
//! page from the fields this file sets. `--late` gives the window its
//! sheet a second after it shows, as a program that loads a theme does,
//! and the sliders then look as they do in a window started with it.
//!
//! Each change logs the slider and its value, and when the window closes
//! the example logs how often the app woke, how many frames it drew and
//! how many bodies it ran.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

const keymap = zui.input.default_keymap ++ zui.slider.keymap;
const sheet = @embedFile("slider.css");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var is_plain = false;
    var is_late = false;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--plain")) {
            is_plain = true;
        } else if (std.mem.eql(u8, arg, "--late")) {
            is_late = true;
        } else std.process.fatal("usage: {s} [--plain | --late]", .{args[0]});
    }

    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.slider" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    // The page is fields while the window has no sheet, which the view
    // reads through a pointer, since a late sheet changes it.
    var has_sheet = !is_plain and !is_late;
    const window = try app.openWindow(Sliders, .{ .has_sheet = &has_sheet }, .{ .title = "zui sliders", .size = .{ .w = 520, .h = 420 }, .keymap = &keymap });
    if (is_late) {
        const shown = std.Io.Clock.awake.now(init.io);
        while (app.windows.items.len != 0 and shown.durationTo(std.Io.Clock.awake.now(init.io)).nanoseconds < std.time.ns_per_s) {
            try app.poll(.{ .duration = .{ .raw = .fromMilliseconds(50), .clock = .awake } });
        }
        if (app.windows.items.len == 0) return;
        has_sheet = true;
        window.content.invalidate();
        std.log.info("the sheet comes after {d} frames", .{app.stats.frames});
    }
    if (has_sheet) {
        var diagnostics: zui.css.Diagnostics = .{};
        try window.content.setSheet(sheet, &diagnostics);
        for (diagnostics.errors) |dropped| std.log.warn("examples/slider.css:{f}", .{diagnostics.fmt(dropped)});
    }
    try app.run();
}

const ink: Color = .rgb(0x18181b);
const paper: Color = .rgb(0xfafafa);

const Sliders = struct {
    level: f32 = 0.25,
    stops: f32 = 4,
    mirrored: f32 = 0.25,
    warm: f32 = 60,
    upright: f32 = 0.5,

    pub const Props = struct { has_sheet: *const bool };

    pub fn render(self: *Sliders, ui: *zui.Ui, props: Props) !void {
        // With no sheet the page is these fields. With one, the sheet lays
        // it out by the classes.
        const plain = !props.has_sheet.*;
        const page = ui.open(if (plain) .{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(28), .gap = 40, .background = paper } else .{ .classes = &.{.named("page")} });
        defer ui.close(page);
        if (plain) ui.styleText(.{ .size = 15, .color = ink });
        {
            const rows = ui.open(if (plain) .{ .gap = 22 } else .{ .classes = &.{.named("rows")} });
            defer ui.close(rows);
            if (row(ui, plain, "level", "Anywhere", self.level, 2, .{ .value = self.level, .name = "Level" })) |value| self.level = value;
            if (row(ui, plain, "stops", "Whole numbers", self.stops, 0, .{ .value = self.stops, .max = 10, .step = 1, .name = "Stops" })) |value| self.stops = value;
            if (row(ui, plain, "mirrored", "Right to left", self.mirrored, 2, .{ .value = self.mirrored, .direction = .right_to_left, .name = "Mirrored" })) |value| self.mirrored = value;
            _ = row(ui, plain, "disabled", "Disabled", 0.6, 2, .{ .value = 0.6, .disabled = true, .name = "Disabled" });
            if (row(ui, plain, "warm", "Restyled", self.warm, 0, .{ .value = self.warm, .max = 100, .step = 5, .name = "Warm", .classes = &.{.named("warm")} })) |value| self.warm = value;
        }
        const column = ui.open(if (plain) .{ .gap = 10, .align_cross = .center } else .{ .classes = &.{.named("column")} });
        defer ui.close(column);
        ui.write("Upright", .{});
        const result = ui.slider(.named("upright"), .{ .value = self.upright, .orientation = .vertical, .name = "Upright" });
        if (result.changed) |value| {
            self.upright = value;
            std.log.info("upright: {d:.2}", .{value});
        }
        ui.print("{d:.2}", .{self.upright}, .{});
    }
};

/// A label, a slider and its value in a row, and the value a click, a drag
/// or a key set.
fn row(ui: *zui.Ui, is_plain: bool, comptime name: []const u8, label: []const u8, value: f32, comptime digits: u8, options: zui.slider.Options) ?f32 {
    const line = ui.open(if (is_plain) .{ .id = .named(name ++ "-row"), .direction = .row, .align_cross = .center, .gap = 16 } else .{ .id = .named(name ++ "-row"), .classes = &.{.named("row")} });
    defer ui.close(line);
    {
        const caption = ui.open(if (is_plain) .{ .width = .{ .fixed = 120 } } else .{ .classes = &.{.named("caption")} });
        defer ui.close(caption);
        ui.write(label, .{});
    }
    const result = ui.slider(.named(name), options);
    ui.print("{d:." ++ std.fmt.comptimePrint("{d}", .{digits}) ++ "}", .{value}, .{});
    const changed = result.changed orelse return null;
    std.log.info(name ++ ": {d:.2}", .{changed});
    return changed;
}
