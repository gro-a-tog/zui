//! A column that wraps, which finds its lines going down and then places
//! them across: gaps along and between lines, and children of no width of
//! their own that stretch to the widest of their line, with a child inside
//! one that stretches to it in turn.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    {
        const column = ui.open(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 100 }, .margin = .all(10), .wrap = .wrap, .gap = 10, .line_gap = 6, .align_content = .start, .background = .rgb(0xe5e7eb) });
        defer ui.close(column);
        for ([_]u24{ 0xfca5a5, 0xfdba74, 0xfde68a, 0x86efac, 0x93c5fd }) |color| {
            ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .background = .rgb(color) }));
        }
    }
    const column = ui.open(.{ .width = .{ .fixed = 300 }, .height = .{ .fixed = 100 }, .margin = .{ .left = .{ .fixed = 10 } }, .wrap = .wrap, .line_gap = 6, .align_content = .start, .align_cross = .stretch, .background = .rgb(0xe5e7eb) });
    defer ui.close(column);
    const tall: zui.style.Sizing = .{ .fixed = 40 };
    ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = tall, .background = .rgb(0xc4b5fd) }));
    {
        const holder = ui.open(.{ .height = tall, .background = .rgb(0xa5f3fc) });
        defer ui.close(holder);
        ui.close(ui.open(.{ .height = .{ .fixed = 10 }, .align_self = .stretch, .background = .rgb(0x0e7490) }));
    }
    ui.close(ui.open(.{ .width = .{ .fixed = 50 }, .height = tall, .background = .rgb(0xf9a8d4) }));
    ui.close(ui.open(.{ .height = tall, .background = .rgb(0xd9f99d) }));
    ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = tall, .background = .rgb(0xfecaca) }));
}
