//! Tab gives the first of two fields the focus, and rules read its
//! `:focus`, its `:focus-visible`, and the `:focus-within` of its row and
//! of the form around them.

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
    const form = ui.open(.{ .classes = classes(&.{"form"}) });
    defer ui.close(form);
    for (0..2) |_| {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        ui.close(ui.open(.{ .classes = classes(&.{"field"}), .focusable = true }));
        ui.close(ui.open(.{ .classes = classes(&.{"hint"}) }));
    }
}
