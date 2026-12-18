//! A menu and a modal dialog that a sheet styles: a blue ring shows on an
//! element only while it matches `:focus-visible`, and a pale background
//! shows on it while it matches `:focus`, so a picture tells the focus that
//! shows from the focus that does not.
//!
//! A click on `Actions` opens a menu of three items under it, whose first
//! item takes the focus as it opens. A click on an item, a press outside
//! it or Escape closes it, and the focus goes back to `Actions`. A click on
//! `Ask` opens a dialog whose `Keep` takes the focus, and its buttons,
//! Escape or a press on its backdrop close it, and the focus goes back to
//! `Ask`. Used with the pointer alone, neither rings anything; with Tab,
//! Enter, the arrows and Escape, each focus they reach rings, as a browser
//! shows the focus (.audit/probes/focus-visible/README.md). The line at the
//! bottom says what the last click or key picked.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;
const Id = zui.Tape.Id;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.focus-ring" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    const window = try app.openWindow(Page, .{}, .{ .title = "Focus ring", .size = .{ .w = 640, .h = 400 }, .keymap = &keymap });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    for (diagnostics.errors) |dropped| std.log.warn("sheet:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

const keymap = zui.input.default_keymap ++ zui.input.keymap(.{
    .{ "escape", zui.input.actions.dismiss, "menu" },
    .{ "down", zui.input.actions.focus_next, "menu" },
    .{ "up", zui.input.actions.focus_prev, "menu" },
});

const sheet =
    \\.page { padding: 24px; gap: 16px; background-color: #ffffff; color: #111827; font-size: 18px; }
    \\.button { padding: 8px 16px; border: 4px solid #d1d5db; border-radius: 8px; background-color: #ffffff; }
    \\.menu { padding: 6px; gap: 4px; width: 240px; border: 1px solid #d1d5db; border-radius: 8px; background-color: #ffffff; }
    \\.item { padding: 6px 10px; border: 4px solid #ffffff; border-radius: 6px; }
    \\.button:focus, .item:focus { background-color: #fde68a; }
    \\.button:focus-visible, .item:focus-visible { border-color: #2563eb; }
    \\.status { color: #4b5563; }
    \\dialog:modal { padding: 20px; gap: 16px; border-radius: 8px; background-color: #ffffff; }
    \\dialog::backdrop { background-color: rgba(15, 23, 42, 0.4); }
;

/// What the last click or key picked.
const Picked = enum { nothing, copy, reply, delete, kept, deleted, dismissed };

/// The page: a row with the menu's button and the dialog's button, and the
/// line that says what was picked, under the menu and the dialog while
/// they are open.
const Page = struct {
    is_menu_open: bool = false,
    is_asking: bool = false,
    picked: Picked = .nothing,

    pub const Props = struct {};

    pub fn render(page: *Page, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("page")} });
        defer ui.close(root);
        {
            const row = ui.open(.{ .direction = .row, .gap = 16 });
            defer ui.close(row);
            const actions = button(ui, .named("actions"), "Actions");
            if (ui.wasClicked(actions)) page.is_menu_open = !page.is_menu_open;
            if (page.is_menu_open) page.menu(ui, actions);
            if (ui.wasClicked(button(ui, .named("ask"), "Ask"))) page.is_asking = true;
        }
        const status = ui.open(.{ .classes = &.{.named("status")} });
        ui.print("Picked: {t}", .{page.picked}, .{});
        ui.close(status);
        if (page.is_asking) page.ask(ui);
    }

    fn menu(page: *Page, ui: *Ui, anchor: Ui.Node) void {
        const node = ui.open(.{
            .id = .named("menu"),
            .position = .{ .anchored = .{ .to = anchor, .side = .bottom, .alignment = .start, .gap = 4 } },
            .dismiss = .outside_press,
            .key_context = .named("menu"),
            .autofocus = true,
            .classes = &.{.named("menu")},
        });
        defer ui.close(node);
        var picked: ?Picked = if (ui.wasDismissed(node)) .dismissed else null;
        if (item(ui, .named("copy"), "Copy the text")) picked = .copy;
        if (item(ui, .named("reply"), "Reply")) picked = .reply;
        if (item(ui, .named("delete"), "Delete")) picked = .delete;
        page.picked = picked orelse return;
        page.is_menu_open = false;
    }

    fn ask(page: *Page, ui: *Ui) void {
        const dialog = ui.openModal(.{ .id = .named("dialog") }, .{ .name = "Delete the message?" });
        defer ui.close(dialog.node);
        ui.write("Delete the message?", .{});
        const row = ui.open(.{ .direction = .row, .gap = 12 });
        const is_kept = ui.wasClicked(button(ui, .named("keep"), "Keep"));
        const is_deleted = ui.wasClicked(button(ui, .named("delete-message"), "Delete"));
        ui.close(row);
        if (is_kept) page.picked = .kept;
        if (is_deleted) page.picked = .deleted;
        if (dialog.was_cancelled) page.picked = .dismissed;
        if (is_kept or is_deleted or dialog.was_cancelled) page.is_asking = false;
    }
};

/// A button of class `button` with `label` in it.
fn button(ui: *Ui, id: Id, label: []const u8) Ui.Node {
    const node = ui.open(.{ .id = id, .clickable = true, .focusable = true, .classes = &.{.named("button")} });
    defer ui.close(node);
    ui.write(label, .{});
    ui.describe(node, .{ .role = .button });
    return node;
}

/// An item of the menu with `label` in it. Returns whether it was clicked.
fn item(ui: *Ui, id: Id, label: []const u8) bool {
    const node = ui.open(.{ .id = id, .width = .fill, .clickable = true, .focusable = true, .classes = &.{.named("item")} });
    defer ui.close(node);
    ui.write(label, .{});
    return ui.wasClicked(node);
}
