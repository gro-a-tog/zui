//! Percent heights from a sheet read at run time, inside containing blocks
//! whose heights are definite though no element declares a length for
//! them: a percent of a fixed height, a flex item that stretches across a
//! row of fixed height, and one that grows down a column (CSS 2.2 §10.5,
//! css-sizing-3 §2.1, css-flexbox-1 §9.8). Each inner box takes its
//! percent of the box around it.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn nest(ui: *zui.Ui, comptime outer: []const u8, comptime inner: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{outer}) });
    defer ui.close(box);
    ui.close(ui.open(.{ .classes = classes(&.{inner}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    {
        const sized = ui.open(.{ .classes = classes(&.{"sized"}) });
        defer ui.close(sized);
        nest(ui, "half", "quarter");
    }
    nest(ui, "stretched", "third");
    {
        const column = ui.open(.{ .classes = classes(&.{"column"}) });
        defer ui.close(column);
        ui.close(ui.open(.{ .classes = classes(&.{"bar"}) }));
        nest(ui, "grown", "half-of-grown");
    }
}
