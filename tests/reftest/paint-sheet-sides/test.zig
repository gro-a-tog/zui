//! A color for each side of a border from a sheet read at run time: four
//! colors, three, one side's own color over the border's, four widths and
//! four colors, and two colors on sides of two widths. On each corner's
//! diagonal WebKit gives a pixel to the left side over the top and the
//! bottom, and to those over the right. A rounded corner it blends, which
//! zui does not, as `.audit/probes/paint-finish/README.md` says.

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
    inline for (.{ "four", "three", "one", "uneven", "wide" }) |name| {
        ui.close(ui.open(.{ .classes = classes(&.{ "box", name }) }));
    }
}
