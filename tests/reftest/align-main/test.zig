//! Children placed along the direction when space is left over: centered,
//! at the end, spread apart, and centered down a column.

const zui = @import("zui");

fn chips(ui: *zui.Ui, count: usize) void {
    for (0..count) |index| {
        const chip = ui.open(.{ .id = .index(index), .width = .{ .fixed = 60 }, .height = .{ .fixed = 32 }, .background = .rgb(0x0f766e) });
        ui.close(chip);
    }
}

pub fn declare(ui: *zui.Ui) void {
    const lane: zui.style.Box = .{ .direction = .row, .width = .{ .fixed = 400 }, .height = .{ .fixed = 40 }, .padding = .symmetric(10, 4), .background = .rgb(0xf1f5f9) };
    {
        var box = lane;
        box.id = .named("center");
        box.align_main = .center;
        box.gap = 8;
        const node = ui.open(box);
        defer ui.close(node);
        chips(ui, 2);
    }
    {
        var box = lane;
        box.id = .named("end");
        box.align_main = .end;
        box.gap = 8;
        box.background = .rgb(0xe2e8f0);
        const node = ui.open(box);
        defer ui.close(node);
        chips(ui, 2);
    }
    {
        var box = lane;
        box.id = .named("between");
        box.align_main = .space_between;
        const node = ui.open(box);
        defer ui.close(node);
        chips(ui, 3);
    }
    {
        const column = ui.open(.{ .id = .named("column"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 150 }, .padding = .symmetric(10, 4), .align_main = .center, .gap = 10, .background = .rgb(0xcbd5e1) });
        defer ui.close(column);
        chips(ui, 2);
    }
}
