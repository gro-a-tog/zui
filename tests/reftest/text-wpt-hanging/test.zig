//! `hanging-punctuation` puts an opening mark before the first line of its block,
//! a closing one after the last, and a stop after any line (css-text-3 §8.2).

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
        .{ &.{ "line", "first" }, "“Quoted words that reach a second line,” and more words after them." },
        .{ &.{ "line", "last" }, "(The words of this paragraph reach a second line, which ends in a mark)" },
        .{ &.{ "line", "first", "allow" }, "“Words that fill, a line to its edge. And a comma, that hangs.”" },
        .{ &.{ "line", "force" }, "Every line, ends in a mark, on the right side, of the box." },
        .{ &.{ "line", "first", "last", "rtl" }, "«מילים בעברית שמגיעות לשורה שנייה»" },
        .{ &.{ "line", "first", "indented" }, "“Quoted words after an indent, on two lines of the box.”" },
    }) |case| {
        const p = ui.openParagraph(.{ .classes = classes(case[0]) }, .{});
        defer ui.closeParagraph(p);
        ui.write(case[1], .{});
    }
}
