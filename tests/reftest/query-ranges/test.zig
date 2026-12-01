//! Swatches, each colored by one media query, drawn in a portrait window
//! and in two landscape ones: ranges with one end and two, the prefixes
//! the range syntax replaces, `not`, a list, orientation, aspect ratio,
//! lengths in `em` and `vw`, and a feature zui does not know.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const swatches = [_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n" };

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (swatches) |name| ui.close(ui.open(.{ .classes = classes(&.{ "s", name }) }));
}
