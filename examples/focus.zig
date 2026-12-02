//! Opens one window that shows what a body can learn of the keyboard's
//! focus and the keys, and moves the focus from code.
//!
//! Four fields stand in a row, each labelled with the tab index that
//! `Ui.tabIndex` gives it, so that Tab visits them in the order 1, 2, 3, 4
//! and not in the order they are declared. Two more stand in a box that
//! `Ui.tabGroup` makes a group, which keeps the focus inside it once the
//! focus is there. A button under the row gives the focus to
//! the field labelled 4 from code, as a body does with `Ui.focus`.
//!
//! Lines above the row say whether the window has the keyboard's focus,
//! which modifier keys are held, which key a field last heard go up, and
//! which field last gained and lost the focus. Only the views that ask
//! run for these: the row's view asks of releases and moves of the focus,
//! and a view of its own asks of the window and the modifiers.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.focus" });
    defer app.deinit();
    defer std.log.info("{d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    _ = try app.openWindow(Page, .{}, .{ .title = "Focus", .size = .{ .w = 640, .h = 360 } });
    try app.run();
}

const page_color: Color = .rgb(0x14161a);
const ink: Color = .rgb(0xe6e9ef);
const dim: Color = .rgb(0x8b93a1);

const look = struct {
    const field: Color = .rgb(0x262a33);
    const edge: Color = .rgb(0x3a404c);
    const focus_edge: Color = .rgb(0xf5a524);
    const button: Color = .rgb(0x3e63dd);
    const button_hover: Color = .rgb(0x30a46c);
    const group: Color = .rgb(0x1d2027);
    const active: Color = .rgb(0x1f6f43);
    const inactive: Color = .rgb(0x7a2e2e);
};

/// The window: the window's state and the keys' above, the fields under.
const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(24), .gap = 16, .background = page_color });
        defer ui.close(root);
        _ = ui.mount(Status, .{}, .{ .id = .named("status"), .width = .fill });
        _ = ui.mount(Fields, .{}, .{ .id = .named("fields"), .width = .fill });
    }
};

/// Whether the window has the keyboard's focus, and the modifiers held. It
/// runs when either changes, and for nothing else.
const Status = struct {
    pub const Props = struct {};

    pub fn render(_: *Status, ui: *zui.Ui, _: Props) !void {
        const is_focused = ui.isWindowFocused();
        const column = ui.open(.{ .width = .fill, .gap = 8 });
        defer ui.close(column);
        {
            const badge = ui.open(.{ .padding = .symmetric(12, 6), .radius = .all(6), .background = if (is_focused) look.active else look.inactive });
            defer ui.close(badge);
            ui.write(if (is_focused) "Window has the keyboard's focus" else "Window lost the keyboard's focus", .{ .size = 16, .color = ink });
        }
        const mods = ui.modifiers();
        ui.print("Held: {s}{s}{s}{s}{s}", .{
            if (mods.ctrl) "ctrl " else "",
            if (mods.shift) "shift " else "",
            if (mods.alt) "alt " else "",
            if (mods.super) "super " else "",
            if (@backingInt(mods) == 0) "none" else "",
        }, .{ .size = 16, .color = ink });
    }
};

/// The fields in a custom tab order, the tab group, and the button that
/// moves the focus from code. It keeps what it last heard.
const Fields = struct {
    released: ?zui.input.Keystroke = null,
    gained: ?u8 = null,
    lost: ?u8 = null,

    pub const Props = struct {};

    /// The label of each field of the row, which is its tab index, in the
    /// order the fields are declared.
    const order = [_]u8{ 3, 1, 4, 2 };

    pub fn render(self: *Fields, ui: *zui.Ui, _: Props) !void {
        const column = ui.open(.{ .width = .fill, .gap = 12 });
        defer ui.close(column);
        var released: [32]u8 = undefined;
        ui.print("Released: {s}", .{if (self.released) |keystroke| describe(&released, keystroke) else "nothing yet"}, .{ .size = 16, .color = ink });
        ui.print("Gained the focus: {s}   Lost it: {s}", .{ name(self.gained), name(self.lost) }, .{ .size = 16, .color = dim });

        var last: ?zui.Ui.Node = null;
        {
            const row = ui.open(.{ .direction = .row, .gap = 12 });
            defer ui.close(row);
            for (order) |index| {
                const node = self.field(ui, .index(index), index, index);
                if (index == 4) last = node;
            }
        }
        {
            const group = ui.open(.{ .id = .named("group"), .direction = .row, .gap = 12, .padding = .all(8), .radius = .all(8), .background = look.group });
            defer ui.close(group);
            ui.tabGroup(group);
            ui.write("Group", .{ .size = 14, .color = dim });
            for ("xy") |letter| _ = self.field(ui, .index(letter), letter, 0);
        }
        const button = ui.open(.{
            .id = .named("focus_four"),
            .padding = .symmetric(16, 8),
            .radius = .all(6),
            .background = look.button,
            .hover = .{ .background = look.button_hover },
            .clickable = true,
        });
        defer ui.close(button);
        ui.write("Focus field 4", .{ .size = 16, .color = ink });
        if (ui.wasClicked(button)) ui.focus(last.?);
    }

    /// Declares a focusable field labelled `label`, a tab index or a
    /// letter, at `tab_index` in the order, and notes what it hears.
    fn field(self: *Fields, ui: *zui.Ui, id: zui.Tape.Id, label: u8, tab_index: i16) zui.Ui.Node {
        const node = ui.open(.{
            .id = id,
            .width = .{ .fixed = 56 },
            .height = .{ .fixed = 40 },
            .align_main = .center,
            .align_cross = .center,
            .radius = .all(6),
            .background = look.field,
            .border = .{ .widths = .all(3), .color = look.edge },
            .focus = .{ .border_color = look.focus_edge },
            .focusable = true,
        });
        defer ui.close(node);
        ui.tabIndex(node, tab_index);
        if (label < 10) ui.print("{d}", .{label}, .{ .size = 18, .color = ink }) else ui.print("{c}", .{label}, .{ .size = 18, .color = ink });
        if (ui.releasedKey(node)) |keystroke| self.released = keystroke;
        if (ui.wasFocused(node)) self.gained = label;
        if (ui.wasBlurred(node)) self.lost = label;
        return node;
    }
};

/// The label of a field that `Fields` noted, or a dash.
fn name(label: ?u8) []const u8 {
    const names = [_][]const u8{ "-", "1", "2", "3", "4" };
    const value = label orelse return names[0];
    return switch (value) {
        1...4 => names[value],
        'x' => "x",
        'y' => "y",
        else => "?",
    };
}

/// Writes `keystroke` as a keymap writes one, such as `shift+a`, into
/// `buffer`. A modifier key itself has no name in a keymap.
fn describe(buffer: []u8, keystroke: zui.input.Keystroke) []const u8 {
    if (keystroke.key == zui.input.Key.unidentified) return "a modifier key";
    var writer: std.Io.Writer = .fixed(buffer);
    const mods = keystroke.mods;
    if (mods.ctrl) writer.writeAll("ctrl+") catch {};
    if (mods.shift) writer.writeAll("shift+") catch {};
    if (mods.alt) writer.writeAll("alt+") catch {};
    if (mods.super) writer.writeAll("super+") catch {};
    if (std.enums.tagName(zui.input.Key, keystroke.key)) |key_name| {
        writer.writeAll(key_name) catch {};
    } else {
        const code_point = @backingInt(keystroke.key);
        if (code_point == ' ') {
            writer.writeAll("space") catch {};
        } else {
            writer.print("{u}", .{@as(u21, @intCast(code_point))}) catch {};
        }
    }
    return writer.buffered();
}
