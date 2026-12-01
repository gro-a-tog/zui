//! Percentages in block flow: a width and a horizontal margin are of the
//! containing block's width, and so is a vertical margin (CSS 2.2 section
//! 8.3). A height is of a containing block whose height is its own, and is
//! `auto` in one whose height comes from its content (CSS 2.2 section 10.5).

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    ui.close(ui.open(.{ .display = .block, .width = .{ .percent = 0.5 }, .height = .{ .fixed = 10 }, .background = .rgb(0xfca5a5) }));
    ui.close(ui.open(.{ .display = .block, .width = .{ .percent = 0.25 }, .height = .{ .fixed = 10 }, .margin = .{ .left = .{ .percent = 0.1 } }, .background = .rgb(0xfdba74) }));
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = .{ .top = .{ .percent = 0.05 }, .bottom = .{ .percent = 0.1 } }, .background = .rgb(0xfde68a) }));
    {
        const sized = ui.open(.{ .display = .block, .width = .{ .percent = 0.8 }, .height = .{ .fixed = 100 }, .background = .rgb(0x86efac) });
        defer ui.close(sized);
        ui.close(ui.open(.{ .display = .block, .width = .{ .percent = 0.5 }, .height = .{ .percent = 0.5 }, .background = .rgb(0x166534) }));
        ui.close(ui.open(.{ .display = .block, .width = .{ .percent = 0.25 }, .height = .{ .percent = 0.2 }, .margin = .{ .left = .{ .percent = 0.5 } }, .background = .rgb(0x4ade80) }));
    }
    {
        const fitted = ui.open(.{ .display = .block, .background = .rgb(0x93c5fd) });
        defer ui.close(fitted);
        const auto = ui.open(.{ .display = .block, .height = .{ .percent = 0.5 }, .background = .rgb(0x1e40af) });
        defer ui.close(auto);
        ui.close(ui.open(.{ .display = .block, .width = .{ .fixed = 20 }, .height = .{ .fixed = 15 }, .background = .rgb(0xbfdbfe) }));
    }
}
