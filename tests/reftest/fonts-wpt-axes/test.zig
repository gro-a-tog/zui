//! The weight of a variable font whose rule names none, and the axes that
//! `font-variation-settings` moves, in Inter.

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
        .{ &.{ "open", "light" }, "Open at 300" },
        .{ &.{"open"}, "Open at 400" },
        .{ &.{ "open", "black" }, "Open at 900" },
        .{ &.{"heavy"}, "Weight 650 by its axis" },
        .{ &.{"over"}, "Weight 200 over 900" },
        .{ &.{"last"}, "The last of two, at the end" },
        .{ &.{"size"}, "The optical size of titles" },
    }) |case| {
        const p = ui.openParagraph(.{ .classes = classes(case[0]) }, .{});
        defer ui.closeParagraph(p);
        ui.write(case[1], .{});
    }
}
