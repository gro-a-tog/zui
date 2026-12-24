//! A box with a border, a radius, padding and a gradient breaks like one long
//! box that is cut, and so does the box inside it (css-break-3 §5.4).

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
            const box_2 = ui.open(.{ .classes = classes(&.{"box"}) });
            defer ui.close(box_2);
            ui.close(ui.open(.{ .classes = classes(&.{"in"}) }));
        }
    }
    {
        const box_3 = ui.open(.{ .classes = classes(&.{"columns"}) });
        defer ui.close(box_3);
        {
            const box_4 = ui.open(.{ .classes = classes(&.{"plain"}) });
            defer ui.close(box_4);
            ui.close(ui.open(.{ .classes = classes(&.{"in"}) }));
        }
    }
}
