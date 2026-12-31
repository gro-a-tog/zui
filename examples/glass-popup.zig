//! A popover of frosted glass that hangs past the edges of a small window. It
//! shows in a pop-up window, blurs what the window shows under it, also while
//! that changes, and runs out where the window ends. Its shadow and its arrow
//! reach past it, where the pointer still finds the window. The small window
//! belongs to a large one, so that a compositor which fills the display with an
//! app's window shows it at its own size.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.glass-popup" });
    defer app.deinit();
    const back = try app.openWindow(Back, .{}, .{ .title = "Back", .size = .{ .w = 900, .h = 600 } });
    // A compositor ignores a parent that shows nothing yet.
    while (back.content.core.frame == 0) try app.poll(.none);
    _ = try app.openWindow(Page, .{}, .{ .title = "Glass", .size = .{ .w = 480, .h = 300 }, .parent = back });
    try app.run();
}

const Back = struct {
    pub const Props = struct {};

    pub fn render(_: *Back, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x374151) }));
    }
};

const line_height = 20;
const line_count = 15;
const words = "The quick brown fox jumps over the lazy dog and runs on";

const Page = struct {
    is_open: bool = false,

    pub const Props = struct {};

    pub fn render(self: *Page, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0xf9fafb) });
        defer ui.close(page);
        for (0..line_count) |index| {
            const line = ui.open(.{
                .id = .index(index),
                .direction = .row,
                .width = .fill,
                .height = .{ .fixed = line_height },
                .padding = .symmetric(8, 0),
                .background = if (index % 2 == 0) .rgb(0xbfdbfe) else .rgb(0xfde68a),
                .hover = .{ .background = .rgb(0xef4444) },
                .clickable = true,
            });
            defer ui.close(line);
            ui.write(words, .{ .size = 15, .color = .rgb(0x111827) });
        }
        const trigger = ui.open(.{
            .id = .named("trigger"),
            .position = .absolute,
            .inset = &.{ .left = .{ .fixed = 280 }, .top = .{ .fixed = 170 } },
            .padding = .symmetric(12, 6),
            .radius = .all(6),
            .background = .rgb(0x1d4ed8),
            .clickable = true,
        });
        ui.write("Open", .{ .size = 15, .color = .rgb(0xffffff) });
        ui.close(trigger);
        if (ui.wasClicked(trigger)) self.is_open = !self.is_open;
        if (!self.is_open) return;
        const popover = ui.open(.{
            .id = .named("popover"),
            .position = .{ .anchored = .{ .to = trigger, .side = .bottom, .alignment = .start, .gap = 4 } },
            .dismiss = .outside_press,
            .width = .{ .fixed = 280 },
            .height = .{ .fixed = 200 },
            .padding = .all(16),
            .gap = 8,
            .radius = .all(16),
            .background = .rgba(0xffffff50),
            .backdrop_filter = &.{ .{ .blur = 10 }, .{ .saturate = 1.5 } },
            .border = .{ .widths = .all(1), .color = .rgba(0x11182740) },
            .shadow = .{ .offset = .{ .x = 0, .y = 8 }, .blur = 24, .color = .rgba(0x00000080) },
        });
        defer ui.close(popover);
        ui.popOut(popover);
        if (ui.wasDismissed(popover)) self.is_open = false;
        ui.write("Glass", .{ .size = 18, .color = .rgb(0x111827) });
        ui.close(ui.open(.{
            .position = .absolute,
            .inset = &.{ .left = .{ .fixed = 24 }, .top = .{ .fixed = -5 } },
            .width = .{ .fixed = 10 },
            .height = .{ .fixed = 10 },
            .background = .rgb(0x111827),
            .transform = .rotationZ(std.math.pi / 4.0),
        }));
    }
};
