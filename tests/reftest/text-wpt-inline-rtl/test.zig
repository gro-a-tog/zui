//! The start edge of an inline box stands on its first line at the side its own
//! `direction` reads from, and its end edge on its last line at the other,
//! whichever way its paragraph reads (CSS 2.2 §8.6).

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
        .{ &.{"line"}, &.{ "framed", "rtl" } },
        .{ &.{ "line", "rtl" }, &.{ "framed", "ltr" } },
        .{ &.{ "line", "rtl" }, &.{"graded"} },
    }) |case| {
        const p = ui.openParagraph(.{ .classes = classes(case[0]) }, .{});
        defer ui.closeParagraph(p);
        const span = ui.open(.{ .classes = classes(case[1]) });
        defer ui.close(span);
        ui.write("One\nTwo", .{});
    }
    const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
    defer ui.closeParagraph(p);
    const outer = ui.open(.{ .classes = classes(&.{ "nested", "ltr" }) });
    defer ui.close(outer);
    const inner = ui.open(.{ .classes = classes(&.{ "graded", "rtl" }) });
    defer ui.close(inner);
    ui.write("One\nTwo", .{});
}
