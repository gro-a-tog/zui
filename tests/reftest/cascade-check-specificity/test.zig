//! The examples of Selectors 4 §specificity-rules that a page can show,
//! from a sheet read at run time: `:is()` counts its most specific
//! argument whatever matched, `:where()` counts nothing, `:nth-child(of)`
//! counts its argument and a pseudo-class, and `:not()` its most specific
//! argument, each against a rule it beats or loses to.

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
    const page = ui.open(.{ .tag = .named("div"), .classes = classes(&.{"page"}) });
    defer ui.close(page);
    const row = ui.open(.{ .tag = .named("div"), .classes = classes(&.{"row"}) });
    defer ui.close(row);
    ui.close(ui.open(.{ .tag = .named("em"), .classes = classes(&.{ "t", "a", "b", "c", "qux" }) }));
    ui.close(ui.open(.{ .tag = .named("li"), .classes = classes(&.{ "t", "item" }) }));
    ui.close(ui.open(.{ .tag = .named("li"), .classes = classes(&.{ "t", "item" }) }));
    ui.close(ui.open(.{ .tag = .named("p"), .classes = classes(&.{ "t", "r", "a", "b", "c", "d" }) }));
}
