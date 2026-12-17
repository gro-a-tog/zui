//! The min-content width of a block's text, a paragraph's run and an inline
//! box that hold a web address under `overflow-wrap: anywhere`, which counts
//! a break between any two letters (css-text-3 §5.5), so that the breaks
//! after its slashes, which rank lower, change nothing. Each box stands in
//! a cell of a fixed width, which holds the background, since zui rounds a
//! paragraph's width up to a whole pixel where WebKit keeps a fraction,
//! which moves the boxes beside it whether or not the text holds a slash,
//! as `.audit/probes/url-break/README.md` says. The rows show the width.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const words = "Look: ";
const address = "https://a.io/x/y";

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    {
        const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
        defer ui.close(cell);
        const text = ui.open(.{ .classes = classes(&.{"box"}) });
        defer ui.close(text);
        ui.write(words ++ address, .{});
    }
    {
        const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
        defer ui.close(cell);
        const p = ui.openParagraph(.{ .classes = classes(&.{"box"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write(words ++ address, .{});
    }
    const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
    defer ui.close(cell);
    const p = ui.openParagraph(.{ .classes = classes(&.{"box"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
    const link = ui.open(.{ .classes = classes(&.{"link"}) });
    defer ui.close(link);
    ui.write(address, .{});
}
