//! A selection of three paragraphs with a link, struck text and a picture, whose
//! `::selection` rules give a background, both colors, and a translucent
//! background under an opacity.

const zui = @import("zui");

const picture: zui.image.Source = .{ .bytes = @embedFile("picture.png") };

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, classes(&.{ "para", "plain" }));
    paragraph(ui, classes(&.{ "para", "colored" }));
    paragraph(ui, classes(&.{ "para", "faint" }));
}

fn paragraph(ui: *zui.Ui, names: []const zui.Tape.Class) void {
    const p = ui.openParagraph(.{ .classes = names }, .{});
    defer ui.closeParagraph(p);
    ui.write("Read the ", .{});
    span(ui, classes(&.{"link"}), "linked words");
    ui.write(", the ", .{});
    span(ui, classes(&.{"struck"}), "struck ones");
    ui.write(" and ", .{});
    _ = ui.image(picture, .{ .display = .inline_block, .classes = classes(&.{"picture"}) }, .{});
    ui.write(" a picture beside them.", .{});
}

fn span(ui: *zui.Ui, names: []const zui.Tape.Class, bytes: []const u8) void {
    const opened = ui.open(.{ .classes = names });
    defer ui.close(opened);
    ui.write(bytes, .{});
}
