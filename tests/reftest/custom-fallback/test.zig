//! Values that the program gives at run time meet `var()` as a sheet's do:
//! one that reads the sheet's custom property, one that takes the fallback
//! of a property no one sets, two in a cycle, which makes both
//! guaranteed-invalid so that a `var()` of one takes its own fallback, and
//! one that is no declaration, which leaves the sheet's value. WebKit drops
//! the last from the `style` attribute as it parses it.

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
    ui.setCustom(page, "--x", "var(--y)");
    ui.setCustom(page, "--z", "var(--missing, #a855f7)");
    ui.setCustom(page, "--p", "var(--q)");
    ui.setCustom(page, "--q", "var(--p)");
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "x" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "z" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "p" }) }));
    const bad = ui.open(.{ .classes = classes(&.{ "tile", "bad" }) });
    ui.setCustom(bad, "--w", "#ff0000 )");
    ui.close(bad);
}
