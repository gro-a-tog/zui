//! Children of a percent width in rows and columns that fit their content,
//! which take the width that the children would have as `auto`. A text stays
//! on one line at the whole of its own width, and wraps at half of it.

const zui = @import("zui");

fn box(ui: *zui.Ui, width: zui.style.Sizing, height: f32, color: u24) void {
    ui.close(ui.open(.{ .width = width, .height = .{ .fixed = height }, .background = .rgb(color) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(page);
    {
        const row = ui.open(.{ .direction = .row, .padding = .all(5), .gap = 10, .background = .rgb(0xdcfce7) });
        defer ui.close(row);
        box(ui, .{ .fixed = 60 }, 30, 0x15803d);
        const half = ui.open(.{ .width = .{ .percent = 0.5 }, .height = .{ .fixed = 20 }, .background = .rgb(0x4ade80) });
        defer ui.close(half);
        box(ui, .{ .fixed = 80 }, 10, 0x052e16);
    }
    {
        const column = ui.open(.{ .padding = .all(5), .gap = 5, .background = .rgb(0xe0e7ff) });
        defer ui.close(column);
        box(ui, .{ .fixed = 40 }, 10, 0x3730a3);
        {
            const whole = ui.open(.{ .width = .{ .percent = 1 }, .padding = .all(5), .background = .rgb(0xa5b4fc) });
            defer ui.close(whole);
            box(ui, .{ .fixed = 120 }, 10, 0x1e1b4b);
        }
        box(ui, .{ .percent = 0.25 }, 10, 0x6366f1);
    }
    {
        const row = ui.open(.{ .direction = .row, .padding = .all(5) });
        defer ui.close(row);
        const text = ui.openParagraph(.{ .width = .{ .percent = 1 } }, .{});
        defer ui.closeParagraph(text);
        ui.write("As wide as its words", .{});
    }
    {
        const column = ui.open(.{ .padding = .all(5) });
        defer ui.close(column);
        const text = ui.openParagraph(.{ .width = .{ .percent = 0.5 } }, .{});
        defer ui.closeParagraph(text);
        ui.write("Half as wide as its words", .{});
    }
}
