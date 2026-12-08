//! Each value of `text-transform` from a sheet read at run time: capitals
//! with ß, lowercase with a final sigma, capitalized words, the dotted and
//! dotless i of Turkish in an element whose `lang` says so, and none over
//! an inherited transform. Full width has its own page.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime class: []const u8, attributes: []const zui.style.Attribute, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{class}), .attributes = attributes }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

const turkish: []const zui.style.Attribute = &.{.{ .name = .named("lang"), .value = "tr" }};

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, "upper", &.{}, "Stra\u{df}e and Fu\u{df} in capitals");
    paragraph(ui, "lower", &.{}, "LOWER CASE \u{39f}\u{394}\u{39f}\u{3a3} \u{3a3}\u{39f}\u{3a6}\u{39f}\u{3a3}");
    paragraph(ui, "capital", &.{}, "capitalize world-wide words, don't they?");
    paragraph(ui, "upper", turkish, "istanbul \u{131}i in Turkish");
    paragraph(ui, "lower", turkish, "\u{130}STANBUL I IN TURKISH");
    const upper = ui.open(.{ .classes = classes(&.{"upper"}) });
    defer ui.close(upper);
    paragraph(ui, "none", &.{}, "None stands over an inherited Transform");
}
