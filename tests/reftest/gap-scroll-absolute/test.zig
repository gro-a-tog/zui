//! Two scroll containers scrolled to the end, each with an absolute box
//! placed against the container or a box inside it, which adds to the
//! scrollable overflow (css-overflow-3 section 2.2).

const zui = @import("zui");
const style = zui.style;

fn px(length: f32) style.Length {
    return .{ .fixed = length };
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    for (0..2) |i| {
        const list = ui.open(.{
            .id = .index(i),
            .display = .block,
            .width = .{ .fixed = 150 },
            .height = .{ .fixed = 100 },
            .scroll = .vertical,
            .position = .relative,
            .background = .rgb(0xe5e7eb),
        });
        defer ui.close(list);
        // As `overflow: hidden` on the HTML side, it draws no scrollbar.
        ui.styleScrollbar(.{ .width = .none });
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 60 }, .background = .rgb(0x93c5fd) }));
        const holder = ui.open(.{ .display = .block, .position = if (i == 1) .relative else .static, .margin = .{ .left = px(10) } });
        defer ui.close(holder);
        ui.close(ui.open(.{ .position = .absolute, .inset = &.{ .top = px(150 - @as(f32, @floatFromInt(i)) * 60), .left = px(20) }, .width = .{ .fixed = 80 }, .height = .{ .fixed = 30 }, .background = .rgb(0xf59e0b) }));
        ui.scrollTo(list, .{ .y = 1000 });
    }
}
