//! The spaces at the end of a line under `white-space: pre-wrap` hang
//! (css-text-4 §4.3.2), in paragraphs whose font the `font` shorthand
//! sets, from a sheet read at run time: they take no part in fitting the
//! line or in justifying it, though the inline box they are in ends right
//! after them, so "cc" touches the right edge of both paragraphs.

const zui = @import("zui");

pub const known_difference = "WebKitGTK 2.54 counts the hanging spaces of the first paragraph, which end an inline box, when it justifies the line, so its \"cc\" stops short of the right edge; " ++
    "the second paragraph is alike on both sides, and WebKitGTK 2.55 passes css-text/white-space/white-space-pre-wrap-justify-005 of web-platform-tests, which asserts what zui draws (.audit/probes/font-shorthand/lost-passes.md)";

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
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
        defer ui.closeParagraph(p);
        const span = ui.open(.{});
        ui.write("aa bb cc   ", .{});
        ui.close(span);
        ui.write("dd", .{});
    }
    const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write("aa bb cc   dd", .{});
}
