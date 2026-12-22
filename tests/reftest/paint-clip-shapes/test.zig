//! Each shape of `clip-path`, each cutting three children. No two overlap,
//! since WebKit cuts each thing it draws on its own, so the one below bleeds
//! through an antialiased edge.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 6 });
    defer ui.close(row);
    for (&shapes) |*shape| {
        const c = ui.open(.{ .width = .{ .fixed = 90 }, .height = .{ .fixed = 90 }, .clip_path = shape });
        defer ui.close(c);
        ui.close(ui.open(.{ .width = .{ .fixed = 90 }, .height = .{ .fixed = 30 }, .background = .rgb(0x2563eb) }));
        ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 30 }, .background = .rgb(0xf59e0b) }));
        ui.close(ui.open(.{ .width = .{ .fixed = 90 }, .height = .{ .fixed = 30 }, .background = .rgb(0x2563eb) }));
    }
}

const shapes = [_]zui.style.ClipPath{
    .{ .inset = .{ .top = .pixels(10), .right = .pixels(5), .bottom = .pixels(20), .left = .pixels(15), .radius = .all(12) } },
    .{ .circle = .{ .radius = .{ .length = .share(0.4) } } },
    .{ .ellipse = .{ .x = .{ .length = .pixels(30) }, .y = .{ .length = .pixels(40) }, .center = .{ .x = .share(0.4), .y = .share(0.5) } } },
    .{ .polygon = &.{ .{ .x = .share(0.5), .y = .share(0) }, .{ .x = .share(1), .y = .share(1) }, .{ .x = .share(0), .y = .share(1) } } },
};
