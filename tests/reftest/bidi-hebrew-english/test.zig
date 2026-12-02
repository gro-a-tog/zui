//! Hebrew words inside English paragraphs that read left to right: each
//! Hebrew stretch reads right to left in its place, and the lines wrap on
//! the logical text.

const zui = @import("zui");

pub const system_fonts = true;

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 260 }, .padding = .all(8), .background = .rgb(0xf1f5f9) }, .{});
        defer ui.closeParagraph(p);
        ui.write("The word \u{5e9}\u{5dc}\u{5d5}\u{5dd} means peace, and \u{5ea}\u{5d5}\u{5d3}\u{5d4} \u{5e8}\u{5d1}\u{5d4} means thank you very much.", .{});
    }
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 200 }, .padding = .all(8), .background = .rgb(0xfef9c3) }, .{});
        defer ui.closeParagraph(p);
        ui.write("A sentence with \u{5e2}\u{5d1}\u{5e8}\u{5d9}\u{5ea} \u{5e7}\u{5e6}\u{5e8}\u{5d4} in the middle wraps to its width.", .{});
    }
}
