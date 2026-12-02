//! Floats beside paragraphs: a left float shortens the lines beside it from
//! the left, and the lines below it take the whole width; a right float
//! starts where the flow has reached and shortens the lines beside its
//! margin box from the right (CSS 2.2 sections 9.5 and 9.5.1).

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 80 }, .height = .{ .fixed = 50 }, .margin = .{ .right = .{ .fixed = 10 } }, .background = .rgb(0x3b82f6) }));
    {
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("A float stands at the left of this paragraph, so its first lines wrap beside it, and the lines after the float reach across the whole width of the box.", .{});
    }
    ui.close(ui.open(.{
        .float = .right,
        .width = .{ .fixed = 60 },
        .height = .{ .fixed = 70 },
        .margin = .{ .top = .{ .fixed = 6 }, .bottom = .{ .fixed = 4 }, .left = .{ .fixed = 8 } },
        .background = .rgb(0xf59e0b),
    }));
    {
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("A float at the right shortens these lines from the other side, from where it starts until its bottom margin ends.", .{});
    }
}
