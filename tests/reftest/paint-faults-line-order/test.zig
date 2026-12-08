//! Thick lines in colors other than the text's where they cross the
//! glyphs: an underline raised into the descents with no skip of their
//! ink and a thick overline lie under the glyphs, a line through lies over
//! them, and all three at once keep that order.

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
    line(ui, classes(&.{ "big", "under" }), "gyp jog");
    line(ui, classes(&.{ "big", "over" }), "ÅÉÎ HILT");
    line(ui, classes(&.{ "big", "through" }), "Struck");
    line(ui, classes(&.{"all"}), "Ally gap");
}

fn line(ui: *zui.Ui, names: []const zui.Tape.Class, bytes: []const u8) void {
    const box = ui.open(.{ .classes = names });
    defer ui.close(box);
    ui.write(bytes, .{});
}
