//! A `flow_root`, a scroll container and a flex container start a
//! formatting context, so their children's margins stay inside them, and
//! their own margins still collapse with their siblings'. An empty one
//! lets no margin collapse through it. A box that clips without scrolling
//! starts none (CSS 2.2 sections 8.3.1 and 9.4.1, css-display-3, CSS
//! Overflow 3).

const zui = @import("zui");

fn margins(top: f32, bottom: f32) zui.style.Margin {
    return .{ .top = .{ .fixed = top }, .bottom = .{ .fixed = bottom } };
}

fn gray(ui: *zui.Ui, bottom: f32) void {
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margins(0, bottom), .background = .rgb(0x94a3b8) }));
}

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    gray(ui, 15);
    {
        const own = ui.open(.{ .display = .flow_root, .margin = margins(10, 0), .background = .rgb(0xfca5a5) });
        defer ui.close(own);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 }, .margin = margins(25, 5), .background = .rgb(0x7f1d1d) }));
    }
    {
        const scrolled = ui.open(.{ .display = .block, .scroll = .vertical, .background = .rgb(0xfdba74) });
        defer ui.close(scrolled);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 }, .margin = margins(15, 10), .background = .rgb(0x7c2d12) }));
    }
    {
        const flex = ui.open(.{ .background = .rgb(0xfde68a) });
        defer ui.close(flex);
        ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .margin = margins(5, 5), .background = .rgb(0x713f12) }));
    }
    ui.close(ui.open(.{ .display = .flow_root, .margin = margins(20, 20) }));
    gray(ui, 0);
    {
        const clipped = ui.open(.{ .display = .block, .clip = true, .background = .rgb(0x86efac) });
        defer ui.close(clipped);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margins(12, 0), .background = .rgb(0x14532d) }));
    }
    ui.close(ui.open(.{ .margin = margins(8, 8) }));
    gray(ui, 0);
}
