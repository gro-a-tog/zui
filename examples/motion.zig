//! Opens one window of five motion studies after Meniscus's design
//! language, section 6.3, every one of them moved by `examples/motion.css`:
//!
//! - Press: the droplet squashes while it is held and springs back when it
//!   is let go, by the sheet's `:active` rule and its `spring()`.
//! - Merge: a click moves two droplets together and apart, drawn through a
//!   filter element of a blur and a color matrix, so they join with a neck.
//! - Emerge: a click opens a popover from its button through that filter.
//! - Stretch: a click sends a knob across its track, its leading edge
//!   ahead of its trailing edge, and a second click before it arrives sends
//!   it back from where it stands.
//! - Flow: a click on a row moves the selection to it, its leading edge
//!   first.
//!
//! The program changes a class when a click lands, and no code of it runs
//! while a study moves. With `--reduce` it asks for reduced motion, which
//! the desktop's setting asks for otherwise, and the sheet makes each study
//! a 120 millisecond crossfade. When the window closes it logs how often
//! the app woke, how many frames it drew, and how many times a view's body
//! ran, which stays near the number of clicks however many frames moved.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

/// The window's `<filter id="goo">`: a blur of 6.5 pixels and then a color
/// matrix that keeps the color and takes alpha `a` to `24a - 10`, so that
/// two shapes close enough join with a neck.
const filters = [_]zui.style.paint.FilterElement{.{ .id = "goo", .primitives = &.{ .{ .blur = 6.5 }, .{ .color_matrix = &steep } } }};
const steep: zui.style.paint.ColorMatrix = .{ .{ 1, 0, 0, 0, 0 }, .{ 0, 1, 0, 0, 0 }, .{ 0, 0, 1, 0, 0 }, .{ 0, 0, 0, 24, -10 } };

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const is_reduced = args.len >= 2 and std.mem.eql(u8, args[1], "--reduce");

    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.motion" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    const window = try app.openWindow(Studies, .{}, .{ .title = "Motion", .size = .{ .w = 880, .h = 600 }, .filters = &filters });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(@embedFile("motion.css"), &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("examples/motion.css:{f}", .{diagnostics.fmt(dropped)});
    if (is_reduced) window.content.setPreferences(.{ .is_motion_reduced = true });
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

const Studies = struct {
    is_merged: bool = false,
    is_open: bool = false,
    is_on: bool = false,
    /// The row the selection is on, and whether it last moved down.
    row: u2 = 0,
    is_down: bool = true,

    pub const Props = struct {};

    pub fn render(self: *Studies, ui: *zui.Ui, _: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        {
            const top = ui.open(.{ .classes = classes(&.{"row"}) });
            defer ui.close(top);
            press(ui);
            if (toggle(ui, "merge", self.is_merged, merge)) self.is_merged = !self.is_merged;
            if (toggle(ui, "emerge", self.is_open, emerge)) self.is_open = !self.is_open;
        }
        const bottom = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(bottom);
        if (toggle(ui, "stretch", self.is_on, stretch)) self.is_on = !self.is_on;
        self.flow(ui);
    }

    fn flow(self: *Studies, ui: *zui.Ui) void {
        const card = ui.open(.{ .id = .named("flow"), .classes = classes(&.{"card"}) });
        defer ui.close(card);
        {
            const stage = ui.open(.{ .classes = classes(&.{"stage"}) });
            defer ui.close(stage);
            const list = ui.open(.{ .classes = switch (self.row) {
                inline else => |row| if (self.is_down)
                    classes(&.{ "list", std.fmt.comptimePrint("at{d}", .{row}), "down" })
                else
                    classes(&.{ "list", std.fmt.comptimePrint("at{d}", .{row}), "up" }),
            } });
            defer ui.close(list);
            {
                const sel = ui.open(.{ .classes = classes(&.{"sel"}) });
                defer ui.close(sel);
                ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"selection"}) }));
                ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
            }
            inline for (0..4) |i| ui.close(ui.open(.{ .classes = classes(&.{ "ghost", "row-sel", std.fmt.comptimePrint("g{d}", .{i}) }) }));
            const items = ui.open(.{ .classes = classes(&.{"items"}) });
            defer ui.close(items);
            inline for (.{ "Inbox", "Drafts", "Sent", "Archive" }, 0..) |label, i| {
                const item = ui.open(.{ .id = .index(i), .classes = classes(&.{"item"}), .clickable = true });
                defer ui.close(item);
                ui.write(label, .{ .size = 14 });
                if (ui.wasClicked(item) and self.row != i) {
                    self.is_down = i > self.row;
                    self.row = i;
                }
            }
        }
        caption(ui, "Flow: click a row");
    }
};

/// The press study, which the sheet's `:active` rule moves with no click
/// of the program's.
fn press(ui: *zui.Ui) void {
    const card = ui.open(.{ .id = .named("press"), .classes = classes(&.{"card"}) });
    defer ui.close(card);
    {
        const stage = ui.open(.{ .classes = classes(&.{"stage"}) });
        defer ui.close(stage);
        ui.close(ui.open(.{ .id = .named("drop"), .classes = classes(&.{"drop"}), .clickable = true }));
    }
    caption(ui, "Press: hold the droplet");
}

/// A card that a click turns on and off, whose study `body` declares, and
/// whether a click landed on it.
fn toggle(ui: *zui.Ui, comptime name: []const u8, is_on: bool, comptime body: fn (*zui.Ui) void) bool {
    const card = ui.open(.{ .id = .named(name), .classes = if (is_on) classes(&.{ "card", "on" }) else classes(&.{"card"}), .clickable = true });
    defer ui.close(card);
    body(ui);
    return ui.wasClicked(card);
}

fn merge(ui: *zui.Ui) void {
    {
        const stage = ui.open(.{ .classes = classes(&.{ "stage", "merge" }) });
        defer ui.close(stage);
        {
            const pair = ui.open(.{ .classes = classes(&.{"pair"}) });
            defer ui.close(pair);
            ui.close(ui.open(.{ .classes = classes(&.{ "blob", "l" }) }));
            ui.close(ui.open(.{ .classes = classes(&.{ "blob", "r" }) }));
        }
        inline for (.{ classes(&.{ "ghost", "pairs", "apart", "rest" }), classes(&.{ "ghost", "pairs", "together", "moved" }) }) |names| {
            const ghost = ui.open(.{ .classes = names });
            defer ui.close(ghost);
            ui.close(ui.open(.{ .classes = classes(&.{ "blob", "l" }) }));
            ui.close(ui.open(.{ .classes = classes(&.{ "blob", "r" }) }));
        }
    }
    caption(ui, "Merge: click");
}

fn emerge(ui: *zui.Ui) void {
    {
        const stage = ui.open(.{ .classes = classes(&.{ "stage", "emerge" }) });
        defer ui.close(stage);
        ui.close(ui.open(.{ .classes = classes(&.{"pop"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"button"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{ "ghost", "full", "moved" }) }));
    }
    caption(ui, "Emerge: click");
}

fn stretch(ui: *zui.Ui) void {
    {
        const stage = ui.open(.{ .classes = classes(&.{"stage"}) });
        defer ui.close(stage);
        const track = ui.open(.{ .classes = classes(&.{"track"}) });
        defer ui.close(track);
        ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"knob"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{ "ghost", "end", "moved" }) }));
    }
    caption(ui, "Stretch: click");
}

fn caption(ui: *zui.Ui, text: []const u8) void {
    const line = ui.open(.{ .classes = classes(&.{"caption"}) });
    defer ui.close(line);
    ui.write(text, .{ .size = 13 });
}
