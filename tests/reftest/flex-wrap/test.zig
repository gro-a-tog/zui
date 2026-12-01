//! Wrapping, as CSS Flexible Box Layout sections 9.3 and 9.4 find and size
//! lines: lines with gaps between them, lines stacked from the far end and
//! centered, lines spread apart, and lines that stretch to share the free
//! space, with the children that stretch in them.

const zui = @import("zui");

const colors = [_]u24{ 0xfca5a5, 0xfdba74, 0xfde68a, 0x86efac, 0x93c5fd, 0xc4b5fd };

fn below(left: f32) zui.style.Margin {
    return .{ .left = .{ .fixed = left }, .bottom = .{ .fixed = 10 } };
}

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 200 }, .margin = .all(10), .wrap = .wrap, .gap = 10, .line_gap = 6, .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        for (colors) |color| ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .background = .rgb(color) }));
    }
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 200 }, .height = .{ .fixed = 80 }, .margin = below(10), .wrap = .wrap_reverse, .align_content = .center, .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        for (colors[0..5], 0..) |color, i| {
            const margin: zui.style.Margin = if (i == 2) .{ .bottom = .{ .fixed = 4 } } else .{};
            ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .margin = margin, .background = .rgb(color) }));
        }
    }
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 200 }, .height = .{ .fixed = 70 }, .margin = below(10), .wrap = .wrap, .align_content = .space_between, .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        for ([_]u24{ 0xa5f3fc, 0xf9a8d4, 0xd9f99d, 0xfecaca }) |color| ui.close(ui.open(.{ .width = .{ .fixed = 90 }, .height = .{ .fixed = 20 }, .background = .rgb(color) }));
    }
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 160 }, .height = .{ .fixed = 60 }, .margin = .{ .left = .{ .fixed = 10 } }, .wrap = .wrap, .align_cross = .stretch, .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 70 }, .background = .rgb(0xbfdbfe) }));
        ui.close(ui.open(.{ .width = .{ .fixed = 70 }, .height = .{ .fixed = 10 }, .background = .rgb(0xfef08a) }));
        ui.close(ui.open(.{ .width = .{ .fixed = 70 }, .background = .rgb(0xe9d5ff) }));
    }
}
