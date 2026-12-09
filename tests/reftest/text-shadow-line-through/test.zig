//! A line through that casts the shadows of its text, as css-text-decor-3
//! §4 shadows a text and all its decorations: one shadow past the end of
//! the text, and one that crosses its glyphs, where the specification
//! paints the shadow of the line under the glyphs.

const zui = @import("zui");

pub const known_difference =
    \\WebKitGTK paints no shadow of a line through, though css-text-decor-3
    \\section 4 shadows every decoration of a text, and it paints the shadow
    \\of a line through over the glyphs, where the specification paints
    \\every shadow under the text and its lines. zui follows the
    \\specification, so the green copy past the text carries its line and
    \\the second box's shadow of the line lies under its glyphs.
;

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
    line(ui, "past", "IHI");
    line(ui, "across", "HIM");
}

fn line(ui: *zui.Ui, comptime class: []const u8, bytes: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{class}) });
    defer ui.close(box);
    ui.write(bytes, .{});
}
