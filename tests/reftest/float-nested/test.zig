//! Floats share their block formatting context: a float inside a block in
//! flow goes to its side of that block's content box and stands beside the
//! floats and the lines that come after the block. A float starts a block
//! formatting context of its own, which shrinks to fit the floats inside it
//! side by side and grows to hold them (CSS 2.2 sections 9.4.1, 9.5.1 and
//! 10.6.7).

const zui = @import("zui");

fn float(ui: *zui.Ui, side: zui.style.Float, width: f32, height: f32, color: u24) void {
    ui.close(ui.open(.{ .float = side, .width = .{ .fixed = width }, .height = .{ .fixed = height }, .background = .rgb(color) }));
}

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    {
        const indented = ui.open(.{ .display = .block, .padding = .{ .left = 20 } });
        defer ui.close(indented);
        float(ui, .left, 50, 40, 0x3b82f6);
    }
    float(ui, .left, 30, 20, 0x60a5fa);
    {
        const holder = ui.open(.{ .display = .block, .float = .right, .padding = .all(4), .background = .rgb(0xfde68a) });
        defer ui.close(holder);
        float(ui, .left, 20, 30, 0xf59e0b);
        float(ui, .left, 20, 20, 0xd97706);
    }
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("Floats from a block inside the context and from the context itself shorten these lines alike, and a float holds the floats inside it.", .{});
}
