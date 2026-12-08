//! Weights from a sheet read at run time: Inter, a variable font, at each
//! weight from 100 to 900, and Roboto, of a regular and a bold face, at
//! weights between them, which take the face that css-fonts-4 §5.2 picks,
//! and `bolder` and `lighter` of the weight a parent hands down.

const zui = @import("zui");

pub const files: []const zui.text.File = &.{
    .{ .name = "Roboto-Subset.ttf", .bytes = @embedFile("Roboto-Subset.ttf") },
    .{ .name = "Roboto-Bold-Subset.ttf", .bytes = @embedFile("Roboto-Bold-Subset.ttf") },
};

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
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    {
        const inter = ui.open(.{ .classes = classes(&.{ "column", "inter" }) });
        defer ui.close(inter);
        inline for (.{ "100", "200", "300", "400", "500", "600", "700", "800", "900" }) |weight| {
            paragraph(ui, "w" ++ weight, "Inter weight " ++ weight);
        }
    }
    const roboto = ui.open(.{ .classes = classes(&.{ "column", "roboto" }) });
    defer ui.close(roboto);
    inline for (.{ "300", "400", "500", "600", "700", "900" }) |weight| {
        paragraph(ui, "w" ++ weight, "Roboto " ++ weight);
    }
    {
        const regular = ui.open(.{ .classes = classes(&.{"w400"}) });
        defer ui.close(regular);
        paragraph(ui, "bolder", "Bolder of 400");
    }
    const bold = ui.open(.{ .classes = classes(&.{"w700"}) });
    defer ui.close(bold);
    paragraph(ui, "lighter", "Lighter of 700");
}
