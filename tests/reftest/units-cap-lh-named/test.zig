//! `cap` and `lh` of a family by its name, which a sheet's `@font-face`
//! offers, beside the same units of Inter.

const zui = @import("zui");

pub const files: []const zui.text.File = &.{.{ .name = "Roboto-Subset.ttf", .bytes = @embedFile("Roboto-Subset.ttf") }};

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
    ui.close(ui.open(.{ .classes = classes(&.{ "roboto", "cap" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "inter", "cap" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "roboto", "lh" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "inter", "lh" }) }));
}
