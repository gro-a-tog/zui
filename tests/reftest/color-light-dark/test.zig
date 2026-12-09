//! `light-dark()` and the relative colors of css-color-5 under
//! `color-scheme: light dark` in a window that prefers light: the first row
//! takes the light colors, as does the row that offers light alone, and the
//! row that offers dark alone takes the dark ones. A relative color reads
//! the color `light-dark()` picks, and `currentcolor` the picked text color.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const swatches = [_][]const u8{ "pick", "text", "relative", "mix", "nested" };

/// The classes of each row and of each cell in it, made once, so that the
/// page declares its elements in loops that run rather than ones the
/// compiler unrolls.
const row_classes = [_][]const zui.Tape.Class{
    classes(&.{"row"}),
    classes(&.{ "row", "only-light" }),
    classes(&.{ "row", "only-dark" }),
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
