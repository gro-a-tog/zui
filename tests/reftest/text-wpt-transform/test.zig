//! `text-transform` capitalizes the first letter of a word across the boxes in it,
//! drops the accents of Greek capitals, keeps the dot of a capital İ in lowercase,
//! and shows a small kana in its full-size form (css-text-3 §2.1).

const zui = @import("zui");

pub const system_fonts = true;

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn in(comptime language: []const u8) []const zui.style.Attribute {
    return comptime &.{.{ .name = .named("lang"), .value = language }};
}

fn paragraph(ui: *zui.Ui, comptime class: []const zui.Tape.Class, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = class }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "cap" }) }, .{});
        defer ui.closeParagraph(p);
        ui.write("the qu", .{});
        {
            const span = ui.open(.{ .classes = classes(&.{"bold"}) });
            defer ui.close(span);
            ui.write("ick", .{});
        }
        ui.write(" brown “fox” and 3rd", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "upper" }), .attributes = in("el") }, .{});
        defer ui.closeParagraph(p);
        ui.write("Άθλος και ρολόι", .{});
    }
    paragraph(ui, classes(&.{ "line", "lower" }), "İSTANBUL ve İzmir");
    paragraph(ui, classes(&.{ "line", "kana" }), "ぁァゃャっッ");
}
