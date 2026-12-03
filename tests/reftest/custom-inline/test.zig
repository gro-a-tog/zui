//! Custom properties that the program gives its elements at run time with
//! `Ui.setCustom` and `Ui.printCustom`, as an inline style attribute gives
//! them: one that wins over the sheet's normal declaration and is
//! inherited, one that loses to the sheet's important declaration, a width
//! printed at run time, and a value that reads the sheet's custom property
//! with `var()`.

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
        const a = ui.open(.{ .classes = classes(&.{"a"}) });
        defer ui.close(a);
        ui.setCustom(a, "--c", "#22c55e");
        ui.close(ui.open(.{ .classes = classes(&.{"inner"}) }));
    }
    const b = ui.open(.{ .classes = classes(&.{"b"}) });
    ui.setCustom(b, "--c", "#22c55e");
    ui.close(b);
    const w = ui.open(.{ .classes = classes(&.{"w"}) });
    ui.printCustom(w, "--w", "{d}px", .{240});
    ui.close(w);
    const v = ui.open(.{ .classes = classes(&.{"v"}) });
    ui.setCustom(v, "--k", "var(--base)");
    ui.close(v);
}
