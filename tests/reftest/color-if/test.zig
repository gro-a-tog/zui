//! `if()` of css-values-5 in a sheet read at run time: a `style()` test
//! reads the element's own `--density`, which the second row changes, a
//! `media()` test the window, which is wider than 300 pixels at one size
//! and narrower at the other, and a `supports()` test what zui reads. A
//! custom property holds an `if()` too, and an `if()` with no branch that
//! holds leaves its property unset, which drops the background.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const cells = [_][]const u8{ "box", "label", "custom", "none" };

/// The classes of each row and of each cell in it, made once, so that the
/// page declares its elements in loops that run rather than ones the
/// compiler unrolls.
const row_classes = [_][]const zui.Tape.Class{
    classes(&.{"row"}),
    classes(&.{ "row", "roomy" }),
};

const cell_classes = list: {
    var lists: [cells.len][]const zui.Tape.Class = undefined;
    for (cells, &lists) |name, *names| names.* = classes(&.{name});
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
