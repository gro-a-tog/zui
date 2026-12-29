//! A window of areas that do not start at their left and their top, styled by
//! `examples/scroll-sides.css`: a chat that stacks its messages upward from
//! the newest, a shelf that reads from right to left, and a strip of
//! `overflow: hidden` that only the buttons under it scroll. A message that
//! comes in shows at once in a chat at its newest, and moves nothing in one
//! that was scrolled back.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.scroll-sides" });
    defer app.deinit();
    defer std.log.info("{d} frames, {d} bodies rendered, {d} bodies in event passes", .{ app.stats.frames, app.stats.views_rendered, app.stats.event_views });
    const window = try app.openWindow(Page, .{}, .{ .title = "Scroll sides", .size = .{ .w = 960, .h = 600 } });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(@embedFile("scroll-sides.css"), &diagnostics);
    for (diagnostics.errors) |dropped| std.log.warn("scroll-sides.css:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

/// What the messages say, one after another.
const lines = [_][]const u8{
    "Is anyone at the station yet?",
    "I am, by the clock.",
    "The train is ten minutes late, so take your time and bring something warm to drink.",
    "On my way.",
    "Platform four now, not two.",
    "Found you!",
};

/// The numbers of the shelf, in Hebrew.
const numbers = [_][]const u8{ "אחת", "שתיים", "שלוש", "ארבע", "חמש", "שש", "שבע", "שמונה", "תשע", "עשר" };

const step_count = 6;

const Page = struct {
    /// How many messages the chat holds.
    messages: u32 = 40,
    /// The step that the strip shows.
    step: u32 = 0,

    pub const Props = struct {};

    pub fn render(page: *Page, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(root);
        {
            const column = ui.open(.{ .classes = &.{.named("column")} });
            defer ui.close(column);
            page.chat(ui);
        }
        const column = ui.open(.{ .classes = &.{.named("column")} });
        defer ui.close(column);
        shelf(ui);
        page.strip(ui);
    }

    /// Declares the messages from the newest to the oldest.
    fn chat(page: *Page, ui: *Ui) void {
        ui.write("A chat from its newest message up", .{});
        const list = ui.open(.{ .id = .named("chat"), .classes = &.{ .named("area"), .named("chat") } });
        var number = page.messages;
        while (number > 0) : (number -= 1) {
            const own: zui.Tape.Class = if (number % 3 == 0) .named("own") else .named("other");
            const message = ui.open(.{ .id = .index(number), .classes = &.{ .named("message"), own } });
            defer ui.close(message);
            ui.print("{d}. {s}", .{ number, lines[number % lines.len] }, .{});
        }
        ui.close(list);
        const row = ui.open(.{ .classes = &.{.named("buttons")} });
        defer ui.close(row);
        if (isPressed(ui, "receive", "A message comes in")) page.messages += 1;
        if (isPressed(ui, "newest", "To the newest")) ui.scrollTo(list, ui.scrollStart(list));
    }

    /// Declares the shelf, whose first card is at its right.
    fn shelf(ui: *Ui) void {
        ui.write("A shelf from right to left", .{});
        const row = ui.open(.{ .id = .named("shelf"), .classes = &.{ .named("area"), .named("shelf") } });
        defer ui.close(row);
        for (numbers, 0..) |number, i| {
            const card = ui.open(.{ .id = .index(i), .classes = &.{.named("card")}, .focusable = true });
            defer ui.close(card);
            ui.print("{d}", .{i + 1}, .{});
            ui.write(number, .{});
        }
    }

    /// Declares the strip, which shows one step, and the buttons that move it.
    fn strip(page: *Page, ui: *Ui) void {
        ui.write("A strip that only its buttons scroll", .{});
        const row = ui.open(.{ .id = .named("strip"), .classes = &.{ .named("area"), .named("strip") } });
        for (0..step_count) |i| {
            const step = ui.open(.{ .classes = &.{.named("step")} });
            defer ui.close(step);
            ui.print("Step {d} of {d}", .{ i + 1, step_count }, .{});
        }
        ui.close(row);
        const buttons = ui.open(.{ .classes = &.{.named("buttons")} });
        defer ui.close(buttons);
        const last = page.step;
        if (isPressed(ui, "back", "Back")) page.step -|= 1;
        if (isPressed(ui, "next", "Next")) page.step = @min(page.step + 1, step_count - 1);
        if (page.step != last) ui.scrollTo(row, .{ .x = @as(f32, @floatFromInt(page.step)) * step_width });
    }
};

/// How wide the sheet makes a step.
const step_width = 300;

/// Declares a button and returns whether a person pressed it.
fn isPressed(ui: *Ui, comptime id: []const u8, label: []const u8) bool {
    const button = ui.open(.{ .id = .named(id), .classes = &.{.named("button")}, .clickable = true, .focusable = true });
    defer ui.close(button);
    ui.write(label, .{});
    ui.describe(button, .{ .role = .button });
    return ui.wasClicked(button);
}
