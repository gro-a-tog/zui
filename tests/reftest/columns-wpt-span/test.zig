//! A heading that spans the columns cuts them into the rows above and under it,
//! from inside a box too, and its margins stay (css-multicol-1 §6).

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
        ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{ "box", "low" }) }));
        {
            const text_2 = ui.openParagraph(.{ .classes = classes(&.{"span"}) }, .{});
            defer ui.closeParagraph(text_2);
            ui.write("A heading over both", .{});
        }
        {
            const text_3 = ui.openParagraph(.{}, .{});
            defer ui.closeParagraph(text_3);
            ui.write("A column ends where its height does, and the next line starts again at the top of the column after it, so that a long text stays easy to read in a wide window.", .{});
        }
        {
            const box_4 = ui.open(.{ .classes = classes(&.{"inner"}) });
            defer ui.close(box_4);
            ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"span"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{ "box", "low" }) }));
            ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
        }
    }
}
