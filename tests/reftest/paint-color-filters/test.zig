//! The color functions of `filter`, each on the same gradient: grayscale,
//! sepia, saturate, hue-rotate, invert, brightness, contrast and opacity,
//! and a drop shadow.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 12 });
        defer ui.close(row);
        for (&first) |*f| swatch(ui, f);
    }
    {
        const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 12 });
        defer ui.close(row);
        for (&second) |*f| swatch(ui, f);
    }
    const row = ui.open(.{ .direction = .row, .padding = .{ .top = 10, .bottom = 10, .left = 20, .right = 20 }, .gap = 12 });
    defer ui.close(row);
    ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 50 }, .background = .rgb(0xf59e0b), .filter = &shadow }));
}

const first = [_]zui.style.Filter{ .{ .grayscale = 1 }, .{ .sepia = 1 }, .{ .saturate = 3 }, .{ .hue_rotate = 90 } };
const second = [_]zui.style.Filter{ .{ .invert = 1 }, .{ .brightness = 1.5 }, .{ .contrast = 2 }, .{ .opacity = 0.5 } };
const shadow = [_]zui.style.Filter{.{ .drop_shadow = .{ .offset = .{ .x = 6, .y = 6 }, .blur = 3, .color = .rgba(0x00000080) } }};
const gradient = [_]zui.style.Background{.{ .image = .{ .linear = .{ .angle = 90, .stops = &.{ .{ .color = .rgb(0xef4444) }, .{ .color = .rgb(0x22c55e) }, .{ .color = .rgb(0x3b82f6) } } } } }};

/// A gradient filtered by `f`, which the frame's paint reads.
fn swatch(ui: *zui.Ui, f: *const zui.style.Filter) void {
    ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 50 }, .backgrounds = &gradient, .filter = f[0..1] }));
}
