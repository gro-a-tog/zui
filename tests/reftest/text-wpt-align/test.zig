//! `match-parent` takes the side that the parent aligns to, though the two
//! read in opposite directions (css-text-3 §6.1).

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

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    inline for (.{ .{ "start", "As its parent" }, .{ "end", "At the end" }, .{ "center", "In the middle" }, .{ "left", "On the left" } }) |case| {
        const outer = ui.open(.{ .classes = classes(&.{ "outer", case[0] }) });
        defer ui.close(outer);
        const p = ui.openParagraph(.{ .classes = classes(&.{"same"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write(case[1], .{});
    }
}
