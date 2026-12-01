//! Flex lengths, as CSS Flexible Box Layout section 9.7 resolves them:
//! children that grow by weight with one stopped at its maximum, children
//! that shrink by basis times weight with one stopped at its minimum, a
//! child that shrinks no further than its content unless its minimum is
//! zero, and weights that sum below one.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 380 }, .height = .{ .fixed = 40 }, .margin = .all(10), .gap = 10, .align_cross = .stretch, .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        ui.close(ui.open(.{ .flex = .weight(1), .background = .rgb(0xfca5a5) }));
        ui.close(ui.open(.{ .flex = .weight(3), .background = .rgb(0x93c5fd) }));
        ui.close(ui.open(.{ .flex = .weight(1), .max_width = .{ .fixed = 40 }, .background = .rgb(0x86efac) }));
    }
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 300 }, .height = .{ .fixed = 30 }, .margin = .{ .left = .{ .fixed = 10 }, .bottom = .{ .fixed = 10 } }, .align_cross = .stretch, .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        ui.close(ui.open(.{ .flex = .{ .shrink = 1, .basis = .{ .fixed = 200 } }, .min_width = .zero, .background = .rgb(0xfde68a) }));
        ui.close(ui.open(.{ .flex = .{ .shrink = 1, .basis = .{ .fixed = 100 } }, .min_width = .zero, .background = .rgb(0xc4b5fd) }));
        ui.close(ui.open(.{ .flex = .{ .shrink = 1, .basis = .{ .fixed = 100 } }, .min_width = .zero, .background = .rgb(0xfdba74) }));
    }
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 300 }, .height = .{ .fixed = 30 }, .margin = .{ .left = .{ .fixed = 10 }, .bottom = .{ .fixed = 10 } }, .align_cross = .stretch, .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        ui.close(ui.open(.{ .flex = .{ .shrink = 1, .basis = .{ .fixed = 200 } }, .min_width = .{ .fixed = 180 }, .background = .rgb(0xa5f3fc) }));
        ui.close(ui.open(.{ .flex = .{ .shrink = 1, .basis = .{ .fixed = 200 } }, .min_width = .zero, .background = .rgb(0xf9a8d4) }));
    }
    for ([_]zui.style.Length{ .auto, .zero }, [_]f32{ 20, 10 }) |minimum, height| {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 100 }, .height = .{ .fixed = 20 }, .margin = .{ .left = .{ .fixed = 10 }, .bottom = .{ .fixed = 10 } }, .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        const child = ui.open(.{ .flex = .initial, .min_width = minimum, .background = .rgb(0xd9f99d) });
        defer ui.close(child);
        ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = height }, .background = .rgb(0x4d7c0f) }));
    }
    {
        const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 380 }, .height = .{ .fixed = 30 }, .margin = .{ .left = .{ .fixed = 10 } }, .align_cross = .stretch, .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        ui.close(ui.open(.{ .flex = .{ .grow = 0.25, .basis = .{ .fixed = 0 } }, .background = .rgb(0xfecaca) }));
        ui.close(ui.open(.{ .flex = .{ .grow = 0.25, .basis = .{ .fixed = 0 } }, .background = .rgb(0xbfdbfe) }));
    }
}
