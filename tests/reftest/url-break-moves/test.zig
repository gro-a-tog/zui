//! A web address that fits a line of its own but not the end of the line
//! before it, in a block's text, in a paragraph's run and in an inline box,
//! under each wrapping that leaves the break after a solidus ranked:
//! `overflow-wrap` normal, `anywhere` and `break-word`, and `word-break:
//! break-word`. The address moves to the next line whole, since the break
//! after "https://" ranks below the space before it (css-text-3 §5.1).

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
    inline for (.{ "", "anywhere", "break-word", "word-break" }) |wrapping| {
        const names: []const []const u8 = if (wrapping.len == 0) &.{"box"} else &.{ "box", wrapping };
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        {
            const text = ui.open(.{ .classes = classes(names) });
            defer ui.close(text);
            ui.write(words ++ address, .{});
        }
        {
            const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
            defer ui.closeParagraph(p);
            ui.write(words ++ address, .{});
        }
        {
            const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
            defer ui.closeParagraph(p);
            ui.write(words, .{});
            const link = ui.open(.{ .classes = classes(&.{"link"}) });
            defer ui.close(link);
            ui.write(address, .{});
        }
    }
}
