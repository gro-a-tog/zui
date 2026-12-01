//! An element whose `display` is `none` makes no box, and nor does
//! anything inside it: it takes no gap in a flex container, its margins
//! take no part in collapsing, a block whose only child is hidden is empty
//! and lets margins collapse through it, and nothing of it is painted
//! (css-display-3).

const zui = @import("zui");

fn box(ui: *zui.Ui, width: f32, height: f32, color: u24) void {
    ui.close(ui.open(.{ .width = .{ .fixed = width }, .height = .{ .fixed = height }, .background = .rgb(color) }));
}

fn margins(top: f32, bottom: f32) zui.style.Margin {
    return .{ .top = .{ .fixed = top }, .bottom = .{ .fixed = bottom } };
}

pub fn declare(ui: *zui.Ui) void {
    {
        const column = ui.open(.{ .gap = 6, .padding = .all(5), .background = .rgb(0xe5e7eb) });
        defer ui.close(column);
        box(ui, 100, 20, 0xfca5a5);
        {
            const hidden = ui.open(.{ .display = .none, .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .background = .rgb(0x000000) });
            defer ui.close(hidden);
            box(ui, 50, 50, 0xff0000);
        }
        box(ui, 100, 20, 0xfdba74);
    }
    {
        const blocks = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .margin = margins(10, 0), .background = .rgb(0xe5e7eb) });
        defer ui.close(blocks);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margins(0, 20), .background = .rgb(0x86efac) }));
        ui.close(ui.open(.{ .display = .none, .height = .{ .fixed = 10 }, .margin = .all(100), .background = .rgb(0x000000) }));
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margins(5, 0), .background = .rgb(0x93c5fd) }));
        {
            const emptied = ui.open(.{ .display = .block, .margin = margins(7, 0), .background = .rgb(0xc4b5fd) });
            defer ui.close(emptied);
            ui.close(ui.open(.{ .display = .none, .height = .{ .fixed = 30 }, .background = .rgb(0x000000) }));
        }
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margins(4, 0), .background = .rgb(0x1e40af) }));
    }
    {
        const row = ui.open(.{ .direction = .row, .gap = 5, .margin = margins(10, 0), .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        box(ui, 40, 15, 0xf9a8d4);
        ui.close(ui.open(.{ .display = .none, .width = .{ .fixed = 40 }, .height = .{ .fixed = 15 }, .background = .rgb(0x000000) }));
        {
            const hidden = ui.open(.{ .display = .none });
            defer ui.close(hidden);
            box(ui, 40, 15, 0x000000);
        }
        box(ui, 40, 15, 0xbe185d);
    }
}
