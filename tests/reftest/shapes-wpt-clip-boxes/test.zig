//! Each box that `clip-path` names, alone and with a shape measured in it
//! (css-masking-1 §the-clip-path).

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
    inline for (.{ "border", "padding", "content", "margin", "stroke", "fill", "oval", "first", "inset", "half" }) |name| {
        const box = ui.open(.{ .classes = classes(&.{ "box", name }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"child"}) }));
    }
}
