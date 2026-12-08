//! A scroll container scrolled 100 down, which mounts a view of eight rows
//! with two fixed boxes: an orange one 10 from the window's bottom right
//! corner and a purple one 10 from its top, its left edge halfway across.
//! The view hands both to the root, which places them against the window,
//! the initial containing block (css-position-3 section 2.1), so neither
//! moves with the scroll nor is cut by the container's clip.

const zui = @import("zui");
const style = zui.style;

fn px(length: f32) style.Length {
    return .{ .fixed = length };
}

pub fn declare(ui: *zui.Ui) void {
    const list = ui.open(.{
        .id = .named("list"),
        .display = .block,
        .width = .{ .fixed = 300 },
        .height = .{ .fixed = 200 },
        .margin = .all(20),
        .scroll = .vertical,
        .background = .rgb(0xe5e7eb),
    });
    defer ui.close(list);
    // As `overflow: hidden` on the HTML side, it draws no scrollbar.
    ui.styleScrollbar(.{ .width = .none });
    _ = ui.mount(Rows, .{}, .{ .display = .block, .width = .fill });
    ui.scrollTo(list, .{ .y = 100 });
}

/// Eight rows 40 high and the two fixed boxes.
const Rows = struct {
    pub const Props = struct {};

    pub fn render(_: *Rows, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill });
        defer ui.close(root);
        for (0..8) |i| ui.close(ui.open(.{ .id = .index(i), .display = .block, .width = .fill, .height = .{ .fixed = 40 }, .background = .rgb(if (i % 2 == 0) 0x93c5fd else 0x86efac) }));
        ui.close(ui.open(.{ .position = .fixed, .inset = &.{ .right = px(10), .bottom = px(10) }, .width = .{ .fixed = 50 }, .height = .{ .fixed = 20 }, .background = .rgb(0xf97316) }));
        ui.close(ui.open(.{ .position = .fixed, .inset = &.{ .top = px(10), .left = .{ .percent = 0.5 } }, .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .background = .rgb(0xa855f7) }));
    }
};
