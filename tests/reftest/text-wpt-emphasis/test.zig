//! `text-emphasis` puts a mark over or under each character but a space or a
//! punctuation mark, and each line makes room for its marks
//! (css-text-decor-4 §3).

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
    paragraph(ui, classes(&.{ "line", "circle" }), "Marks, and none over a comma");
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "tint" }) }, .{});
        defer ui.closeParagraph(p);
        ui.write("One word ", .{});
        {
            const span = ui.open(.{ .classes = classes(&.{"none"}) });
            defer ui.close(span);
            ui.write("without", .{});
        }
        ui.write(" any", .{});
    }
    paragraph(ui, classes(&.{ "line", "under" }), "Marks under the line");
    paragraph(ui, classes(&.{ "line", "narrow", "circle" }), "Each line of the text makes room");
}
