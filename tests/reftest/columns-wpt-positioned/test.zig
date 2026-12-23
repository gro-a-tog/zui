//! A box out of flow breaks across the columns that its containing block is in,
//! and one that is relative moves with what it holds (css-break-3 §4.4).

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
        ui.close(ui.open(.{ .classes = classes(&.{"top"}) }));
        {
            const box_2 = ui.open(.{ .classes = classes(&.{"around"}) });
            defer ui.close(box_2);
            ui.close(ui.open(.{ .classes = classes(&.{"out"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"end"}) }));
        }
    }
    {
        const box_3 = ui.open(.{ .classes = classes(&.{"columns"}) });
        defer ui.close(box_3);
        ui.close(ui.open(.{ .classes = classes(&.{"top"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"moved"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"top"}) }));
    }
}
