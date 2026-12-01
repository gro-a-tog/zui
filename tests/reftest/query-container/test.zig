//! Two query containers whose widths follow the window, whose items lay
//! their dots out in a row past one width of the container and make them
//! larger past another.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn item(ui: *zui.Ui) void {
    const node = ui.open(.{ .classes = classes(&.{"item"}) });
    defer ui.close(node);
    ui.close(ui.open(.{ .classes = classes(&.{"dot"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"dot"}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const shelf = ui.open(.{ .classes = classes(&.{"shelf"}) });
        defer ui.close(shelf);
        item(ui);
        item(ui);
    }
    const aside = ui.open(.{ .classes = classes(&.{"aside"}) });
    defer ui.close(aside);
    item(ui);
}
