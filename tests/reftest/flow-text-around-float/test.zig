//! Texts written straight into a block, with no paragraph, that run on
//! below the floats beside them. CSS 2.2 section 9.5 shortens each line box
//! beside a float to the room it leaves, so each row of the text is cut in
//! the room beside it, and the rows below the floats take the whole width.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    {
        const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
        defer ui.close(outer);
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 90 }, .height = .{ .fixed = 40 }, .margin = .{ .right = .{ .fixed = 10 } }, .background = .rgb(0x3b82f6) }));
        ui.write("A text written straight into the box has the room beside the float on its first lines, and the whole width on the lines below it.", .{ .wrap = .words });
    }
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .margin = .{ .top = .{ .fixed = 10 } }, .background = .rgb(0xfef3c7) });
    defer ui.close(outer);
    ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 120 }, .height = .{ .fixed = 24 }, .background = .rgb(0xf59e0b) }));
    ui.close(ui.open(.{ .float = .left, .clear = .right, .width = .{ .fixed = 60 }, .height = .{ .fixed = 30 }, .background = .rgb(0x10b981) }));
    ui.write("Floats on both sides, one under the other, leave each line the room beside it, and the line under both takes the whole width again.", .{ .wrap = .words });
}
