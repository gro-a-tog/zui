//! `align-content` and columns: it moves the rows of a container as one
//! (css-align-3 §5.1.2) and the content of a block that one column holds, and
//! the content of a block that a break goes through starts at its top.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn writeLines(ui: *zui.Ui, lines: []const []const u8) void {
    for (lines) |line| {
        const paragraph = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(paragraph);
        ui.write(line, .{});
    }
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const rows = ui.open(.{ .classes = classes(&.{ "rows", "center" }) });
        defer ui.close(rows);
        writeLines(ui, &.{ "The first line.", "The second line.", "The third line.", "The last line." });
    }
    {
        const filled = ui.open(.{ .classes = classes(&.{"filled"}) });
        defer ui.close(filled);
        const whole = ui.open(.{ .classes = classes(&.{ "whole", "end" }) });
        writeLines(ui, &.{"At the end."});
        ui.close(whole);
        const broken = ui.open(.{ .classes = classes(&.{ "broken", "end" }) });
        writeLines(ui, &.{ "At the top.", "And under it." });
        ui.close(broken);
    }
    {
        const lines = ui.openParagraph(.{ .classes = classes(&.{ "rows", "lines", "end" }) }, .{});
        defer ui.closeParagraph(lines);
        ui.write("A paragraph in two columns of its own, whose lines stand at the bottom of it and not at the top.", .{});
    }
}
