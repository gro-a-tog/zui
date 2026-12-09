//! Long texts written straight into a block beside floats. CSS 2.2 section
//! 9.5 shortens each line box beside a float and moves down a line box too
//! short for its first piece. In the first box a row beside both floats has
//! no room and moves down to the bottom of the short float, and the rows
//! below the tall one take the whole width. In the second, every row beside
//! a float taller than most of the text keeps the room it leaves.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    {
        const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
        defer ui.close(outer);
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 60 }, .height = .{ .fixed = 24 }, .background = .rgb(0x3b82f6) }));
        ui.close(ui.open(.{ .float = .right, .clear = .left, .width = .{ .fixed = 200 }, .height = .{ .fixed = 40 }, .background = .rgb(0xf59e0b) }));
        ui.write("A long text beside a short float on the left and a tall one on the right under it moves each row that finds no room down past them, and runs on at the whole width below both.", .{ .wrap = .words });
    }
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .margin = .{ .top = .{ .fixed = 10 } }, .background = .rgb(0xfef3c7) });
    defer ui.close(outer);
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 110 }, .height = .{ .fixed = 100 }, .background = .rgb(0x10b981) }));
    ui.write("Beside a tall float each row keeps the room the float leaves it for as long as the float stands there, and the rows under it take the whole width again.", .{ .wrap = .words });
}
