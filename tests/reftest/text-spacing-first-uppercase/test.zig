//! A first line in letter spacing and capitals, from a sheet read at run
//! time: it breaks where the spaced capitals reach the paragraph's width,
//! and the lines after it keep the paragraph's case and spacing.

const zui = @import("zui");

pub const known_difference = "WebKitGTK 2.54 spaces a first line but leaves its case, though css-pseudo-4 §2.3.2 lets a first line take text-transform, so its first line is lowercase and holds more words (.audit/probes/text-spacing/README.md)";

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
    const p = ui.openParagraph(.{ .classes = classes(&.{"lead"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write("The first line of this paragraph is set in spaced capitals, and the lines after it are not.", .{});
}
