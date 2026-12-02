//! Radial gradients: a circle to the farthest corner, an ellipse to its
//! closest sides away from the center, a circle of a given radius with
//! three stops, and a repeating one. The layers are constants, since a box
//! holds a slice of them past the body.

const zui = @import("zui");
const Background = zui.style.Background;

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 12 });
        defer ui.close(row);
        layered(ui, &farthest);
        layered(ui, &closest);
        layered(ui, &sized);
    }
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 12 });
    defer ui.close(row);
    layered(ui, &rings);
}

const farthest = [_]Background{.{ .image = .{ .radial = .{ .circle = true, .stops = &.{ .{ .color = .rgb(0xfef08a) }, .{ .color = .rgb(0xb91c1c) } } } } }};
const closest = [_]Background{.{ .image = .{ .radial = .{ .extent = .closest_side, .center = .{ .x = .share(0.3), .y = .share(0.4) }, .stops = &.{ .{ .color = .rgb(0x22d3ee) }, .{ .color = .rgb(0x1e3a8a) } } } } }};
const sized = [_]Background{.{ .image = .{ .radial = .{
    .circle = true,
    .extent = .{ .radii = .{ .x = .pixels(30), .y = .pixels(30) } },
    .center = .{ .x = .pixels(60), .y = .pixels(40) },
    .stops = &.{ .{ .color = .rgb(0xffffff) }, .{ .color = .rgb(0xa855f7), .at = .share(0.5) }, .{ .color = .rgb(0x000000) } },
} } }};
const rings = [_]Background{.{ .image = .{ .radial = .{ .circle = true, .repeating = true, .stops = &.{
    .{ .color = .rgb(0xf43f5e), .at = .pixels(0) },
    .{ .color = .rgb(0xf43f5e), .at = .pixels(6) },
    .{ .color = .rgb(0xfde68a), .at = .pixels(6) },
    .{ .color = .rgb(0xfde68a), .at = .pixels(12) },
} } } }};

fn layered(ui: *zui.Ui, layers: []const Background) void {
    ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .backgrounds = layers }));
}
