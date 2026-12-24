//! `text-decoration-inset` moves the ends of the lines across a text, so that the
//! lines of two boxes side by side do not touch (css-text-decor-4 §2.9.1).

const zui = @import("zui");

pub const known_difference = "WebKitGTK reads no text-decoration-inset and draws each line whole";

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
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
        defer ui.closeParagraph(p);
        {
            const span = ui.open(.{ .classes = classes(&.{"under"}) });
            defer ui.close(span);
            ui.write("one", .{});
        }
        {
            const span = ui.open(.{ .classes = classes(&.{"under"}) });
            defer ui.close(span);
            ui.write("two", .{});
        }
        {
            const span = ui.open(.{ .classes = classes(&.{"under"}) });
            defer ui.close(span);
            ui.write("three", .{});
        }
    }
    paragraph(ui, classes(&.{ "line", "short" }), "Six pixels at the start and twelve");
}
