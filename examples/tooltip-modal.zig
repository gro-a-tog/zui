//! A bar of three tools that explain themselves in tooltips, over a list
//! of rooms, and a security dialog that S opens as a modal over them. The
//! dialog's Close button has a tooltip of its own, and Escape, Close or a
//! press on the dimmed window around the dialog closes it.
//!
//! A tooltip shows only over the element under the pointer: with the
//! pointer resting on a tool, S opens the dialog over it, and the tool's
//! tooltip, which was waiting or showing, stops, since the dialog makes the
//! window under it inert. A tool recedes while it is pressed, with a
//! transform that lays it out again, as the tools of a Matrix client did
//! when a key after a click on one opened a dialog and its tooltip showed
//! over the backdrop.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;

pub fn main(init: std.process.Init) !void {
    var state: State = .{};
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.tooltip-modal" });
    defer app.deinit();
    const window = try app.openWindow(Rooms, .{ .state = &state }, .{ .title = "Tooltips under a dialog", .size = .{ .w = 480, .h = 360 }, .keymap = &keymap });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    for (diagnostics.errors) |dropped| std.log.warn("sheet:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

pub const actions = struct {
    pub const security = zui.input.Action.named("tooltip-modal.security");
};

const keymap = zui.input.default_keymap ++ zui.input.keymap(.{
    .{ "s", actions.security },
});

/// The tools' look, which recedes while pressed, the dialog's, and its
/// backdrop's.
const sheet =
    \\.tool { padding: 6px 12px; border-radius: 6px; }
    \\.tool:hover { background-color: #e4e4e7; }
    \\.tool:active { background-color: #d4d4d8; transform: scale(0.94); }
    \\dialog:modal { width: 320px; padding: 20px; gap: 12px; background-color: #ffffff; border-radius: 8px; }
    \\dialog::backdrop { background-color: rgba(15, 23, 42, 0.5); }
;

const classes: zui.theme.Classes = .init(.light);

/// Whether the dialog shows, and how many times a tool was clicked.
const State = struct {
    is_security_shown: bool = false,
    clicks: u32 = 0,
};

const Rooms = struct {
    pub const Props = struct { state: *State };

    pub fn render(_: *Rooms, ui: *Ui, props: Props) !void {
        const state = props.state;
        var page_box = classes.surface;
        page_box.width = .fill;
        page_box.height = .fill;
        page_box.gap = 8;
        const page = ui.open(page_box);
        defer ui.close(page);
        ui.styleText(classes.text);
        if (ui.wasAction(actions.security)) state.is_security_shown = true;
        {
            const bar = ui.open(.{ .direction = .row, .width = .fill, .padding = .symmetric(16, 10), .gap = 4, .align_cross = .center });
            defer ui.close(bar);
            ui.write("Rooms", .{ .width = .fill, .size = 18 });
            tool(ui, state, .named("new"), "New", "New room");
            tool(ui, state, .named("keys"), "Keys", "Keyboard shortcuts");
            tool(ui, state, .named("account"), "Account", "Your account");
        }
        {
            const list = ui.open(.{ .width = .fill, .padding = .symmetric(16, 0), .gap = 8 });
            defer ui.close(list);
            for (0..8) |i| ui.print("Room {d}", .{i + 1}, .{});
            ui.print("Press S for the security dialog. Tools clicked: {d}", .{state.clicks}, .{ .color = .rgb(0x52525b) });
        }
        if (state.is_security_shown) security(ui, state);
    }

    fn security(ui: *Ui, state: *State) void {
        const dialog = ui.openModal(.{ .id = .named("security") }, .{ .name = "Security" });
        defer ui.close(dialog.node);
        ui.write("Security", classes.heading);
        ui.write("This device is verified.", .{ .width = .fill, .wrap = .words });
        const close = ui.open(.{ .id = .named("close"), .clickable = true, .focusable = true, .classes = &.{.named("tool")} });
        ui.write("Close", .{});
        ui.close(close);
        ui.tooltip(close, "Close the dialog (Escape)", .{});
        if (ui.wasClicked(close) or dialog.was_cancelled) state.is_security_shown = false;
    }
};

/// A tool of the bar with `label` in it and a tooltip of `tip`, which
/// counts its clicks.
fn tool(ui: *Ui, state: *State, id: zui.Tape.Id, label: []const u8, tip: []const u8) void {
    const node = ui.open(.{ .id = id, .clickable = true, .focusable = true, .classes = &.{.named("tool")} });
    ui.write(label, .{});
    ui.close(node);
    ui.describe(node, .{ .role = .button, .name = label });
    ui.tooltip(node, tip, .{});
    if (ui.wasClicked(node)) state.clicks += 1;
}
