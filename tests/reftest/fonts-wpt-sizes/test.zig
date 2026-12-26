//! The size that `font-size-adjust` and the descriptor `size-adjust` give a
//! face, and the slant that an oblique text has made up beside an italic
//! face, in Inter.

const zui = @import("zui");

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
    inline for (.{
        .{ "ex", "The x-height at 0.6" },
        .{ "cap", "The cap height at 0.8" },
        .{ "ch", "The digits at 0.65" },
        .{ "own", "The font's own aspect" },
        .{ "small", "A face at three quarters" },
        .{ "both", "Its x-height given back" },
        .{ "italic", "An italic of its own" },
        .{ "slanted", "An oblique made up" },
    }) |case| {
        const p = ui.openParagraph(.{ .classes = classes(&.{case[0]}) }, .{});
        defer ui.closeParagraph(p);
        ui.write(case[1], .{});
    }
}
