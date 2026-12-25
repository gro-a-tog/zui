//! A `line-clamp` counts the lines of the blocks inside it, and the last one it
//! shows ends in its ellipsis or its string (css-overflow-4 §5).

const zui = @import("zui");

pub const known_difference = "WebKitGTK reads no line-clamp and shows every line";

const long = "Words that go on for longer than the two lines which their block shows of them, and then on again past the clamp.";
const short = "A first block of one line.";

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
        .{ "two", "words", false },
        .{ "string", "words", false },
        .{ "none", "words", false },
        .{ "auto", "margin", true },
        .{ "two", "margin", true },
    }) |case| {
        const block = ui.open(.{ .classes = classes(&.{ "block", case[0] }), .display = .block });
        defer ui.close(block);
        if (case[2]) write(ui, case[1], short);
        write(ui, case[1], long);
    }
}

fn write(ui: *zui.Ui, comptime class: []const u8, bytes: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{ "words", class }) }, .{});
    defer ui.closeParagraph(p);
    ui.write(bytes, .{});
}
