//! Each function of css-shapes-1 that cuts a box (css-masking-1
//! §the-clip-path).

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
    inline for (.{ "inset", "rect", "xywh", "far", "oval", "star", "solid", "path", "ring", "shape", "steps", "turned" }) |name| {
        ui.close(ui.open(.{ .classes = classes(&.{ "box", name }) }));
    }
}
