//! Placing across the direction, as CSS Flexible Box Layout section 8.3
//! describes it: `align_self` over the parent's `align_cross` in a row and
//! in a column, first baselines, and last baselines. The boxes hold no
//! text, so each baseline is the bottom edge of a box with no children.

const zui = @import("zui");

fn block(width: f32, height: f32, color: u24, extra: zui.style.Box) zui.style.Box {
    var box = extra;
    box.width = .{ .fixed = width };
    box.height = .{ .fixed = height };
    box.background = .rgb(color);
    return box;
}

const gray: zui.geometry.Color = .rgb(0xe5e7eb);
const below: zui.style.Margin = .{ .left = .{ .fixed = 10 }, .bottom = .{ .fixed = 10 } };

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 360 }, .height = .{ .fixed = 60 }, .margin = .all(10), .align_cross = .center, .background = gray });
        defer ui.close(row);
        ui.close(ui.open(block(40, 20, 0xfca5a5, .{ .align_self = .end })));
        ui.close(ui.open(block(40, 20, 0xfde68a, .{})));
        ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .align_self = .stretch, .background = .rgb(0x86efac) }));
        ui.close(ui.open(block(40, 20, 0x93c5fd, .{ .align_self = .start })));
    }
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 360 }, .margin = below, .align_cross = .baseline, .background = gray });
        defer ui.close(row);
        ui.close(ui.open(block(40, 20, 0xfdba74, .{})));
        ui.close(ui.open(block(40, 40, 0xc4b5fd, .{})));
        {
            const padded = ui.open(.{ .padding = .{ .top = 5 }, .background = .rgb(0xa5f3fc) });
            defer ui.close(padded);
            ui.close(ui.open(block(10, 10, 0x0e7490, .{})));
        }
        ui.close(ui.open(block(40, 10, 0xf9a8d4, .{ .margin = .{ .top = .{ .fixed = 6 } } })));
    }
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 360 }, .height = .{ .fixed = 60 }, .margin = below, .align_cross = .last_baseline, .background = gray });
        defer ui.close(row);
        ui.close(ui.open(block(40, 20, 0xfdba74, .{})));
        const padded = ui.open(.{ .padding = .{ .bottom = 5 }, .background = .rgb(0xa5f3fc) });
        defer ui.close(padded);
        ui.close(ui.open(block(10, 10, 0x0e7490, .{})));
    }
    {
        const column = ui.open(.{ .width = .{ .fixed = 200 }, .margin = .{ .left = .{ .fixed = 10 } }, .align_cross = .center, .background = gray });
        defer ui.close(column);
        ui.close(ui.open(block(40, 20, 0xfca5a5, .{ .align_self = .end })));
        ui.close(ui.open(block(40, 20, 0xfde68a, .{})));
        ui.close(ui.open(.{ .height = .{ .fixed = 20 }, .align_self = .stretch, .background = .rgb(0x86efac) }));
        ui.close(ui.open(block(40, 20, 0x93c5fd, .{ .align_self = .start })));
    }
}
