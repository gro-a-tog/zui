//! Forced breaks, boxes that no column breaks, and the margins that a column
//! drops at its start (css-break-3 §3.1, §3.2 and §5.2).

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
        ui.close(ui.open(.{ .classes = classes(&.{ "box", "new" }) }));
        ui.close(ui.open(.{ .classes = classes(&.{ "box", "last" }) }));
        ui.close(ui.open(.{ .classes = classes(&.{ "box", "after" }) }));
    }
    {
        const box_2 = ui.open(.{ .classes = classes(&.{"columns"}) });
        defer ui.close(box_2);
        ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"kept"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"tied"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"tall"}) }));
    }
}
