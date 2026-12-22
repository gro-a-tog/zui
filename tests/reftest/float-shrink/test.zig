//! Floats whose width is `auto` shrink to fit (CSS 2.2 section 10.3.5),
//! fractions of a pixel included, up to their maximum, inside which their
//! text wraps.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    {
        const badge = ui.open(.{ .display = .block, .float = .left, .padding = .symmetric(10, 6), .margin = .{ .right = .{ .fixed = 8 } }, .background = .rgb(0xdbeafe) });
        defer ui.close(badge);
        ui.write("Badge", .{});
    }
    {
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("The float fits its word, and these lines start past its right edge, which falls between two pixels.", .{});
    }
    {
        const note = ui.open(.{
            .display = .block,
            .float = .right,
            .max_width = .{ .fixed = 150 },
            .padding = .all(6),
            .margin = .{ .top = .{ .fixed = 8 }, .left = .{ .fixed = 8 } },
            .background = .rgb(0xfde68a),
        });
        defer ui.close(note);
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("A float whose text is wider than its maximum wraps inside it.", .{});
    }
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("Lines beside a float that shrank to fit its text wrap at its left margin edge.", .{});
}
