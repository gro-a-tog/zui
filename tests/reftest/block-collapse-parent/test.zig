//! A first and a last child's margins collapse with their parent's when no
//! border or padding stands between them, through any depth (CSS 2.2
//! section 8.3.1).

const zui = @import("zui");

fn gray(ui: *zui.Ui, top: f32) void {
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = .{ .top = .{ .fixed = top } }, .background = .rgb(0x94a3b8) }));
}

fn margins(top: f32, bottom: f32) zui.style.Margin {
    return .{ .top = .{ .fixed = top }, .bottom = .{ .fixed = bottom } };
}

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    gray(ui, 0);
    {
        const parent = ui.open(.{ .display = .block, .margin = margins(10, 5), .background = .rgb(0xfca5a5) });
        defer ui.close(parent);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 }, .margin = margins(25, 30), .background = .rgb(0x7f1d1d) }));
    }
    gray(ui, 0);
    {
        const parent = ui.open(.{ .display = .block, .margin = margins(10, 0), .padding = .{ .top = 4 }, .border = .{ .widths = .{ .bottom = 2 }, .color = .rgb(0x9a3412) }, .background = .rgb(0xfdba74) });
        defer ui.close(parent);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 }, .margin = margins(25, 30), .background = .rgb(0x7c2d12) }));
    }
    gray(ui, 0);
    {
        const parent = ui.open(.{ .display = .block, .margin = margins(5, 0), .background = .rgb(0xfde68a) });
        defer ui.close(parent);
        const middle = ui.open(.{ .display = .block, .margin = margins(15, 0), .background = .rgb(0xca8a04) });
        defer ui.close(middle);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margins(20, 0), .background = .rgb(0x713f12) }));
    }
    gray(ui, -4);
}
