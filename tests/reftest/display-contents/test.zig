//! An element whose `display` is `contents` makes no box: its children are
//! flex items of a flex container, gaps and all, and blocks of a block
//! container, whose margins collapse across it, and nesting changes
//! nothing. Its own padding, border, margin and background do nothing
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
        const row = ui.open(.{ .direction = .row, .gap = 4, .padding = .all(5), .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        box(ui, 30, 20, 0xfca5a5);
        {
            const wrapper = ui.open(.{ .display = .contents, .padding = .all(10), .margin = .all(10), .border = .{ .widths = .all(4), .color = .rgb(0x000000) }, .background = .rgb(0x000000) });
            defer ui.close(wrapper);
            box(ui, 40, 20, 0xfdba74);
            box(ui, 50, 30, 0xfde68a);
        }
        box(ui, 30, 20, 0x86efac);
    }
    {
        const blocks = ui.open(.{ .display = .block, .width = .{ .fixed = 200 }, .margin = margins(10, 0), .background = .rgb(0xe5e7eb) });
        defer ui.close(blocks);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margins(0, 20), .background = .rgb(0x93c5fd) }));
        {
            const wrapper = ui.open(.{ .display = .contents, .background = .rgb(0x000000) });
            defer ui.close(wrapper);
            ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margins(10, 5), .background = .rgb(0x1e40af) }));
        }
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margins(15, 0), .background = .rgb(0xc4b5fd) }));
    }
    {
        const column = ui.open(.{ .gap = 3, .padding = .all(4), .margin = margins(10, 0), .background = .rgb(0xe5e7eb) });
        defer ui.close(column);
        {
            const outer = ui.open(.{ .display = .contents });
            defer ui.close(outer);
            const inner = ui.open(.{ .display = .contents });
            defer ui.close(inner);
            box(ui, 60, 10, 0xf9a8d4);
        }
        box(ui, 30, 10, 0xbe185d);
    }
}
