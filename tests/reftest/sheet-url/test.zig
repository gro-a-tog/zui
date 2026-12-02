//! Background pictures that a sheet read at run time names with `url()`,
//! as a `data:` URL that the window's store decodes: a picture once in the
//! middle of its box, tiled from the corner, at twice its size, and over a
//! gradient as a second layer. The body names no picture.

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
    inline for (.{ "middle", "tiled", "twice", "over" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "tile", name }) }));
}
