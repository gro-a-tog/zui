//! Rounded corners where sides of two colors meet: a border of four widths
//! and four colors, one of four colors and one width, and one whose right
//! side alone has its own color, with corners of two radii. WebKit clips
//! each side to its half of a rounded corner with an antialiased edge and
//! draws the top and the bottom before the left and the right, so the
//! diagonal mixes the two colors with the background.

const zui = @import("zui");

fn box(look: zui.style.Box) zui.style.Box {
    var sized = look;
    sized.width = .{ .fixed = 110 };
    sized.height = .{ .fixed = 80 };
    return sized;
}

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .gap = 16, .padding = .all(20) });
    defer ui.close(row);
    ui.close(ui.open(box(.{
        .background = .rgb(0xf8fafc),
        .border = .{ .widths = .{ .top = 4, .right = 10, .bottom = 6, .left = 8 }, .color = .rgb(0x0f766e), .colors = .{ .top = .rgb(0x0f766e), .right = .rgb(0xb91c1c), .bottom = .rgb(0x1d4ed8), .left = .rgb(0xca8a04) } },
        .radius = .all(14),
    })));
    ui.close(ui.open(box(.{
        .background = .rgb(0xffffff),
        .border = .{ .widths = .all(8), .color = .rgb(0xdc2626), .colors = .{ .top = .rgb(0xdc2626), .right = .rgb(0x2563eb), .bottom = .rgb(0x16a34a), .left = .rgb(0xf59e0b) } },
        .radius = .all(24),
    })));
    ui.close(ui.open(box(.{
        .background = .rgb(0xffffff),
        .border = .{ .widths = .all(6), .color = .rgb(0x7c3aed), .colors = .{ .top = .rgb(0x7c3aed), .right = .rgb(0xf97316), .bottom = .rgb(0x7c3aed), .left = .rgb(0x7c3aed) } },
        .radius = .{ .top_left = 30, .top_right = 12, .bottom_right = 30, .bottom_left = 12 },
    })));
}
