//! Blend modes: multiply, screen, difference and overlay of a gradient
//! box over a colored backdrop of stripes.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .width = .{ .fixed = 400 }, .height = .{ .fixed = 140 }, .backgrounds = &halves });
    defer ui.close(page);
    const row = ui.open(.{ .direction = .row, .padding = .{ .top = 30, .bottom = 30, .left = 10, .right = 10 }, .gap = 16 });
    defer ui.close(row);
    for ([_]zui.style.Blend{ .multiply, .screen, .difference, .overlay }) |mode| {
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 }, .backgrounds = &gradient, .blend = mode }));
    }
}

const halves = [_]zui.style.Background{.{ .image = .{ .linear = .{ .angle = 90, .stops = &.{
    .{ .color = .rgb(0xfde047), .at = .share(0) },   .{ .color = .rgb(0xfde047), .at = .share(0.5) },
    .{ .color = .rgb(0x4338ca), .at = .share(0.5) },
} } } }};
const gradient = [_]zui.style.Background{.{ .image = .{ .linear = .{ .stops = &.{ .{ .color = .rgb(0xf97316) }, .{ .color = .rgb(0x06b6d4) } } } } }};
