//! `text-autospace` opens room between an ideograph and a letter or a digit,
//! across an inline box too, and none at the end of a line (css-text-4 §8.4).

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

fn paragraph(ui: *zui.Ui, comptime class: []const zui.Tape.Class, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = class }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, classes(&.{"line"}), "国家ABC国家123国");
    paragraph(ui, classes(&.{ "line", "letters" }), "国家ABC国家123国");
    paragraph(ui, classes(&.{ "line", "off" }), "国家ABC国家123国");
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("国A国", .{});
        {
            const span = ui.open(.{ .classes = classes(&.{"tint"}) });
            defer ui.close(span);
            ui.write("国Bcd国", .{});
        }
        ui.write("国12国", .{});
    }
    paragraph(ui, classes(&.{ "line", "narrow" }), "国家国家国家ABC国家");
}
