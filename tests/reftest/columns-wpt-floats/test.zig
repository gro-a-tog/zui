//! Floats that the lines of a paragraph go around in the column where each
//! stands, and a float that breaks across two columns (css-break-3 §4.4).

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
    {
        const box_1 = ui.open(.{ .classes = classes(&.{"columns"}) });
        defer ui.close(box_1);
        {
            const text_2 = ui.openParagraph(.{}, .{});
            defer ui.closeParagraph(text_2);
            ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
            ui.write("A column ends where its height does, and the next line starts again at the top of the column after it, so that a long text stays easy to read in a wide window.", .{});
        }
        {
            const text_3 = ui.openParagraph(.{}, .{});
            defer ui.closeParagraph(text_3);
            ui.close(ui.open(.{ .classes = classes(&.{"end"}) }));
            ui.write("A column ends where its height does, and the next line starts again at the top of the column after it, so that a long text stays easy to read in a wide window.", .{});
        }
    }
    {
        const box_4 = ui.open(.{ .classes = classes(&.{"columns"}) });
        defer ui.close(box_4);
        ui.close(ui.open(.{ .classes = classes(&.{"long"}) }));
        {
            const text_5 = ui.openParagraph(.{}, .{});
            defer ui.closeParagraph(text_5);
            ui.write("A column ends where its height does, and the next line starts again at the top of the column after it, so that a long text stays easy to read in a wide window.", .{});
        }
    }
}
