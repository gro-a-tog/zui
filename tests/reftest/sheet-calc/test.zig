//! A length and a percentage in one `calc()` from a sheet read at run
//! time, which layout resolves against the box it finds: widths in a
//! column, one in `em` of the element's font size, a sum divided, widths
//! along a row and heights across it, and a width in a block.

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
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ "half", "em", "more", "third" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "bar", name }) }));
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        for (0..2) |i| ui.close(ui.open(.{ .id = .index(i), .classes = classes(&.{"cell"}) }));
    }
    const block = ui.open(.{ .classes = classes(&.{"block"}) });
    defer ui.close(block);
    ui.close(ui.open(.{ .classes = classes(&.{"inside"}) }));
}
