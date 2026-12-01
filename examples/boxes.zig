//! Opens one window and fills it with colored boxes: a bar across the top, a
//! list down the left side, and a grid of cards. The list and the grid are
//! views, and so is each of their rows, mounted in a loop. The bar and each
//! card carry a line of text.
//!
//! It takes no input. It is the proof that an app, a Wayland window, the
//! Vulkan renderer and the text stack meet: every box and every label is
//! where its view declares it, at whatever size the compositor gives the
//! window.
//!
//! When the window closes it logs how often the app woke and how many
//! frames it drew, which is how an idle app shows that it did nothing.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.boxes" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames", .{ app.stats.wakeups, app.stats.events, app.stats.frames });
    _ = try app.openWindow(Boxes, .{}, .{ .title = "zui boxes" });
    try app.run();
}

const page: Color = .rgb(0x14161a);
const panel: Color = .rgb(0x1f2430);
const outline: Color = .rgb(0x343c4d);
const palette = [_]Color{
    .rgb(0xe5484d),
    .rgb(0xf5a524),
    .rgb(0x30a46c),
    .rgb(0x3e63dd),
    .rgb(0x8e4ec6),
    .rgb(0x12a594),
};

/// The whole window: the bar, and under it the list beside the grid.
const Boxes = struct {
    pub const Props = struct {};

    pub fn render(_: *Boxes, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(24), .gap = 16, .background = page });
        defer ui.close(root);

        {
            const bar = ui.open(.{
                .direction = .row,
                .width = .fill,
                .height = .{ .fixed = 56 },
                .padding = .symmetric(20, 0),
                .gap = 12,
                .align_cross = .center,
                .background = panel,
                .border = .{ .widths = .all(1), .color = outline },
                .radius = .all(12),
            });
            defer ui.close(bar);
            for (palette[0..3]) |color| {
                ui.close(ui.open(.{ .width = .{ .fixed = 16 }, .height = .{ .fixed = 16 }, .background = color, .radius = .all(8) }));
            }
            ui.write("The first zui window", .{ .size = 18, .color = .rgb(0xe6e9ef) });
            ui.close(ui.open(.{ .width = .fill }));
            ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 32 }, .background = palette[3], .radius = .all(16) }));
        }

        const body = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .gap = 16 });
        defer ui.close(body);
        _ = ui.mount(List, .{ .selected = 1 }, .{
            .id = .named("list"),
            .width = .{ .fixed = 240 },
            .height = .fill,
            .padding = .all(12),
            .background = panel,
            .border = .{ .widths = .all(1), .color = outline },
            .radius = .all(12),
        });
        _ = ui.mount(Grid, .{ .rows = 3, .columns = 4 }, .{ .id = .named("grid"), .width = .fill, .height = .fill });
    }
};

/// A column of entries, one for each color of the palette.
const List = struct {
    pub const Props = struct { selected: u32 };

    pub fn render(_: *List, ui: *zui.Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill, .gap = 8 });
        defer ui.close(column);
        for (palette, 0..) |color, i| {
            _ = ui.mount(Entry, .{ .color = color, .is_selected = i == props.selected }, .{ .id = .index(i), .width = .fill });
        }
    }
};

/// A swatch and a line that stands for a label.
const Entry = struct {
    pub const Props = struct { color: Color, is_selected: bool };

    pub fn render(_: *Entry, ui: *zui.Ui, props: Props) !void {
        const row = ui.open(.{
            .direction = .row,
            .width = .fill,
            .height = .{ .fixed = 44 },
            .padding = .symmetric(12, 0),
            .gap = 12,
            .align_cross = .center,
            .background = if (props.is_selected) outline else .transparent,
            .border = .{ .widths = .all(if (props.is_selected) 2 else 0), .color = props.color },
            .radius = .all(8),
        });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = props.color, .radius = .all(6) }));
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 8 }, .background = .rgb(0x4a5468), .radius = .all(4) }));
    }
};

/// Rows of cards that share the space the list leaves.
const Grid = struct {
    pub const Props = struct { rows: u32, columns: u32 };

    pub fn render(_: *Grid, ui: *zui.Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill, .gap = 16 });
        defer ui.close(column);
        for (0..props.rows) |row| {
            _ = ui.mount(Row, .{ .row = @intCast(row), .columns = props.columns }, .{ .id = .index(row), .width = .fill, .height = .fill });
        }
    }
};

/// One row of cards. A card's corners grow rounder from left to right, and
/// its border grows wider from the top row down.
const Row = struct {
    pub const Props = struct { row: u32, columns: u32 };

    pub fn render(_: *Row, ui: *zui.Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .gap = 16 });
        defer ui.close(row);
        for (0..props.columns) |column| {
            const color = palette[(props.row * props.columns + column) % palette.len];
            const card = ui.open(.{
                .width = .fill,
                .height = .fill,
                .padding = .all(16),
                .align_main = .end,
                .background = panel,
                .border = .{ .widths = .all(@floatFromInt(1 + 2 * props.row)), .color = color },
                .radius = .all(@floatFromInt(4 + 12 * column)),
            });
            defer ui.close(card);
            ui.print("Card {d}, row {d}", .{ column + 1, props.row + 1 }, .{ .size = 14 + 2 * @as(f32, @floatFromInt(props.row)), .color = color });
            ui.close(ui.open(.{
                .width = .{ .percent = 0.5 },
                .height = .{ .fixed = 24 },
                .background = color,
                .radius = .{ .top_left = 12, .bottom_right = 12 },
            }));
        }
    }
};
