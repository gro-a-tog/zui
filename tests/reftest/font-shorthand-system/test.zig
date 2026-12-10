//! The system keywords of the `font` shorthand from a sheet read at run
//! time, each under a parent of another style, weight and line height,
//! which a system font sets whole (css-fonts-4 §2.1.3), and a family that
//! bears the name of a system color.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime class: []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{ "line", class }) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, "caption", "caption: upright 400, normal height");
    paragraph(ui, "icon", "icon: upright 400, normal height");
    paragraph(ui, "menu", "menu: upright 400, normal height");
    paragraph(ui, "message-box", "message-box: upright 400");
    paragraph(ui, "small-caption", "small-caption: upright 400");
    paragraph(ui, "status-bar", "status-bar: upright 400");
    paragraph(ui, "family", "A family named Menu, 20px");
}
