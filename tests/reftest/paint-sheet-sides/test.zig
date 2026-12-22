//! A color for each side of a border from a sheet read at run time. On each
//! corner's diagonal WebKit gives a pixel to the left side over the top and
//! the bottom, and to those over the right. WebKit blends a rounded corner,
//! which zui does not.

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
