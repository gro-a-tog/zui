//! Type and universal selectors with namespace prefixes, under a sheet
//! that declares a default namespace.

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
    inline for (.{ "a", "b", "c", "d", "e", "f", "g" }) |name| {
        ui.close(ui.open(.{ .tag = .named("div"), .classes = classes(&.{ "box", name }) }));
    }
}
