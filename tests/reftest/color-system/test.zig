//! The system colors of css-color-4 under the light and the dark scheme,
//! each in a square framed by the color of the text that goes on it.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const swatches = [_][]const u8{ "canvas", "field", "button", "edge", "highlight", "selected", "mark", "link", "active", "mixed" };

/// Made once, so that the page declares its elements in loops that run
/// rather than ones the compiler unrolls.
const row_classes = [_][]const zui.Tape.Class{
    classes(&.{ "row", "light" }),
    classes(&.{ "row", "dark" }),
};

const cell_classes = list: {
    var lists: [swatches.len][]const zui.Tape.Class = undefined;
    for (swatches, &lists) |name, *names| names.* = classes(&.{ "swatch", name });
    break :list lists;
};

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    for (row_classes) |names| {
        const row = ui.open(.{ .classes = names });
        defer ui.close(row);
        for (cell_classes) |cell| ui.close(ui.open(.{ .classes = cell }));
    }
}
