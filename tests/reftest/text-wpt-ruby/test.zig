//! An annotation stands over its base or under it, `ruby-align` puts the room beside
//! the narrower of the two, and no line ends inside a base (css-ruby-1 §3 and §4).
//! WebKitGTK spreads an annotation at its spaces alone, so none of several letters of
//! an East Asian script stands under `space-between` or `space-around`. It lets a
//! wide one under `start` overlap the next and drops a space before one, and reads
//! `display: ruby` from its own sheet alone, so the page has the elements of HTML.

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

/// What a line holds: text, or a base with the annotation over it.
const Part = union(enum) { text: []const u8, ruby: [2][]const u8 };

/// A paragraph of the class `line` and of `class`, which holds `parts`.
fn paragraph(ui: *zui.Ui, comptime class: []const u8, parts: []const Part) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{ "line", class }) }, .{});
    defer ui.closeParagraph(p);
    for (parts) |part| switch (part) {
        .text => |words| ui.write(words, .{}),
        .ruby => |pair| {
            const ruby = ui.open(.{ .classes = classes(&.{"ruby"}) });
            defer ui.close(ruby);
            ui.write(pair[0], .{});
            const annotation = ui.openParagraph(.{ .classes = classes(&.{"annotation"}) }, .{});
            defer ui.closeParagraph(annotation);
            ui.write(pair[1], .{});
        },
    };
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const column = ui.open(.{ .classes = classes(&.{"column"}) });
        defer ui.close(column);
        paragraph(ui, "center", &.{ .{ .text = "私は" }, .{ .ruby = .{ "文字", "もんじ" } }, .{ .text = "を" }, .{ .ruby = .{ "読", "よ" } }, .{ .text = "む。" } });
        paragraph(ui, "start", &.{ .{ .ruby = .{ "中学生", "とう" } }, .{ .text = "と" }, .{ .ruby = .{ "志", "し" } }, .{ .text = "と" }, .{ .ruby = .{ "abcdef", "a" } }, .{ .text = "b" } });
        paragraph(ui, "between", &.{ .{ .ruby = .{ "国", "くに" } }, .{ .text = "と" }, .{ .ruby = .{ "北京", "Běijīng" } } });
        paragraph(ui, "under", &.{ .{ .text = "私は" }, .{ .ruby = .{ "文字", "もんじ" } }, .{ .text = "を" }, .{ .ruby = .{ "読", "よ" } }, .{ .text = "む。" } });
        paragraph(ui, "narrow", &.{ .{ .text = "国家" }, .{ .ruby = .{ "文字", "もんじ" } }, .{ .text = "国" }, .{ .ruby = .{ "志", "こころざし" } }, .{ .text = "家" } });
    }
    {
        const column = ui.open(.{ .classes = classes(&.{"column"}) });
        defer ui.close(column);
        paragraph(ui, "leading", &.{ .{ .text = "国家" }, .{ .ruby = .{ "文字", "もんじ" } }, .{ .text = "国" }, .{ .ruby = .{ "志", "こころざし" } }, .{ .text = "家国家" } });
        paragraph(ui, "rtl", &.{ .{ .ruby = .{ "טקסט", "ab" } }, .{ .text = "ו" }, .{ .ruby = .{ "טקסט", "ab" } }, .{ .text = " ב" } });
        paragraph(ui, "end", &.{ .{ .text = "to" }, .{ .ruby = .{ "word", "a longer note" } } });
    }
}
