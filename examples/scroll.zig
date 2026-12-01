//! Opens one window with a list of sixty rows, much longer than the window,
//! in a scroll container between a header and a footer. A wheel or a
//! touchpad over the list moves the rows, and the list's border cuts them,
//! so no row shows over the header, the footer or the page. A click selects
//! the row under the pointer, wherever the list is scrolled to.
//!
//! A scroll runs no app code: zui moves the list's rows and composes the
//! frame again. When the window closes it logs how often the app woke, how
//! many frames it drew, and how many times a view's body ran, which is how a
//! scroll shows that it ran nothing.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.scroll" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    _ = try app.openWindow(List, .{}, .{ .title = "Scroll" });
    try app.run();
}

const page: Color = .rgb(0x14161a);
const bar: Color = .rgb(0x1f2430);
const ink: Color = .rgb(0xe6e9ef);
const muted: Color = .rgb(0x8b93a1);

/// The colors of the list: its border, its rows, which alternate, a row
/// under the pointer, and the selected row.
const look = struct {
    const edge: Color = .rgb(0x3e63dd);
    const even: Color = .rgb(0x262b35);
    const odd: Color = .rgb(0x343b4a);
    const hover: Color = .rgb(0x30a46c);
    const selected: Color = .rgb(0xe5484d);
};

const row_count = 60;

/// The window: a header, the list in the middle, and a footer.
const List = struct {
    selected: ?u32 = null,

    pub const Props = struct {};

    pub fn render(self: *List, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .align_cross = .center, .background = page });
        defer ui.close(root);
        band(ui, "Sixty rows in a scroll container", .{});

        const middle = ui.open(.{ .width = .fill, .height = .fill, .align_cross = .center, .padding = .symmetric(0, 24) });
        const rows = ui.scroll(.{
            .id = .named("rows"),
            .width = .{ .fixed = 480 },
            .height = .fill,
            .padding = .all(6),
            .gap = 4,
            .border = .{ .widths = .all(3), .color = look.edge },
            .radius = .all(8),
        });
        for (0..row_count) |i| {
            const index: u32 = @intCast(i);
            const is_selected = self.selected == index;
            const row = ui.open(.{
                .id = .index(i),
                .direction = .row,
                .width = .fill,
                .height = .{ .fixed = 40 },
                .padding = .symmetric(16, 0),
                .align_cross = .center,
                .radius = .all(4),
                .background = if (is_selected) look.selected else if (i % 2 == 0) look.even else look.odd,
                .hover = if (is_selected) .{} else .{ .background = look.hover },
                .clickable = true,
            });
            ui.print("Row {d}", .{index + 1}, .{ .size = 16, .color = ink });
            if (ui.wasClicked(row)) self.selected = index;
            ui.close(row);
        }
        ui.close(rows);
        ui.close(middle);

        if (self.selected) |index| {
            band(ui, "Row {d} is selected", .{index + 1});
        } else band(ui, "Click a row to select it", .{});
    }
};

/// A bar across the window that reads `args` formatted by `fmt`.
fn band(ui: *zui.Ui, comptime fmt: []const u8, args: anytype) void {
    const node = ui.open(.{ .width = .fill, .height = .{ .fixed = 48 }, .padding = .symmetric(24, 0), .align_main = .center, .background = bar });
    defer ui.close(node);
    ui.print(fmt, args, .{ .size = 16, .color = muted });
}
