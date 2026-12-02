//! `text-align` from a sheet read at run time: a paragraph's lines at the
//! start, in the middle, at the end, and justified, whose last line stays
//! at the start.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const lines = "Lines of a paragraph sit at the start, the middle or the end of its width.";

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    inline for (.{ .{ "start", lines }, .{ "center", lines }, .{ "end", lines }, .{ "justify", "Justified lines share the room each one leaves among its spaces, and the last stays at the start." } }) |each| {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "para", each[0] }) }, .{});
        defer ui.closeParagraph(p);
        ui.write(each[1], .{});
    }
}
