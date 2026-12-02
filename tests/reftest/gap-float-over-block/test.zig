//! A float paints above the backgrounds of the blocks in flow after it,
//! whose boxes run under it, as CSS 2.2 Appendix E paints the floats of a
//! stacking context (step 5) after the backgrounds of its blocks (step 4).
//! The text of the paragraph after them wraps beside the float.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 80 }, .height = .{ .fixed = 60 }, .margin = .{ .right = .{ .fixed = 10 } }, .background = .rgb(0x3b82f6) }));
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 25 }, .background = .rgb(0x86efac) }));
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 20 }, .background = .rgb(0xfca5a5) }));
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("The two blocks above run under the float, which covers their backgrounds, and these lines start beside it.", .{});
}
