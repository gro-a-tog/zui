//! A float in a box that contains it: a flow root, and a scroll container,
//! start block formatting contexts and grow to hold the bottom margin edges
//! of their floats, while a block in flow that holds only a float has no
//! height and its float reaches the lines after it (CSS 2.2 sections 9.4.1,
//! 9.5 and 10.6.7). The box around them all is a flex item, which starts a
//! block formatting context too, and holds the last float.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    {
        const root = ui.open(.{ .display = .flow_root, .padding = .all(6), .background = .rgb(0xdbeafe) });
        defer ui.close(root);
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 50 }, .height = .{ .fixed = 50 }, .background = .rgb(0x3b82f6) }));
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("A flow root grows to hold its float.", .{});
    }
    {
        const holder = ui.open(.{ .display = .block, .margin = .{ .top = .{ .fixed = 10 } }, .background = .rgb(0xfecaca) });
        defer ui.close(holder);
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 50 }, .height = .{ .fixed = 45 }, .background = .rgb(0xf59e0b) }));
    }
    {
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("A block that holds only a float has no height, so the float reaches past it, beside these lines.", .{});
    }
    const scrolled = ui.open(.{ .display = .block, .scroll = .vertical, .margin = .{ .top = .{ .fixed = 10 } }, .padding = .all(4), .background = .rgb(0xbbf7d0) });
    defer ui.close(scrolled);
    ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 40 }, .height = .{ .fixed = 30 }, .background = .rgb(0x16a34a) }));
}
