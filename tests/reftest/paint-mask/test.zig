//! A mask of a linear gradient fading a box and its child to nothing, and
//! a radial mask, each multiplying the alpha of what the element draws.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(20), .gap = 20 });
    defer ui.close(row);
    {
        const faded = ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 100 }, .background = .rgb(0x7c3aed), .images = &.{ .mask = &.{fade} } });
        defer ui.close(faded);
        ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .margin = .all(20), .background = .rgb(0xfacc15) }));
    }
    ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 100 }, .background = .rgb(0x0891b2), .images = &.{ .mask = &.{spot} } }));
}

const fade: zui.style.Background = .{ .image = .{ .linear = .{ .stops = &.{ .{ .color = .rgb(0x000000) }, .{ .color = .rgba(0x00000000) } } } } };
const spot: zui.style.Background = .{ .image = .{ .radial = .{ .circle = true, .extent = .closest_side, .stops = &.{ .{ .color = .rgb(0x000000), .at = .share(0.6) }, .{ .color = .rgba(0x00000000) } } } } };
