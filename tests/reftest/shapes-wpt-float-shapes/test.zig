//! Lines around the shape of a float: each basic shape, a box with its corners,
//! and a margin (css-shapes-1 §shape-outside-property, §shape-margin-property).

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
    inline for (.{ "circle", "ellipse", "inset", "polygon", "grown", "box", "margin", "share" }) |name| {
        const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
        defer ui.close(cell);
        ui.close(ui.open(.{ .classes = classes(&.{ "float", name }) }));
        const words = ui.openParagraph(.{ .classes = classes(&.{"words"}) }, .{});
        defer ui.closeParagraph(words);
        for (0..90) |_| ui.close(ui.open(.{ .classes = classes(&.{"item"}) }));
    }
}
