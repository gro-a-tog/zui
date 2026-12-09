//! A row on its baselines holds a slot whose view holds a text below a
//! padding of 10, and a text after it. The slot stands on the baseline of
//! its view's text, as a box stands on that of its first text (css-align-3
//! section 9.1), and the text beside it moves down to meet it. A second row holds a slot whose view has no text, which stands on
//! its bottom edge as a box with no text does.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 300 }, .align_cross = .baseline, .background = .rgb(0xf1f5f9) });
        defer ui.close(row);
        _ = ui.mount(Padded, .{}, .{ .width = .{ .fixed = 60 }, .background = .rgb(0xfde68a) });
        ui.write("Row", .{});
    }
    const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 300 }, .align_cross = .baseline, .margin = .{ .top = .{ .fixed = 10 } }, .background = .rgb(0xf1f5f9) });
    defer ui.close(row);
    _ = ui.mount(Empty, .{}, .{ .background = .rgb(0xfde68a) });
    ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 }, .background = .rgb(0xcbd5e1) }));
}

const Padded = struct {
    pub const Props = struct {};

    pub fn render(_: *Padded, ui: *zui.Ui, _: Props) !void {
        const box = ui.open(.{ .padding = .{ .top = 10 }, .background = .rgb(0x93c5fd) });
        defer ui.close(box);
        ui.write("View", .{});
    }
};

const Empty = struct {
    pub const Props = struct {};

    pub fn render(_: *Empty, ui: *zui.Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 30 }, .background = .rgb(0x93c5fd) }));
    }
};
