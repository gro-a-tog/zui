//! The height of text in a grid item is of its lines in the width that the
//! item's padding leaves (css-grid-2 §6.2).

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
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    const grid = ui.open(.{ .classes = classes(&.{"grid"}) });
    defer ui.close(grid);
    inline for (.{
        .{ "start", "one two" },
        .{ "center", "three four" },
        .{ "end", "five six" },
        .{ "wide", "one two three" },
        .{ "edge", "four five six" },
        .{ "top", "seven eight nine" },
    }) |item| {
        const name, const words = item;
        const p = ui.openParagraph(.{ .classes = classes(&.{name}) }, .{});
        defer ui.closeParagraph(p);
        ui.write(words, .{});
    }
}
