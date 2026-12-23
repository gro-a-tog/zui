//! `text-emphasis` puts a mark over or under each character but a space or a
//! punctuation mark, and each line makes room for its marks (css-text-decor-4 §3). The
//! letters are as wide left of their middle as right of it, since WebKitGTK centers a
//! mark over the ink of a glyph and zui over its advance, as ruby is centered.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime class: []const zui.Tape.Class, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = class }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, classes(&.{ "line", "circle" }), "HOHOH, OH.");
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "tint" }) }, .{});
        defer ui.closeParagraph(p);
        ui.write("ono ", .{});
        {
            const span = ui.open(.{ .classes = classes(&.{"none"}) });
            defer ui.close(span);
            ui.write("non", .{});
        }
        ui.write(" onno", .{});
    }
    paragraph(ui, classes(&.{ "line", "under" }), "onno HOH");
    paragraph(ui, classes(&.{ "line", "narrow", "circle" }), "HOHO onono HOH");
}
