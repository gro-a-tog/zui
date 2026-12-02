//! `mask-image` from a sheet read at run time: a linear fade over a box and
//! its child, a radial spot, and a mask sized to half the box, placed at
//! its right and not repeated, so the left half shows nothing.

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
        const faded = ui.open(.{ .classes = classes(&.{ "box", "faded" }) });
        defer ui.close(faded);
        ui.close(ui.open(.{ .classes = classes(&.{"inner"}) }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "spot" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "half" }) }));
}
