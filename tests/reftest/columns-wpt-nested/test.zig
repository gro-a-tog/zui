//! Columns inside columns: each inner container balances its own in the column it
//! stands in, and draws its own rules (css-multicol-1 §7.1 and §8.2).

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
        const box_1 = ui.open(.{ .classes = classes(&.{"outer"}) });
        defer ui.close(box_1);
        ui.close(ui.open(.{ .classes = classes(&.{"top"}) }));
        {
            const text_2 = ui.openParagraph(.{ .classes = classes(&.{"inner"}) }, .{});
            defer ui.closeParagraph(text_2);
            ui.write("A column ends where its height does, and the next line starts again at the top of the column afte", .{});
        }
        {
            const box_3 = ui.open(.{ .classes = classes(&.{ "inner", "next" }) });
            defer ui.close(box_3);
            ui.close(ui.open(.{ .classes = classes(&.{"top"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"top"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"top"}) }));
        }
        {
            const text_4 = ui.openParagraph(.{ .classes = classes(&.{"inner"}) }, .{});
            defer ui.closeParagraph(text_4);
            ui.write("A column ends where its height does, and the next line starts again at the top of the column afte", .{});
        }
    }
}
