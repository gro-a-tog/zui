//! Opens one window with a table of 100,000 rows of five cells in a virtual
//! list, between a header with two buttons and a footer. A wheel or a
//! touchpad over the table scrolls it, `First row` and `Last row` jump to
//! either end, a click selects a row, and Tab moves the focus from cell to
//! cell and scrolls the table to keep it in view.
//!
//! The table declares only the rows that show and a margin of rows around
//! them. A scroll that stays inside the margin runs no app code, and one
//! that leaves it runs the table's body and the bodies of the rows that came
//! in. When the window closes it logs how many times a view's body ran,
//! which is how a long scroll shows that it ran few.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.table" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    _ = try app.openWindow(Table, .{}, .{ .title = "Table" });
    try app.run();
}

const row_count = 100_000;
const row_height = 32;

const page: Color = .rgb(0x14161a);
const bar: Color = .rgb(0x1f2430);
const ink: Color = .rgb(0xe6e9ef);
const muted: Color = .rgb(0x8b93a1);

/// The colors of the table: its border, its rows, which alternate, a row
/// under the pointer, the selected row, a button, and the focus ring.
const look = struct {
    const edge: Color = .rgb(0x3e63dd);
    const even: Color = .rgb(0x262b35);
    const odd: Color = .rgb(0x343b4a);
    const hover: Color = .rgb(0x30a46c);
    const selected: Color = .rgb(0xe5484d);
    const button: Color = .rgb(0x3e63dd);
    const button_hover: Color = .rgb(0x5b7be6);
    const ring: Color = .rgb(0xffd60a);
};

/// The window: a header, the table in the middle, and a footer.
const Table = struct {
    selected: ?u32 = null,

    pub const Props = struct {};

    pub fn render(self: *Table, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = page });
        defer ui.close(root);

        const header = ui.open(.{ .direction = .row, .width = .fill, .height = .{ .fixed = 48 }, .padding = .symmetric(24, 0), .gap = 12, .align_cross = .center, .background = bar });
        ui.write("100,000 rows in a virtual list", .{ .size = 16, .color = muted, .width = .fill });
        const to_first = button(ui, .named("first"), "First row");
        const to_last = button(ui, .named("last"), "Last row");
        ui.close(header);

        const middle = ui.open(.{ .width = .fill, .height = .fill, .padding = .symmetric(24, 16) });
        const list = ui.scrollList(.named("table"), .{
            .count = row_count,
            .row_height = row_height,
            .box = .{
                .width = .fill,
                .height = .fill,
                .padding = .all(6),
                .border = .{ .widths = .all(3), .color = look.edge },
                .radius = .all(8),
            },
        });
        if (to_first) ui.scrollToRow(list, 0);
        if (to_last) ui.scrollToRow(list, row_count - 1);
        for (list.first..list.end) |i| {
            const index: u32 = @intCast(i);
            const is_selected = self.selected == index;
            const slot = ui.mount(Row, .{ .row = index, .selected = is_selected }, .{
                .id = .index(i),
                .width = .fill,
                .height = .{ .fixed = list.row_height },
                .radius = .all(4),
                .background = if (is_selected) look.selected else if (i % 2 == 0) look.even else look.odd,
                .hover = if (is_selected) .{} else .{ .background = look.hover },
                .clickable = true,
            });
            if (ui.wasClicked(slot)) self.selected = index;
        }
        ui.close(list.node);
        ui.close(middle);

        const footer = ui.open(.{ .width = .fill, .height = .{ .fixed = 48 }, .padding = .symmetric(24, 0), .align_main = .center, .background = bar });
        defer ui.close(footer);
        if (self.selected) |index| {
            ui.print("Row {d} is selected", .{index + 1}, .{ .size = 16, .color = muted });
        } else ui.write("Click a row to select it", .{ .size = 16, .color = muted });
    }
};

/// One row of the table: its number and four more cells, each of which
/// takes the focus.
const Row = struct {
    pub const Props = struct { row: u32, selected: bool };

    pub fn render(_: *Row, ui: *zui.Ui, props: Props) !void {
        const node = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .padding = .symmetric(12, 0), .gap = 8 });
        defer ui.close(node);
        for (0..5) |cell| {
            const box = ui.open(.{ .id = .index(cell), .width = .fill, .height = .fill, .padding = .symmetric(6, 6), .border = .{ .widths = .all(2) }, .radius = .all(3), .focusable = true, .focus = .{ .border_color = look.ring } });
            defer ui.close(box);
            if (cell == 0) {
                ui.print("Row {d}", .{props.row + 1}, .{ .size = 15, .color = ink });
            } else {
                ui.print("{d}", .{valueOf(props.row, cell)}, .{ .size = 15, .color = muted });
            }
        }
    }

    /// A number for the cell to show, which the row and the cell decide.
    fn valueOf(row: u32, cell: usize) u64 {
        return ((@as(u64, row) * 7919) + (cell * 104_729)) % 100_000;
    }
};

/// A button that reads `label`, and whether a click on it is the event this
/// body runs for.
fn button(ui: *zui.Ui, id: zui.Tape.Id, label: []const u8) bool {
    const node = ui.open(.{ .id = id, .padding = .symmetric(12, 6), .radius = .all(6), .background = look.button, .hover = .{ .background = look.button_hover }, .clickable = true });
    defer ui.close(node);
    ui.write(label, .{ .size = 14, .color = ink });
    return ui.wasClicked(node);
}
