//! Decorations from a sheet read at run time: the shorthand with a style
//! and a color, the longhands one by one, an underline under the descents,
//! an offset an element around hands down, and a link inside a paragraph,
//! underlined in its own color.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    line(ui, "under", "An underline from the shorthand");
    line(ui, "double", "A double red underline, from one declaration");
    line(ui, "struck", "A line through two pixels thick");
    line(ui, "below", "Underlined below the descents: gyp");
    line(ui, "dotted", "A dotted overline in green");
    {
        const lowered = ui.open(.{ .classes = classes(&.{"lowered"}) });
        defer ui.close(lowered);
        line(ui, "under", "An offset its parent hands down");
    }
    const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write("Text with ", .{});
    {
        const link = ui.open(.{ .classes = classes(&.{"link"}) });
        defer ui.close(link);
        ui.write("a link", .{});
    }
    ui.write(" in the middle.", .{});
}

fn line(ui: *zui.Ui, comptime name: []const u8, bytes: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{name}) });
    defer ui.close(box);
    ui.write(bytes, .{});
}
