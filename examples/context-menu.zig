//! A menu that a press of the right button opens where the pointer is. A
//! conversation's messages hold a picture, a link and a reaction that take
//! clicks of their own, and a right press on any of them opens the menu of
//! the message around it. A choice, Escape or a press outside closes it.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;
const Color = zui.geometry.Color;
const Point = zui.geometry.Point;
const log = std.log.scoped(.context_menu);

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.context-menu" });
    defer app.deinit();
    _ = try app.openWindow(Conversation, .{}, .{ .title = "Context menu", .size = .{ .w = 640, .h = 420 }, .keymap = &keymap });
    try app.run();
}

const theme = struct {
    const page: Color = .rgb(0xf3f4f6);
    const message: Color = .rgb(0xffffff);
    const message_hover: Color = .rgb(0xf8fafc);
    const text: Color = .rgb(0x111827);
    const muted: Color = .rgb(0x6b7280);
    const link: Color = .rgb(0x2563eb);
    const picture: Color = .rgb(0x93c5fd);
    const picture_hover: Color = .rgb(0x60a5fa);
    const reaction: Color = .rgb(0xe5e7eb);
    const row_hover: Color = .rgb(0xdbe4ff);
    const edge: Color = .rgb(0xd1d5db);
};

const keymap = zui.input.default_keymap ++ zui.input.keymap(.{
    .{ "escape", zui.input.actions.dismiss, "menu" },
    .{ "down", zui.input.actions.focus_next, "menu" },
    .{ "up", zui.input.actions.focus_prev, "menu" },
});

const authors = [_][]const u8{ "Ada", "Grace", "Edsger" };
const choices = [_][]const u8{ "Copy the text", "Reply", "Delete" };

const Conversation = struct {
    pub const Props = struct {};

    pub fn render(_: *Conversation, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(16), .gap = 12, .background = theme.page });
        defer ui.close(page);
        for (authors, 0..) |author, index| {
            _ = ui.mount(Message, .{ .author = author }, .{ .id = .index(@intCast(index)), .width = .fill });
        }
    }
};

const Message = struct {
    /// Where the menu was asked for, while it is open.
    menu_at: ?Point = null,
    clicks: u32 = 0,

    pub const Props = struct { author: []const u8 };

    pub fn render(self: *Message, ui: *Ui, props: Props) !void {
        const message = ui.open(.{ .id = .named("message"), .direction = .row, .width = .fill, .padding = .all(12), .gap = 12, .radius = .all(8), .background = theme.message, .hover = .{ .background = theme.message_hover } });
        defer ui.close(message);
        if (ui.askedForMenu(message)) |at| {
            self.menu_at = at;
            log.info("{s}: a menu at {d}, {d}", .{ props.author, at.x, at.y });
        }

        const picture = ui.open(.{ .id = .named("picture"), .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .radius = .all(6), .background = theme.picture, .hover = .{ .background = theme.picture_hover }, .clickable = true, .cursor = .pointer });
        ui.close(picture);
        if (ui.wasClicked(picture)) self.clicks += 1;

        const column = ui.open(.{ .width = .fill, .gap = 6 });
        ui.write(props.author, .{ .size = 16, .color = theme.text });
        const link = ui.open(.{ .id = .named("link"), .clickable = true, .cursor = .pointer });
        ui.write("https://ziglang.org", .{ .size = 15, .color = theme.link });
        ui.close(link);
        if (ui.wasClicked(link)) self.clicks += 1;
        const reaction = ui.open(.{ .id = .named("reaction"), .padding = .symmetric(8, 3), .radius = .all(10), .background = theme.reaction, .clickable = true });
        ui.print("Clicks: {d}", .{self.clicks}, .{ .size = 14, .color = theme.muted });
        ui.close(reaction);
        if (ui.wasClicked(reaction)) self.clicks += 1;
        ui.close(column);

        if (self.menu_at) |at| if (menu(ui, at)) |choice| {
            self.menu_at = null;
            if (choice) |index| log.info("{s}: {s}", .{ props.author, choices[index] });
        };
    }
};

/// The menu with its corner at `at`. Returns the index of the choice, or null
/// inside when it closes without one, and null while it stays open.
fn menu(ui: *Ui, at: Point) ??usize {
    const spot = ui.open(.{ .id = .named("spot"), .position = .fixed, .inset = &.{ .left = .{ .fixed = at.x }, .top = .{ .fixed = at.y } } });
    ui.close(spot);
    const box = ui.open(.{
        .id = .named("menu"),
        .position = .{ .anchored = .{ .to = spot, .side = .bottom, .alignment = .start } },
        .dismiss = .outside_press,
        .key_context = .named("menu"),
        .autofocus = true,
        .width = .{ .fixed = 180 },
        .padding = .all(4),
        .radius = .all(8),
        .background = theme.message,
        .border = .{ .widths = .all(1), .color = theme.edge },
    });
    defer ui.close(box);
    var chosen: ??usize = null;
    if (ui.wasDismissed(box) or ui.takeAction(box) == zui.input.actions.dismiss) chosen = @as(?usize, null);
    for (choices, 0..) |label, index| {
        const item = ui.open(.{ .id = .index(@intCast(index)), .width = .fill, .padding = .symmetric(10, 6), .radius = .all(4), .hover = .{ .background = theme.row_hover }, .focus = .{ .background = theme.row_hover }, .clickable = true, .focusable = true });
        ui.write(label, .{ .size = 15, .color = theme.text });
        ui.close(item);
        if (ui.wasClicked(item)) chosen = index;
    }
    return chosen;
}
