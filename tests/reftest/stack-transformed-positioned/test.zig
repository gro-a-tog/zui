//! A transform makes a stacking context and the containing block of every
//! positioned and fixed element inside it (css-transforms-1 section 2), and
//! a sticky header inside a transformed box sticks to its scroll container
//! (css-position-3 section 3.4).

const zui = @import("zui");
const style = zui.style;

fn px(length: f32) style.Length {
    return .{ .fixed = length };
}

fn sized(w: f32, h: f32, color: u24, extra: style.Box) style.Box {
    var box = extra;
    box.width = .{ .fixed = w };
    box.height = .{ .fixed = h };
    box.background = .rgb(color);
    return box;
}

fn leaf(ui: *zui.Ui, box: style.Box) void {
    ui.close(ui.open(box));
}

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row });
    defer ui.close(row);
    {
        const turned = ui.open(sized(160, 200, 0xe5e7eb, .{ .display = .block, .margin = .all(20), .transform = .translation(.{ .x = 10, .y = 10, .z = 0 }) }));
        defer ui.close(turned);
        leaf(ui, sized(60, 40, 0xfca5a5, .{ .position = .absolute, .inset = &.{ .left = px(20), .top = px(20) }, .z_index = 2 }));
        leaf(ui, sized(60, 40, 0x93c5fd, .{ .position = .absolute, .inset = &.{ .left = px(50), .top = px(40) }, .z_index = 1 }));
        leaf(ui, sized(40, 20, 0xa855f7, .{ .position = .fixed, .inset = &.{ .right = px(10), .bottom = px(10) } }));
    }
    {
        const turned = ui.open(sized(160, 200, 0xe5e7eb, .{ .display = .block, .margin = .all(20), .transform = .translation(.{ .x = 10, .y = 10, .z = 0 }) }));
        defer ui.close(turned);
        const list = ui.open(sized(140, 100, 0xf1f5f9, .{ .id = .named("list"), .display = .block, .margin = .all(10), .scroll = .vertical }));
        defer ui.close(list);
        leaf(ui, .{ .display = .block, .position = .sticky, .inset = &.{ .top = px(0) }, .width = .fill, .height = .{ .fixed = 20 }, .background = .rgb(0xfdba74) });
        for (0..5) |i| leaf(ui, .{ .id = .index(i), .display = .block, .width = .fill, .height = .{ .fixed = 30 }, .background = .rgb(if (i % 2 == 0) 0x93c5fd else 0x86efac) });
        ui.scrollTo(list, .{ .y = 40 });
    }
}
