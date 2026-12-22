//! Gradients from a sheet read at run time with what css-images-3 and -4
//! add to a line's stops: corners, hard stops, transition hints, `calc()`
//! stops, and the repeating forms of all three kinds.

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
    inline for (.{ "corner-tr", "corner-bl", "hint", "hints", "calc", "radial-hint", "repeat-line", "repeat-radial", "repeat-conic" }) |name| {
        ui.close(ui.open(.{ .classes = classes(&.{ "tile", name }) }));
    }
}
