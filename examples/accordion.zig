//! Opens a window of three sections, each a header and a panel. A click on
//! a header opens its panel from no height to the height of its text, and a
//! second click closes it, by a transition of `height` to and from `auto`
//! that `interpolate-size: allow-keywords` allows, all in
//! `examples/accordion.css`.
//!
//! The program changes a class when a click lands. The frame of the click
//! lays the panel out at `auto` to find the height it moves to, and no
//! frame after it runs app code. When the window closes the example logs
//! how often the app woke, how many frames it drew, how many times a view's
//! body ran, and how many tapes were laid out.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.accordion" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes, {d} layouts, {d} segments painted", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
        app.stats.layouts,
        app.stats.segments_painted,
    });
    const window = try app.openWindow(Accordion, .{}, .{ .title = "Accordion", .size = .{ .w = 520, .h = 460 } });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(@embedFile("accordion.css"), &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("examples/accordion.css:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const sections = [_]struct { title: []const u8, lines: []const []const u8 }{
    .{ .title = "What moves", .lines = &.{ "The panel's height, from none to auto.", "Its text keeps its place inside it." } },
    .{ .title = "What runs", .lines = &.{ "The body runs once for the click.", "Each frame after it lays the window out.", "No frame runs app code." } },
    .{ .title = "Where it stops", .lines = &.{"At the height its text lays out at."} },
};

const Accordion = struct {
    /// Which sections are open.
    open: [sections.len]bool = @splat(false),

    pub const Props = struct {};

    pub fn render(self: *Accordion, ui: *zui.Ui, _: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        for (sections, &self.open, 0..) |section, *is_open, i| {
            const box = ui.open(.{ .id = .index(i), .classes = if (is_open.*) classes(&.{ "section", "open" }) else classes(&.{"section"}) });
            defer ui.close(box);
            const header = ui.open(.{ .id = .named("header"), .classes = classes(&.{"header"}), .clickable = true });
            const title = ui.open(.{ .classes = classes(&.{"title"}) });
            ui.write(section.title, .{});
            ui.close(title);
            if (ui.wasClicked(header)) is_open.* = !is_open.*;
            ui.close(header);
            const panel = ui.open(.{ .classes = classes(&.{"panel"}) });
            defer ui.close(panel);
            const body = ui.open(.{ .classes = classes(&.{"body"}) });
            defer ui.close(body);
            for (section.lines) |line| {
                const row = ui.open(.{ .classes = classes(&.{"line"}) });
                defer ui.close(row);
                ui.write(line, .{});
            }
        }
    }
};
