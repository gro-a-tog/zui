//! A relative element moves by its insets after flow places it, with
//! everything inside it, and the elements around it stay where flow put
//! them: `left` wins over `right`, `top` over `bottom`, and a percent is of
//! the containing block (css-position-3 section 3.1). The positioned
//! elements paint over those in flow (CSS 2.2 Appendix E).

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
        const row = ui.open(.{ .direction = .row, .gap = 10, .padding = .all(10), .background = .rgb(0xe5e7eb) });
        defer ui.close(row);
        leaf(ui, sized(50, 40, 0xfca5a5, .{}));
        leaf(ui, sized(50, 40, 0xfdba74, .{ .position = .relative, .inset = &.{ .top = px(10), .left = px(15) } }));
        leaf(ui, sized(50, 40, 0x86efac, .{ .position = .relative, .inset = &.{ .bottom = px(5), .right = px(10) } }));
        leaf(ui, sized(50, 40, 0x93c5fd, .{ .position = .relative, .inset = &.{ .top = px(5), .bottom = px(30), .left = px(5), .right = px(30) } }));
        leaf(ui, sized(50, 40, 0xc4b5fd, .{}));
    }
    const blocks = ui.open(sized(300, 120, 0xe5e7eb, .{ .display = .block, .margin = .{ .top = px(20) }, .padding = .all(10) }));
    defer ui.close(blocks);
    leaf(ui, .{ .display = .block, .height = .{ .fixed = 20 }, .background = .rgb(0xf9a8d4) });
    leaf(ui, sized(100, 20, 0xbe185d, .{ .position = .relative, .inset = &.{ .left = .{ .percent = 0.1 }, .top = .{ .percent = 0.25 } } }));
    const outer = ui.open(sized(100, 20, 0x1e40af, .{ .position = .relative, .inset = &.{ .left = px(20) } }));
    defer ui.close(outer);
    leaf(ui, sized(30, 10, 0xfde68a, .{ .position = .relative, .inset = &.{ .left = px(10), .top = px(5) } }));
}
