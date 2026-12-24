//! The selectors and fonts that `@supports` asks for, nested rules, a
//! length and a percentage in one `calc()`, and the sizes that a font's
//! keywords and its `x` give, from a sheet read at run time.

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
    inline for (.{ "reads", "unread", "format", "nested", "listed", "commented", "placed", "large", "small", "lower" }) |name| {
        const tile = ui.open(.{ .classes = classes(&.{ "tile", name }) });
        defer ui.close(tile);
    }
}
