//! `white-space: break-spaces` keeps the spaces at the end of a line in the line
//! and breaks after each, and `pre-wrap` hangs them (css-text-3 §4.1.3). A tab goes
//! to the next stop of its block (§4.2).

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
    paragraph(ui, classes(&.{ "line", "break" }), "Spaces          that take room");
    paragraph(ui, classes(&.{ "line", "hang", "right" }), "Spaces          that hang at the end");
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "break", "right" }) }, .{});
        defer ui.closeParagraph(p);
        ui.write("One", .{});
        {
            const span = ui.open(.{ .classes = classes(&.{"look"}) });
            defer ui.close(span);
            ui.write("   ", .{});
        }
        ui.write("two   ", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "tab" }) }, .{});
        defer ui.closeParagraph(p);
        ui.write("a\tb", .{});
        {
            const span = ui.open(.{ .classes = classes(&.{"look"}) });
            defer ui.close(span);
            ui.write("c\td", .{});
        }
    }
}
