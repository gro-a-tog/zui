//! Lengths in container query units: inline-size containers half the page
//! wide, a size container of a fixed height, and units with no container,
//! which take the window's size.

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
        const shelf = ui.open(.{ .classes = classes(&.{"shelf"}) });
        defer ui.close(shelf);
        ui.close(ui.open(.{ .classes = classes(&.{"bar"}) }));
        const chip = ui.open(.{ .classes = classes(&.{"chip"}) });
        defer ui.close(chip);
        ui.close(ui.open(.{ .classes = classes(&.{"pip"}) }));
    }
    {
        const box = ui.open(.{ .classes = classes(&.{"box"}) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"tall"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"wide"}) }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{"free"}) }));
}
