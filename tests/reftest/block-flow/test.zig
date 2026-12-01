//! Blocks stack down a block container: a block whose width is `fit`
//! fills the content box less its margins, one with a width keeps it, a
//! border and padding take room inside, and a flex container is a
//! block-level box among them (CSS 2.2 sections 9.4.1 and 10.3.3).

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 }, .background = .rgb(0xfca5a5) }));
    ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 100 }, .height = .{ .fixed = 10 }, .background = .rgb(0xfdba74) }));
    {
        const framed = ui.open(.{ .display = .block, .padding = .all(5), .border = .{ .widths = .all(3), .color = .rgb(0x0f766e) }, .background = .rgb(0xa5f3fc) });
        defer ui.close(framed);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 15 }, .background = .rgb(0x134e4a) }));
        ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 50 }, .height = .{ .fixed = 15 }, .background = .rgb(0x86efac) }));
    }
    {
        const flex = ui.open(.{ .padding = .all(4), .background = .rgb(0xc4b5fd) });
        defer ui.close(flex);
        ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 }, .background = .rgb(0x6d28d9) }));
    }
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = .{ .left = .{ .fixed = 20 }, .right = .{ .fixed = 40 } }, .background = .rgb(0xf9a8d4) }));
    {
        const indented = ui.open(.{ .display = .block, .margin = .{ .left = .{ .fixed = 15 } }, .background = .rgb(0xfde68a) });
        defer ui.close(indented);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 12 }, .margin = .{ .right = .{ .fixed = 30 } }, .background = .rgb(0x92400e) }));
    }
}
