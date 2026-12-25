//! A folder tab with concave feet that joins the border of its panel, drawn
//! by one open shape (css-borders-4 §border-shape-prop).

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
    ui.close(ui.open(.{ .classes = classes(&.{ "tab", "back" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{"panel"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tab", "front" }) }));
}
