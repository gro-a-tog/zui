//! A web address under `word-break: break-all`, after words in a block's
//! text, in a paragraph's run and in an inline box, and alone in a narrow
//! block and inline box. A line breaks between any two letters, and a break
//! after a solidus ranks with them, since css-text-3 §5.1 expects no ranking
//! under break-all.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const words = "Could you look at it? ";
const address = "https://example.org/patches/412";

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        {
            const text = ui.open(.{ .classes = classes(&.{"box"}) });
            defer ui.close(text);
            ui.write(words ++ address, .{});
        }
        {
            const p = ui.openParagraph(.{ .classes = classes(&.{"box"}) }, .{});
            defer ui.closeParagraph(p);
            ui.write(words ++ address, .{});
        }
        {
            const p = ui.openParagraph(.{ .classes = classes(&.{"box"}) }, .{});
            defer ui.closeParagraph(p);
            ui.write(words, .{});
            const link = ui.open(.{ .classes = classes(&.{"link"}) });
            defer ui.close(link);
            ui.write(address, .{});
        }
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    {
        const text = ui.open(.{ .classes = classes(&.{ "box", "narrow" }) });
        defer ui.close(text);
        ui.write(address, .{});
    }
    const p = ui.openParagraph(.{ .classes = classes(&.{ "box", "narrow" }) }, .{});
    defer ui.closeParagraph(p);
    const link = ui.open(.{ .classes = classes(&.{"link"}) });
    defer ui.close(link);
    ui.write(address, .{});
}
