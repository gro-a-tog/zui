//! A hover look on an element inside a turned plane shows where the plane
//! draws the element. The panel turns a quarter about its middle, and the
//! pointer rests on its second button where the turn shows it, a place that
//! the panel's own coordinates leave empty. That button takes its hover
//! look, the first keeps its rest, and no body runs for either.

const zui = @import("zui");
const std = @import("std");

fn button(ui: *zui.Ui, left: f32) void {
    ui.close(ui.open(.{
        .margin = .{ .left = .{ .fixed = left }, .top = .{ .fixed = 20 } },
        .width = .{ .fixed = 30 },
        .height = .{ .fixed = 20 },
        .background = .rgb(0x3b82f6),
        .hover = .{ .background = .rgb(0xf97316) },
        .clickable = true,
    }));
}

pub fn declare(ui: *zui.Ui) void {
    const panel = ui.open(.{
        .direction = .row,
        .margin = .{ .left = .{ .fixed = 40 }, .top = .{ .fixed = 40 } },
        .width = .{ .fixed = 160 },
        .height = .{ .fixed = 60 },
        .transform = .rotationZ(std.math.pi / 2.0),
        .background = .rgb(0xe5e7eb),
    });
    defer ui.close(panel);
    button(ui, 20);
    button(ui, 30);
}
