//! The blend modes of compositing-1 that mix the channels of a color, and
//! `plus-lighter`, of an element and of a background layer.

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
    {
        const over = ui.open(.{ .classes = classes(&.{"over"}) });
        defer ui.close(over);
        inline for (.{ "hue", "saturation", "color", "luminosity", "lighter" }) |name| {
            ui.close(ui.open(.{ .classes = classes(&.{ "tile", name }) }));
        }
    }
    inline for (.{ "layer-hue", "layer-saturation", "layer-color", "layer-luminosity" }) |name| {
        ui.close(ui.open(.{ .classes = classes(&.{ "layer", name }) }));
    }
}
