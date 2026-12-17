//! A list of forty rooms in a scroll, and a button that asks for a
//! recovery key in a modal dialog that `Ui.openModal` declares, which holds
//! a secret field and two buttons. The dialog is open while the body
//! declares it. While it shows, the rooms under it take no click, no wheel
//! and no key, Tab goes round its field and buttons alone, and the list
//! keeps its scroll and runs no body. Enter in the field or Save keeps the
//! key, and Cancel, Escape or a press on the dimmed window around the
//! dialog closes it, each because the body declares it no more. The focus
//! then goes back to the button that asked.
//!
//! The sheet sizes and dims nothing but the dialog and its `::backdrop`.
//! The status line under the list says what the last answer did, and
//! never shows the key.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;

const keymap = zui.input.default_keymap ++ zui.field.keymap;

pub fn main(init: std.process.Init) !void {
    var keys: Keys = .{};
    defer keys.deinit(init.gpa);
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.modal" });
    defer app.deinit();
    const window = try app.openWindow(Rooms, .{ .keys = &keys, .gpa = init.gpa }, .{ .title = "Modal", .size = .{ .w = 480, .h = 360 }, .keymap = &keymap });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    for (diagnostics.errors) |dropped| std.log.warn("sheet:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

/// The dialog's look and its backdrop, which a sheet alone styles.
const sheet =
    \\dialog:modal { width: 320px; padding: 20px; gap: 12px; background-color: #ffffff; border-radius: 8px; }
    \\dialog::backdrop { background-color: rgba(15, 23, 42, 0.5); }
;

const classes: zui.theme.Classes = .init(.light);

/// What the last answer did.
const Status = union(enum) {
    none,
    saved: usize,
    cancelled,
    opened: usize,
};

/// The key's text and its caret, which the app owns, and what the dialog
/// last did.
const Keys = struct {
    text: std.ArrayList(u8) = .empty,
    field: zui.edit.Field = .{},
    is_asking: bool = false,
    status: Status = .none,

    fn deinit(keys: *Keys, gpa: Allocator) void {
        keys.text.deinit(gpa);
    }

    /// Keeps the length of the key, and forgets its text.
    fn save(keys: *Keys) void {
        keys.status = .{ .saved = std.unicode.utf8CountCodepoints(keys.text.items) catch keys.text.items.len };
        keys.forget();
    }

    fn forget(keys: *Keys) void {
        keys.text.clearRetainingCapacity();
        keys.field = .{};
        keys.is_asking = false;
    }
};

/// The window: the button that asks, the rooms, the status line and, while
/// it asks, the dialog.
const Rooms = struct {
    pub const Props = struct { keys: *Keys, gpa: Allocator };

    pub fn render(_: *Rooms, ui: *Ui, props: Props) !void {
        const keys = props.keys;
        var page_box = classes.surface;
        page_box.width = .fill;
        page_box.height = .fill;
        const page = ui.open(page_box);
        defer ui.close(page);
        ui.styleText(classes.text);
        if (button(ui, .named("ask"), "Enter recovery key", .accent)) keys.is_asking = true;
        _ = ui.mount(List, .{ .status = &keys.status }, .{ .id = .named("rooms"), .width = .fill, .height = .fill });
        switch (keys.status) {
            .none => ui.write("No key yet", .{ .color = .rgb(0x52525b) }),
            .saved => |length| ui.print("Saved a key of {d} characters", .{length}, .{}),
            .cancelled => ui.write("Cancelled", .{}),
            .opened => |room| ui.print("Opened room {d}", .{room + 1}, .{}),
        }
        if (keys.is_asking) ask(ui, keys, props.gpa);
    }

    fn ask(ui: *Ui, keys: *Keys, gpa: Allocator) void {
        const dialog = ui.openModal(.{ .id = .named("recovery") }, .{ .name = "Enter your recovery key" });
        defer ui.close(dialog.node);
        ui.write("Enter your recovery key", classes.heading);
        const key = ui.textField(.named("key"), &keys.field, .{ .text = &keys.text, .gpa = gpa, .placeholder = "Recovery key", .is_secret = true });
        ui.autofocus(key.node);
        const row = ui.open(.{ .direction = .row, .gap = 8 });
        const is_cancelled = button(ui, .named("cancel"), "Cancel", .quiet);
        const is_saved = button(ui, .named("save"), "Save", .accent);
        ui.close(row);
        if (key.submitted or is_saved) {
            keys.save();
        } else if (is_cancelled or dialog.was_cancelled) {
            keys.forget();
            keys.status = .cancelled;
        }
    }
};

/// Forty rooms, each a row that a click opens, in a scroll that keeps its
/// place while a dialog stands over it.
const List = struct {
    pub const Props = struct { status: *Status };

    pub fn render(_: *List, ui: *Ui, props: Props) !void {
        const scroll = ui.open(.{ .id = .named("scroll"), .width = .fill, .height = .fill, .scroll = .vertical });
        defer ui.close(scroll);
        for (0..40) |i| {
            const row = ui.open(.{ .id = .index(i), .width = .fill, .padding = .all(8), .clickable = true, .background = .rgb(if (i % 2 == 0) 0xeff6ff else 0xffffff) });
            defer ui.close(row);
            ui.print("Room {d}", .{i + 1}, .{});
            if (ui.wasClicked(row)) props.status.* = .{ .opened = i };
        }
    }
};

const Kind = enum { accent, quiet };

/// A button of the theme with `label` in it, which says it is a button to
/// a screen reader. Returns whether it was clicked.
fn button(ui: *Ui, id: zui.Tape.Id, label: []const u8, kind: Kind) bool {
    var box = switch (kind) {
        .accent => classes.button,
        .quiet => classes.button.with(classes.quiet),
    };
    box.id = id;
    const node = ui.open(box);
    defer ui.close(node);
    ui.styleText(switch (kind) {
        .accent => classes.button_text,
        .quiet => classes.quiet_text,
    });
    ui.write(label, .{});
    ui.describe(node, .{ .role = .button });
    return ui.wasClicked(node);
}
