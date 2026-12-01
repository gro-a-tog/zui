//! Children that share their parent's free space by weight: across a row
//! beside a fixed child, and down a column, where `fill` across the
//! direction takes the whole content box.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 400 }, .height = .{ .fixed = 60 }, .padding = .all(10), .gap = 10, .background = .rgb(0xe0e7ff) });
        defer ui.close(row);
        const fixed = ui.open(.{ .width = .{ .fixed = 50 }, .height = .fill, .background = .rgb(0x4338ca) });
        ui.close(fixed);
        const one = ui.open(.{ .width = .{ .grow = 1 }, .height = .fill, .background = .rgb(0x6366f1) });
        ui.close(one);
        const two = ui.open(.{ .width = .{ .grow = 2 }, .height = .fill, .background = .rgb(0xa5b4fc) });
        ui.close(two);
    }
    {
        const column = ui.open(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 200 }, .padding = .all(8), .gap = 8, .background = .rgb(0xfce7f3) });
        defer ui.close(column);
        const header = ui.open(.{ .width = .fill, .height = .{ .fixed = 30 }, .background = .rgb(0xbe185d) });
        ui.close(header);
        const wide = ui.open(.{ .width = .fill, .height = .{ .grow = 1 }, .background = .rgb(0xec4899) });
        ui.close(wide);
        const narrow = ui.open(.{ .width = .{ .fixed = 50 }, .height = .{ .grow = 1 }, .background = .rgb(0xf9a8d4) });
        ui.close(narrow);
    }
}
