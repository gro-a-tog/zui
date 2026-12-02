//! A conic gradient from an angle, one off center with hard stops, and
//! repeating linear gradients, as stripes at an angle and in steps. The
//! layers are constants, since a box holds a slice of them past the body.

const zui = @import("zui");
const Background = zui.style.Background;

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 12 });
        defer ui.close(row);
        square(ui, &wheel);
        square(ui, &quarters);
        square(ui, &stripes);
    }
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 12 });
    defer ui.close(row);
    ui.close(ui.open(.{ .width = .{ .fixed = 220 }, .height = .{ .fixed = 40 }, .backgrounds = &steps }));
}

const dark: zui.geometry.Color = .rgb(0x111827);
const light: zui.geometry.Color = .rgb(0xf9fafb);
const wheel = [_]Background{.{ .image = .{ .conic = .{ .from = 45, .stops = &.{ .{ .color = .rgb(0xef4444) }, .{ .color = .rgb(0xeab308) }, .{ .color = .rgb(0x22c55e) }, .{ .color = .rgb(0x3b82f6) }, .{ .color = .rgb(0xef4444) } } } } }};
const quarters = [_]Background{.{ .image = .{ .conic = .{ .center = .{ .x = .share(0.3), .y = .share(0.7) }, .stops = &.{
    .{ .color = dark, .at = .pixels(0) },    .{ .color = dark, .at = .pixels(90) },
    .{ .color = light, .at = .pixels(90) },  .{ .color = light, .at = .pixels(180) },
    .{ .color = dark, .at = .pixels(180) },  .{ .color = dark, .at = .pixels(270) },
    .{ .color = light, .at = .pixels(270) },
} } } }};
const stripes = [_]Background{.{ .image = .{ .linear = .{ .angle = 45, .repeating = true, .stops = &.{
    .{ .color = .rgb(0x0f766e), .at = .pixels(0) },  .{ .color = .rgb(0x0f766e), .at = .pixels(10) },
    .{ .color = .rgb(0xccfbf1), .at = .pixels(10) }, .{ .color = .rgb(0xccfbf1), .at = .pixels(20) },
} } } }};
const steps = [_]Background{.{ .image = .{ .linear = .{ .angle = 90, .repeating = true, .stops = &.{ .{ .color = .rgb(0x1e40af) }, .{ .color = .rgb(0x93c5fd), .at = .pixels(25) } } } } }};

fn square(ui: *zui.Ui, layers: []const Background) void {
    ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .backgrounds = layers }));
}
