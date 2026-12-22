//! Inline boxes that overhang their line by half a pixel. WebKit rounds
//! each edge of a box from where it stands on the page, a half up
//! (`snapRectToDevicePixels`), not from its paragraph's corner, where an
//! edge at -4.5 would round the other way.

const zui = @import("zui");

const blue: zui.geometry.Color = .rgb(0x2563eb);

fn big(ui: *zui.Ui, words: []const u8) void {
    const span = ui.open(.{ .background = .rgb(0xfde68a), .border = .{ .color = .rgb(0xb91c1c), .widths = .all(2) } });
    defer ui.close(span);
    ui.styleText(.{ .size = 24 });
    ui.write(words, .{});
}

fn wide(ui: *zui.Ui, words: []const u8) void {
    const span = ui.open(.{ .background = .rgb(0xbfdbfe), .border = .{ .color = .rgb(0x1d4ed8), .widths = .all(1) }, .padding = .symmetric(3, 0) });
    defer ui.close(span);
    ui.styleText(.{ .size = 18 });
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .padding = .all(12) });
    defer ui.close(page);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 300 }, .background = .rgb(0xf1f5f9) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Words before ", .{});
        big(ui, "a larger box");
        ui.write(" and words after it on the line.", .{});
    }
    ui.close(ui.open(.{ .width = .{ .fixed = 300 }, .height = .{ .fixed = 6 }, .background = blue }));
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 300 }, .background = .rgb(0xfef9c3) }, .{});
        defer ui.closeParagraph(p);
        ui.write("A box ", .{});
        wide(ui, "that crosses to a second line of the paragraph");
        ui.write(" has a fragment on each.", .{});
    }
    ui.close(ui.open(.{ .width = .{ .fixed = 300 }, .height = .{ .fixed = 3.5 }, .background = blue }));
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 300 }, .background = .rgb(0xdcfce7) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Half a pixel down, ", .{});
        big(ui, "the box");
        ui.write(" stands whole again, and ", .{});
        wide(ui, "this one");
        ui.write(" does not.", .{});
    }
    const row = ui.open(.{ .direction = .row });
    defer ui.close(row);
    ui.close(ui.open(.{ .width = .{ .fixed = 10.5 }, .height = .{ .fixed = 6 }, .background = blue }));
    const p = ui.openParagraph(.{ .width = .{ .fixed = 280 }, .background = .rgb(0xf1f5f9) }, .{});
    defer ui.closeParagraph(p);
    ui.write("Half a pixel across, ", .{});
    wide(ui, "an inline box");
    ui.write(" rounds its sides from the page.", .{});
}
