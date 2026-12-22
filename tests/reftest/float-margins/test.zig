//! A float's margins never collapse, shorten the lines beside it, and take
//! percents of the containing block's width. Between collapsing margins, a
//! float stands where an empty block would (CSS 2.2 sections 8.3.1, 9.5.1).

const zui = @import("zui");

fn margins(top: f32, bottom: f32) zui.style.Margin {
    return .{ .top = .{ .fixed = top }, .bottom = .{ .fixed = bottom } };
}

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = margins(0, 20), .background = .rgb(0x94a3b8) }));
    ui.close(ui.open(.{
        .float = .left,
        .width = .{ .fixed = 40 },
        .height = .{ .fixed = 30 },
        .margin = .{ .top = .{ .fixed = 4 }, .right = .{ .fixed = 12 }, .bottom = .{ .fixed = 6 }, .left = .{ .fixed = 8 } },
        .background = .rgb(0x3b82f6),
    }));
    {
        const p = ui.openParagraph(.{ .margin = margins(30, 0) }, .{});
        defer ui.closeParagraph(p);
        ui.write("The float stands where an empty block would, after the margin above it, and this paragraph's margin takes it lower.", .{});
    }
    const wrapper = ui.open(.{ .display = .block, .margin = margins(16, 0) });
    defer ui.close(wrapper);
    ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 50 }, .height = .{ .fixed = 30 }, .margin = .{ .left = .{ .percent = 0.1 } }, .background = .rgb(0xf59e0b) }));
    const p = ui.openParagraph(.{ .margin = margins(24, 0) }, .{});
    defer ui.closeParagraph(p);
    ui.write("A float first in a block whose paragraph's margin collapses through the block stands level with that paragraph.", .{});
}
