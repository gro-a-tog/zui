//! A fixed element is placed against the window whatever is positioned
//! around it, where an absolute element takes the positioned element around
//! it (css-position-3 sections 2.1 and 3.2). Percent insets are of the
//! window, and negative margins pull a box back by half its size.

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
    {
        const frame = ui.open(sized(200, 100, 0xe5e7eb, .{ .display = .block, .position = .relative, .margin = .all(20) }));
        defer ui.close(frame);
        leaf(ui, sized(50, 30, 0xfca5a5, .{ .position = .fixed, .inset = &.{ .top = px(10), .right = px(10) } }));
        leaf(ui, .{ .position = .fixed, .inset = &.{ .bottom = px(0), .left = px(0), .right = px(0) }, .height = .{ .fixed = 20 }, .background = .rgb(0x86efac) });
        leaf(ui, sized(40, 40, 0x93c5fd, .{ .position = .absolute, .inset = &.{ .bottom = px(10), .left = px(10) } }));
    }
    leaf(ui, sized(40, 40, 0xc4b5fd, .{
        .position = .fixed,
        .inset = &.{ .top = .{ .percent = 0.5 }, .left = .{ .percent = 0.5 } },
        .margin = .{ .top = px(-20), .left = px(-20) },
    }));
}
