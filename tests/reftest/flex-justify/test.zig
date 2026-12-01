//! Placing along the direction, as CSS Flexible Box Layout sections 5.1,
//! 5.4, 8.1 and 8.2 describe it: space around and evenly, a reversed row
//! with a margin, auto margins that push a child to the end or center it
//! along both axes, and children placed by `order`.

const zui = @import("zui");

fn line(width: f32, height: f32, top: f32, extra: zui.style.Box) zui.style.Box {
    var box = extra;
    box.direction = .row;
    box.width = .{ .fixed = width };
    box.height = .{ .fixed = height };
    box.margin = .{ .top = .{ .fixed = top }, .left = .{ .fixed = 10 }, .bottom = .{ .fixed = 10 } };
    box.background = .rgb(0xe5e7eb);
    return box;
}

fn block(width: f32, height: f32, color: u24, extra: zui.style.Box) zui.style.Box {
    var box = extra;
    box.width = .{ .fixed = width };
    box.height = .{ .fixed = height };
    box.background = .rgb(color);
    return box;
}

pub fn declare(ui: *zui.Ui) void {
    for ([_]zui.style.AlignMain{ .space_around, .space_evenly }, [_]f32{ 10, 0 }) |alignment, top| {
        const row = ui.open(line(360, 20, top, .{ .align_main = alignment }));
        defer ui.close(row);
        for ([_]u24{ 0xfca5a5, 0xfde68a, 0x93c5fd }) |color| ui.close(ui.open(block(60, 20, color, .{})));
    }
    for ([_]zui.style.AlignMain{ .start, .end }) |alignment| {
        const row = ui.open(line(360, 20, 0, .{ .reverse = true, .align_main = alignment }));
        defer ui.close(row);
        ui.close(ui.open(block(60, 20, 0x86efac, .{ .margin = .{ .left = .{ .fixed = 10 } } })));
        ui.close(ui.open(block(100, 20, 0xc4b5fd, .{})));
    }
    {
        const row = ui.open(line(360, 20, 0, .{ .align_main = .center }));
        defer ui.close(row);
        ui.close(ui.open(block(50, 20, 0xfdba74, .{})));
        ui.close(ui.open(block(50, 20, 0xa5f3fc, .{})));
        ui.close(ui.open(block(50, 20, 0xf9a8d4, .{ .margin = .{ .left = .auto } })));
    }
    {
        const row = ui.open(line(360, 60, 0, .{ .align_cross = .stretch }));
        defer ui.close(row);
        ui.close(ui.open(block(50, 20, 0xd9f99d, .{ .margin = .auto })));
        ui.close(ui.open(block(50, 10, 0xfecaca, .{ .margin = .{ .top = .auto } })));
    }
    {
        var box = line(200, 20, 0, .{});
        box.margin.bottom = .zero;
        const row = ui.open(box);
        defer ui.close(row);
        ui.close(ui.open(block(10, 20, 0xef4444, .{ .order = 2 })));
        ui.close(ui.open(block(20, 20, 0x3b82f6, .{ .order = -1 })));
        ui.close(ui.open(block(30, 20, 0x22c55e, .{})));
        ui.close(ui.open(block(40, 20, 0xeab308, .{ .order = 2 })));
    }
}
