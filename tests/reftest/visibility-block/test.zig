//! A hidden block keeps its place between its siblings and paints nothing,
//! neither its background nor its border nor its shadow, from a sheet read
//! at run time (css-display-3 §4).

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
    inline for (.{ false, true, false, true, false }) |is_hidden| {
        ui.close(ui.open(.{ .classes = if (is_hidden) classes(&.{ "box", "hidden" }) else classes(&.{"box"}) }));
    }
}
