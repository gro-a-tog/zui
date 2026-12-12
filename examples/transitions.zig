//! Opens a window with three changes that show as view transitions: a list
//! whose rows glide to their new places when it is reordered, a card that
//! grows into a page and back, and a panel that slides over the last one.
//! Each is a name that `examples/transitions.css` gives an element and one
//! call of `Ui.startViewTransition` where the click changes the state.
//!
//! The frame of a click keeps what the window drew, runs the body, and
//! starts the pictures. No frame after it runs app code until the
//! transition ends. When the window closes the example logs how often the
//! app woke, how many frames it drew, and how many times a view's body ran.
//!
//! Under the panel a chip says what the transition of its own color did
//! last. The view asks with `Ui.motionEvent`, and its body runs once when
//! the color starts to change and once when it has arrived.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.transitions" });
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
    const window = try app.openWindow(Transitions, .{}, .{ .title = "View transitions", .size = .{ .w = 780, .h = 420 } });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(@embedFile("transitions.css"), &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("examples/transitions.css:{f}", .{diagnostics.fmt(dropped)});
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

const fruits = [_][]const u8{ "Apple", "Banana", "Cherry", "Damson", "Elderberry" };
const items = [_][]const u8{ "Violet", "Teal", "Amber" };
const item_classes = [_][]const zui.Tape.Class{ classes(&.{ "card", "item-0" }), classes(&.{ "card", "item-1" }), classes(&.{ "card", "item-2" }) };
const sheet_classes = [_][]const zui.Tape.Class{ classes(&.{ "sheet", "item-0" }), classes(&.{ "sheet", "item-1" }), classes(&.{ "sheet", "item-2" }) };
const panel_classes = [_][]const zui.Tape.Class{ classes(&.{ "panel", "panel-0" }), classes(&.{ "panel", "panel-1" }), classes(&.{ "panel", "panel-2" }) };

const Transitions = struct {
    /// The rows of the list, in the order they show.
    order: [fruits.len]u8 = .{ 0, 1, 2, 3, 4 },
    /// The item whose page shows, or none while the cards do.
    picked: ?u8 = null,
    /// Which panel shows.
    panel: u8 = 0,
    /// What the chip reads once its transition did something.
    heard: [48]u8 = undefined,
    heard_len: usize = 0,

    pub const Props = struct {};

    pub fn render(self: *Transitions, ui: *zui.Ui, _: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        self.list(ui);
        self.cards(ui);
        self.panels(ui);
    }

    /// A list that a click reorders: each row moves to where it lies now.
    fn list(self: *Transitions, ui: *zui.Ui) void {
        const column = ui.open(.{ .id = .named("list"), .classes = classes(&.{"column"}) });
        defer ui.close(column);
        if (button(ui, .named("reorder"), "Reorder")) {
            std.mem.rotate(u8, &self.order, 2);
            std.mem.swap(u8, &self.order[0], &self.order[3]);
            ui.startViewTransition();
        }
        for (self.order) |fruit| {
            const row = ui.open(.{ .id = .index(fruit), .classes = classes(&.{"row"}) });
            defer ui.close(row);
            label(ui, "label", fruits[fruit]);
        }
    }

    /// Three cards, or the page of the one that was clicked.
    fn cards(self: *Transitions, ui: *zui.Ui) void {
        const column = ui.open(.{ .id = .named("cards"), .classes = classes(&.{"column"}) });
        defer ui.close(column);
        label(ui, "heading", if (self.picked == null) "Click a card" else "Click the page");
        if (self.picked) |item| {
            const sheet = ui.open(.{ .id = .named("page"), .classes = sheet_classes[item], .clickable = true });
            defer ui.close(sheet);
            label(ui, "label", items[item]);
            label(ui, "text", "The card grew into this page.");
            if (ui.wasClicked(sheet)) {
                self.picked = null;
                ui.startViewTransition();
            }
            return;
        }
        const grid = ui.open(.{ .classes = classes(&.{"cards"}) });
        defer ui.close(grid);
        for (items, 0..) |name, item| {
            const card = ui.open(.{ .id = .index(item), .classes = item_classes[item], .clickable = true });
            defer ui.close(card);
            label(ui, "label", name);
            if (ui.wasClicked(card)) {
                self.picked = @intCast(item);
                ui.startViewTransition();
            }
        }
    }

    /// A panel that the next one slides over.
    fn panels(self: *Transitions, ui: *zui.Ui) void {
        const column = ui.open(.{ .id = .named("panels"), .classes = classes(&.{"column"}) });
        defer ui.close(column);
        if (button(ui, .named("next"), "Next panel")) {
            self.panel = (self.panel + 1) % 3;
            ui.startViewTransition();
        }
        {
            const panel = ui.open(.{ .classes = panel_classes[self.panel] });
            defer ui.close(panel);
            label(ui, "label", items[self.panel]);
            label(ui, "text", "The next panel slides over this one.");
        }
        self.chip(ui);
    }

    /// A chip whose color a hover changes in 300 milliseconds, and which
    /// reads what that transition did last.
    fn chip(self: *Transitions, ui: *zui.Ui) void {
        const box = ui.open(.{ .id = .named("chip"), .classes = classes(&.{"chip"}) });
        defer ui.close(box);
        if (ui.motionEvent(box)) |event| {
            const text = std.mem.print(&self.heard, "Its color: {t} at {d} ms", .{ event.kind, event.elapsed.toMilliseconds() }) catch "";
            self.heard_len = text.len;
        }
        label(ui, "label", if (self.heard_len == 0) "Hover this chip" else self.heard[0..self.heard_len]);
    }
};

/// A button that reads `text`, and whether the event is a click on it.
fn button(ui: *zui.Ui, id: zui.Tape.Id, text: []const u8) bool {
    const box = ui.open(.{ .id = id, .classes = classes(&.{"button"}), .clickable = true });
    defer ui.close(box);
    label(ui, "label", text);
    return ui.wasClicked(box);
}

/// A line of `text` with the class `class`.
fn label(ui: *zui.Ui, comptime class: []const u8, text: []const u8) void {
    const line = ui.open(.{ .classes = classes(&.{class}) });
    defer ui.close(line);
    ui.write(text, .{});
}
