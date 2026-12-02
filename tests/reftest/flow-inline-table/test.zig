//! An `inline-table` from a sheet read at run time: a table of two rows
//! that is an atomic inline in a paragraph, on the baseline of its first
//! row (css-display-3 §2.1, CSS 2.2 §17.5.1 and §10.8.1), with text on
//! both sides of it.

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
    const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write("A table ", .{});
    {
        const table = ui.open(.{ .classes = classes(&.{"tbl"}) });
        defer ui.close(table);
        inline for (.{ .{ "one", "1" }, .{ "two", "22" } }) |row_words| {
            const row = ui.open(.{ .classes = classes(&.{"row"}) });
            defer ui.close(row);
            inline for (row_words) |word| {
                const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
                defer ui.close(cell);
                ui.write(word, .{});
            }
        }
    }
    ui.write(" in the line, and the text goes on after it.", .{});
}
