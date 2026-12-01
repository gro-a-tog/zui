//! Children placed across the direction: centered, at the end, and
//! stretched, where only the child that fits its content stretches, and
//! centered across a column.

const zui = @import("zui");

fn children(ui: *zui.Ui, short_only: bool) void {
    const short = ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 }, .background = .rgb(0xb45309) });
    ui.close(short);
    if (!short_only) {
        const tall = ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 40 }, .background = .rgb(0x92400e) });
        ui.close(tall);
    }
    const fitting = ui.open(.{ .width = .{ .fixed = 50 }, .background = .rgb(0xf59e0b) });
    defer ui.close(fitting);
    const content = ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 }, .background = .rgb(0x451a03) });
    ui.close(content);
}

pub fn declare(ui: *zui.Ui) void {
    for ([_]zui.style.AlignCross{ .center, .end, .stretch }, 0..) |cross, index| {
        const lane = ui.open(.{ .id = .index(index), .direction = .row, .width = .{ .fixed = 400 }, .height = .{ .fixed = 70 }, .padding = .all(5), .gap = 10, .align_cross = cross, .background = .rgb(0xfef3c7) });
        defer ui.close(lane);
        children(ui, false);
    }
    const column = ui.open(.{ .id = .named("column"), .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .padding = .all(5), .gap = 10, .align_cross = .center, .background = .rgb(0xfde68a) });
    defer ui.close(column);
    children(ui, true);
}
