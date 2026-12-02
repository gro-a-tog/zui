//! Layered backgrounds: a tiled gradient over a gradient over a color, a
//! layer sized and placed and repeated along one axis, and layers cut to
//! the padding box and the content box with rounded corners. The
//! checkerboard's tiles are 15 pixels, since at 16 the centers of pixels
//! fall exactly on its stops, where WebKit's rounding picks either color.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 12 });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .background = .rgb(0xfde68a), .backgrounds = &tiled }));
        ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .background = .rgb(0xe5e7eb), .backgrounds = &strip }));
        ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .padding = .all(10), .border = .{ .widths = .all(6), .color = .rgba(0x00000040) }, .radius = .all(16), .backgrounds = &padded }));
    }
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 12 });
    defer ui.close(row);
    ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .padding = .all(12), .border = .{ .widths = .all(4), .color = .rgb(0x000000) }, .backgrounds = &content }));
    ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .background = .rgb(0xffffff), .backgrounds = &checks }));
}

const red: zui.geometry.Color = .rgb(0xef4444);
const clear: zui.geometry.Color = .rgba(0x00000000);
const tiled = [_]zui.style.Background{
    .{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = red, .at = .share(0) }, .{ .color = red, .at = .share(0.5) }, .{ .color = clear, .at = .share(0.5) } } } }, .size = px(20, 20) },
    .{ .image = .{ .linear = .{ .stops = &.{ .{ .color = .rgb(0x1d4ed8) }, .{ .color = .rgb(0x93c5fd) } } } }, .repeat_x = .no_repeat, .repeat_y = .no_repeat },
};
const strip = [_]zui.style.Background{.{ .image = solid(.rgb(0x16a34a)), .size = px(30, 15), .position = .{ .x = .pixels(10), .y = .pixels(20) }, .repeat_y = .no_repeat }};
const padded = [_]zui.style.Background{.{ .image = .{ .linear = .{ .angle = 135, .stops = &.{ .{ .color = .rgb(0xf97316) }, .{ .color = .rgb(0x7c3aed) } } } }, .clip = .padding_box }};
const content = [_]zui.style.Background{.{ .image = solid(.rgb(0x0ea5e9)), .clip = .content_box, .origin = .content_box }};
const checks = [_]zui.style.Background{.{ .image = .{ .linear = .{ .angle = 45, .stops = &.{
    .{ .color = .rgb(0x000000), .at = .share(0.25) },
    .{ .color = clear, .at = .share(0.25) },
    .{ .color = clear, .at = .share(0.75) },
    .{ .color = .rgb(0x000000), .at = .share(0.75) },
} } }, .size = px(15, 15) }};

fn px(w: f32, h: f32) zui.style.paint.LayerSize {
    return .{ .size = .{ .width = .{ .length = .pixels(w) }, .height = .{ .length = .pixels(h) } } };
}

fn solid(color: zui.geometry.Color) zui.style.paint.Image {
    return .{ .linear = .{ .stops = &.{ .{ .color = color }, .{ .color = color } } } };
}
