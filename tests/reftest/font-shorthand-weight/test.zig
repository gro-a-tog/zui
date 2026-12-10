//! The weights the `font` shorthand asks for, from a sheet read at run
//! time, against a family of three faces fixed at 300, 400 and 700: a
//! weight takes a face by the searches of css-fonts-4 §5.2, which turn at
//! 400 and at 500, so that 399 takes the light face, 400 to 500 the
//! regular one and 501 the bold one.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime class: []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{class}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, "w399", "399 takes the light face");
    paragraph(ui, "w400", "400 takes the regular face");
    paragraph(ui, "w401", "401 takes the regular face");
    paragraph(ui, "w499", "499 takes the regular face");
    paragraph(ui, "w500", "500 takes the regular face");
    paragraph(ui, "w501", "501 takes the bold face");
    paragraph(ui, "w600", "600 takes the bold face");
}
