//! Inline blocks whose widths add up to that of their box stand on one line,
//! wherever between two pixels each ends, and those that take more do not
//! (CSS 2.2 §9.4.2).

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

fn line(ui: *zui.Ui, comptime width: []const u8, comptime part: []const u8, count: usize) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{ "line", width }) }, .{});
    defer ui.closeParagraph(p);
    for (0..count) |_| ui.close(ui.open(.{ .classes = classes(&.{ "part", part }) }));
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    line(ui, "odd", "half", 2);
    line(ui, "odd", "third", 3);
    line(ui, "odd", "less", 2);
    line(ui, "length", "fixed", 2);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        line(ui, "length", "fixed", 2);
    }
    line(ui, "length", "more", 2);
}
