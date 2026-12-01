//! Call site 5 of the design: a menu anchored to a button, in a window with
//! a page under it.
//!
//! A click on `•••` opens the menu 4 below the button, in the top layer,
//! over the page that the window declares after the bar. Opening it moves
//! the focus to its first item. Escape, a press outside it, or a choice
//! closes it, and the focus goes back to the button. A press outside
//! reaches nothing under the menu, so the page counts no click for it. The
//! arrows move the focus through the items and wrap, and F2, Ctrl+D and
//! Delete choose an item from the keyboard. The page shows what the menu
//! did to the document.
//!
//! When the window closes, the example logs how often the app woke, how
//! many frames it drew and how many times a view's body ran, and the
//! document's state.
//!
//! `DocMenu` is the design's own, but for what the API names otherwise:
//! `zui.input.keymap` and its kin for `zui.keymap`, `focus` for `focused`,
//! no `actions` field, since `Ui.takeAction` takes the actions that the
//! element's key context binds, and one element around the trigger and the
//! menu, since a body declares one element at its top.
//! `examples/inspector.zig` mounts it too.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;
const Id = zui.Tape.Id;
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var doc: Document = .{};
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.menu" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes; renaming {}, {d} copies, trashed {}", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
        doc.renaming,
        doc.copies,
        doc.trashed,
    });
    _ = try app.openWindow(Window, .{ .doc = &doc }, .{ .title = "Menu", .size = .{ .w = 720, .h = 420 }, .keymap = &keymap });
    try app.run();
}

pub const theme = struct {
    pub const page: Color = .rgb(0xf3f4f6);
    pub const bar: Color = .rgb(0xffffff);
    pub const text: Color = .rgb(0x111827);
    pub const muted: Color = .rgb(0x6b7280);
    pub const accent: Color = .rgb(0x2563eb);
    pub const surface: Color = .rgb(0xffffff);
    pub const surface_alt: Color = .rgb(0xe8ecf4);
    pub const row_hover: Color = .rgb(0xdbe4ff);
    pub const edge: Color = .rgb(0xd1d5db);
    pub const popover_shadow: zui.style.Shadow = .{ .offset = .{ .x = 0, .y = 4 }, .blur = 16, .color = .rgba(0x00000040) };
};

// 5. A menu anchored to a button. It closes on an outside press and on Escape,
// bound to `dismiss` in the "menu" context. Opening it moves focus inside;
// closing it returns focus to the trigger.

pub const actions = struct {
    pub const rename = zui.input.Action.named("doc.rename");
    pub const duplicate = zui.input.Action.named("doc.duplicate");
    pub const trash = zui.input.Action.named("doc.trash");
};
pub const keymap = zui.input.default_keymap ++ zui.input.keymap(.{
    .{ "escape", zui.input.actions.dismiss, "menu" },
    .{ "down", zui.input.actions.focus_next, "menu" },
    .{ "up", zui.input.actions.focus_prev, "menu" },
    .{ "f2", actions.rename, "menu" },
    .{ "ctrl+d", actions.duplicate, "menu" },
    .{ "delete", actions.trash, "menu" },
});

pub const Document = struct { renaming: bool = false, trashed: bool = false, copies: u32 = 0 };
pub const DocMenu = struct {
    open: bool = false,
    pub const Props = struct { doc: *Document };
    pub fn render(self: *DocMenu, ui: *Ui, props: Props) !void {
        const root = ui.open(.{});
        defer ui.close(root);
        const trigger = ui.open(.{ .id = .named("trigger"), .padding = .symmetric(8, 4), .radius = .all(4), .hover = .{ .background = theme.row_hover }, .clickable = true, .focusable = true });
        ui.write("•••", .{ .size = 18, .color = theme.text });
        ui.close(trigger);
        if (ui.wasClicked(trigger)) self.open = !self.open;
        if (!self.open) return;
        const menu = ui.open(.{ .id = .named("menu"), .position = .{ .anchored = .{ .to = trigger, .side = .bottom, .alignment = .start, .gap = 4 } }, .dismiss = .outside_press, .key_context = .named("menu"), .autofocus = true, .width = .{ .fixed = 200 }, .padding = .all(4), .radius = .all(8), .background = theme.surface, .shadow = theme.popover_shadow });
        defer ui.close(menu);
        var chosen: ?zui.input.Action = ui.takeAction(menu);
        if (ui.wasDismissed(menu)) chosen = zui.input.actions.dismiss;
        if (menuItem(ui, "Rename", "F2", .named("rename"))) chosen = actions.rename;
        if (menuItem(ui, "Duplicate", "Ctrl+D", .named("duplicate"))) chosen = actions.duplicate;
        if (menuItem(ui, "Move to trash", "Del", .named("trash"))) chosen = actions.trash;
        const action = chosen orelse return;
        self.open = false;
        switch (action) {
            actions.rename => props.doc.renaming = true,
            actions.duplicate => props.doc.copies += 1,
            actions.trash => props.doc.trashed = true,
            else => {},
        }
    }
};

fn menuItem(ui: *Ui, label: []const u8, shortcut: []const u8, id: Id) bool {
    const item = ui.open(.{ .id = id, .direction = .row, .width = .fill, .padding = .symmetric(8, 4), .radius = .all(4), .hover = .{ .background = theme.row_hover }, .focus = .{ .background = theme.row_hover }, .clickable = true, .focusable = true });
    defer ui.close(item);
    ui.write(label, .{ .width = .fill, .size = 15, .color = theme.text });
    ui.write(shortcut, .{ .size = 15, .color = theme.muted });
    return ui.wasClicked(item);
}

/// A bar with the menu's trigger and the document's name, over a page that
/// counts the clicks it takes and shows the document's state.
const Window = struct {
    pub const Props = struct { doc: *Document };

    pub fn render(_: *Window, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = theme.page });
        defer ui.close(root);
        {
            const bar = ui.open(.{ .direction = .row, .width = .fill, .padding = .symmetric(16, 10), .gap = 12, .align_cross = .center, .background = theme.bar, .border = .{ .widths = .{ .bottom = 1 }, .color = theme.edge } });
            defer ui.close(bar);
            _ = ui.mount(DocMenu, .{ .doc = props.doc }, .{ .id = .named("doc-menu") });
            ui.write("Quarterly report.txt", .{ .size = 16, .color = theme.text });
        }
        const doc = props.doc.*;
        _ = ui.mount(Page, .{ .renaming = doc.renaming, .copies = doc.copies, .trashed = doc.trashed }, .{ .id = .named("page"), .width = .fill, .height = .fill });
    }
};

/// The page: a clickable sheet that counts its clicks, with the document's
/// state on it.
const Page = struct {
    clicks: u32 = 0,

    pub const Props = struct { renaming: bool, copies: u32, trashed: bool };

    pub fn render(self: *Page, ui: *Ui, props: Props) !void {
        const area = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(24) });
        defer ui.close(area);
        const sheet = ui.open(.{ .id = .named("sheet"), .width = .fill, .height = .fill, .padding = .all(24), .gap = 10, .radius = .all(8), .background = theme.surface_alt, .clickable = true });
        defer ui.close(sheet);
        if (ui.wasClicked(sheet)) self.clicks += 1;
        ui.print("Clicks on the page: {d}", .{self.clicks}, .{ .size = 18, .color = theme.text });
        ui.write(if (props.renaming) "Renaming: yes" else "Renaming: no", .{ .size = 16, .color = theme.muted });
        ui.print("Copies: {d}", .{props.copies}, .{ .size = 16, .color = theme.muted });
        ui.write(if (props.trashed) "In the trash: yes" else "In the trash: no", .{ .size = 16, .color = theme.muted });
    }
};
