//! A hidden span keeps the room its words take on the line and paints
//! neither them nor its background, and in a hidden paragraph a span that
//! asks for `visible` shows its words where they would stand.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 300 } }, .{});
        defer ui.closeParagraph(p);
        ui.write("Before ", .{});
        {
            const span = ui.open(.{ .background = .rgb(0xfde68a) });
            defer ui.close(span);
            ui.styleVisibility(.hidden);
            ui.write("the hidden words", .{});
        }
        ui.write(" and after.", .{});
    }
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 300 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleVisibility(.hidden);
        ui.write("A hidden paragraph with ", .{});
        {
            const span = ui.open(.{});
            defer ui.close(span);
            ui.styleVisibility(.visible);
            ui.styleText(.{ .color = .rgb(0x1d4ed8) });
            ui.write("one visible span", .{});
        }
        ui.write(" in it.", .{});
    }
}
