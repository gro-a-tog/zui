//! A hyphen stands after the word it breaks, in a line that reads the other way
//! too and in a paragraph of runs, with the letter spacing of the word after it
//! (css-text-4 §5.3).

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
    inline for (.{ &.{ "line", "rtl" }, &.{ "line", "spaced" }, &.{ "line", "spaced", "rtl" } }) |names| {
        const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Some hyphen\u{ad}ation here", .{});
    }
    inline for (.{ &.{ "line", "rtl" }, &.{ "line", "spaced", "rtl" } }) |names| {
        const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Some ", .{});
        {
            const span = ui.open(.{ .display = .@"inline" });
            defer ui.close(span);
            ui.write("hyphen\u{ad}ation", .{});
        }
        ui.write(" here", .{});
    }
}
