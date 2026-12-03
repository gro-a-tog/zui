//! A box scaled to half its size inside a positioned frame, and a box
//! scaled to one and a half beside it. Each holds boxes positioned by
//! percentages. A transform makes the containing block of the positioned
//! elements inside it (css-transforms-1 section 2), so their insets and
//! sizes are fractions of the scaled box, not of the frame around it, and
//! they scale with it: the red box takes the middle half of the first box
//! from its middle down, the blue one sits a tenth of its width from its
//! right at its bottom, and the green box takes the middle half of the
//! second box from its middle down.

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
        const frame = ui.open(sized(260, 180, 0xf1f5f9, .{ .display = .block, .position = .relative, .margin = .all(10) }));
        defer ui.close(frame);
        const scaled = ui.open(sized(200, 120, 0xe5e7eb, .{ .display = .block, .margin = .all(30), .transform = .scaling(.{ .x = 0.5, .y = 0.5, .z = 1 }) }));
        defer ui.close(scaled);
        leaf(ui, .{
            .position = .absolute,
            .inset = &.{ .left = .{ .percent = 0.25 }, .top = .{ .percent = 0.5 } },
            .width = .{ .percent = 0.5 },
            .height = .{ .percent = 0.25 },
            .background = .rgb(0xfca5a5),
        });
        leaf(ui, sized(40, 20, 0x93c5fd, .{ .position = .absolute, .inset = &.{ .right = .{ .percent = 0.1 }, .bottom = px(0) } }));
    }
    {
        const scaled = ui.open(sized(80, 60, 0xe5e7eb, .{ .display = .block, .margin = .symmetric(20, 50), .transform = .scaling(.{ .x = 1.5, .y = 1.5, .z = 1 }) }));
        defer ui.close(scaled);
        leaf(ui, .{
            .position = .absolute,
            .inset = &.{ .left = .{ .percent = 0.25 }, .top = .{ .percent = 0.5 } },
            .width = .{ .percent = 0.5 },
            .height = .{ .percent = 0.4 },
            .background = .rgb(0x86efac),
        });
    }
}
