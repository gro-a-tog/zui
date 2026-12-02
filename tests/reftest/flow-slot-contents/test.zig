//! A view mounted in a slot whose `display` is `contents`, whose first
//! element grows across the pane and holds a text wider than the pane. The
//! element stands in the slot's place as an item of the pane (css-display-3
//! section 2.5), so the pane is never narrower than its content and runs
//! past the row, as an element there would make it.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 300 }, .height = .{ .fixed = 150 }, .background = .rgb(0xf1f5f9) });
    defer ui.close(row);
    ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .fill, .background = .rgb(0xcbd5e1) }));
    const pane = ui.open(.{ .width = .fill, .height = .fill });
    defer ui.close(pane);
    ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 30 }, .background = .rgb(0x93c5fd) }));
    _ = ui.mount(Note, .{}, .{ .display = .contents, .padding = .all(20), .background = .rgb(0xff0000) });
}

const Note = struct {
    pub const Props = struct {};

    pub fn render(_: *Note, ui: *zui.Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .flex = .{ .grow = 1 }, .margin = .all(8), .padding = .all(6), .background = .rgb(0xfde68a) });
        defer ui.close(page);
        ui.write("The note fills the pane below the bar.", .{});
    }
};
