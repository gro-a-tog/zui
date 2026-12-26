//! Lines around what an image paints of a float: a picture and gradients, by a
//! threshold and with a margin (css-shapes-1 §shapes-from-image).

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
    inline for (.{ "picture", "clear", "grown", "padded", "linear", "faded", "radial", "none" }) |name| {
        const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
        defer ui.close(cell);
        ui.close(ui.open(.{ .classes = classes(&.{ "float", name }) }));
        const words = ui.openParagraph(.{ .classes = classes(&.{"words"}) }, .{});
        defer ui.closeParagraph(words);
        for (0..90) |_| ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
    }
}
