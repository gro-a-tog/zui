//! Absolute elements leave flow and are placed in the padding box of the
//! positioned element around them (css-position-3 sections 2.1 and 3.2):
//! from each pair of insets, stretched between two insets where their size
//! is `auto`, centered by `auto` margins between two insets where their
//! size is set, and shrunk to fit their content beside an `auto` inset (CSS
//! 2.2 sections 10.3.7 and 10.6.4). The two blocks in flow stack as though
//! the absolute ones were not there.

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
    const frame = ui.open(sized(300, 200, 0xe5e7eb, .{
        .display = .block,
        .position = .relative,
        .margin = .{ .top = px(10), .left = px(20) },
        .border = .{ .widths = .all(5), .color = .rgb(0x374151) },
        .padding = .all(10),
    }));
    defer ui.close(frame);
    leaf(ui, sized(100, 30, 0xfca5a5, .{}));
    leaf(ui, sized(40, 40, 0xfdba74, .{ .position = .absolute, .inset = &.{ .top = px(0), .left = px(0) } }));
    leaf(ui, sized(40, 40, 0x86efac, .{ .position = .absolute, .inset = &.{ .bottom = px(0), .right = px(0) } }));
    leaf(ui, .{ .position = .absolute, .inset = &.{ .top = px(50), .left = px(20), .right = px(20) }, .height = .{ .fixed = 20 }, .background = .rgb(0x93c5fd) });
    leaf(ui, .{ .position = .absolute, .inset = &.{ .top = px(80), .bottom = px(30), .left = px(60) }, .width = .{ .fixed = 20 }, .background = .rgb(0xc4b5fd) });
    leaf(ui, sized(60, 30, 0xf9a8d4, .{ .position = .absolute, .inset = &.zero, .margin = .auto }));
    {
        const fitted = ui.open(.{ .position = .absolute, .inset = &.{ .top = px(10), .right = px(10) }, .padding = .all(5), .background = .rgb(0xbe185d) });
        defer ui.close(fitted);
        leaf(ui, sized(30, 15, 0xfde68a, .{}));
    }
    leaf(ui, sized(100, 30, 0x1e40af, .{}));
}
