//! A flexbox breaks between its lines and a grid between its rows
//! (css-flexbox-1 §10 and css-grid-2 §12).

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
            const box_2 = ui.open(.{ .classes = classes(&.{"flex"}) });
            defer ui.close(box_2);
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
        }
    }
    {
        const box_3 = ui.open(.{ .classes = classes(&.{"columns"}) });
        defer ui.close(box_3);
        {
            const box_4 = ui.open(.{ .classes = classes(&.{"grid"}) });
            defer ui.close(box_4);
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
        }
    }
}
