//! A menu in a pop-up window: a button at the window's bottom right corner
//! opens a menu that asks for one with `Ui.popOut`, and the system flips it
//! above the button where it does not fit under it on the display. A choice
//! or a press outside closes it, and each is logged.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;
const Color = zui.geometry.Color;
const log = std.log.scoped(.popup);

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.popup" });
    defer app.deinit();
    _ = try app.openWindow(Page, .{}, .{ .title = "Pop-up", .size = .{ .w = 800, .h = 500 } });
    try app.run();
}

const theme = struct {
    const page: Color = .rgb(0xf3f4f6);
    const text: Color = .rgb(0x111827);
    const muted: Color = .rgb(0x6b7280);
    const accent: Color = .rgb(0x2563eb);
    const on_accent: Color = .rgb(0xffffff);
    const surface: Color = .rgb(0xffffff);
    const edge: Color = .rgb(0xd1d5db);
    const row_hover: Color = .rgb(0xdbe4ff);
};

const items = [_][]const u8{ "Rename", "Duplicate", "Move to trash" };

const Page = struct {
    is_open: bool = false,
    chosen: ?usize = null,

    pub const Props = struct {};

    pub fn render(self: *Page, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(24), .gap = 16, .align_main = .end, .align_cross = .end, .background = theme.page });
        defer ui.close(root);
        if (self.chosen) |index| {
            ui.print("Chose {s}", .{items[index]}, .{ .size = 18, .color = theme.text });
        } else {
            ui.write("Open the menu at the corner", .{ .size = 18, .color = theme.muted });
        }
        const trigger = ui.open(.{ .id = .named("trigger"), .padding = .symmetric(16, 10), .radius = .all(6), .background = theme.accent, .clickable = true });
        ui.write("Menu", .{ .size = 16, .color = theme.on_accent });
        ui.close(trigger);
        if (ui.wasClicked(trigger)) self.is_open = !self.is_open;
        if (!self.is_open) return;
        const menu = ui.open(.{
            .id = .named("menu"),
            .position = .{ .anchored = .{ .to = trigger, .side = .bottom, .alignment = .end, .gap = 4 } },
            .dismiss = .outside_press,
            .width = .{ .fixed = 220 },
            .padding = .all(4),
            .radius = .all(8),
            .background = theme.surface,
            .border = .{ .widths = .all(1), .color = theme.edge },
        });
        defer ui.close(menu);
        ui.popOut(menu);
        if (ui.wasDismissed(menu)) {
            self.is_open = false;
            log.info("the menu was dismissed", .{});
        }
        for (items, 0..) |label, index| {
            const item = ui.open(.{ .id = .index(@intCast(index)), .width = .fill, .padding = .symmetric(10, 8), .radius = .all(4), .hover = .{ .background = theme.row_hover }, .clickable = true });
            ui.write(label, .{ .size = 16, .color = theme.text });
            ui.close(item);
            if (ui.wasClicked(item)) {
                self.chosen = index;
                self.is_open = false;
                log.info("chose {s}", .{label});
            }
        }
    }
};
