//! An annotation wider than its base hangs over the text beside it, and under
//! `ruby-overhang: none` over nothing but spaces (css-ruby-1 §5.1). At the start
//! of a line it keeps its room. WebKitGTK hangs none over these texts, so its page
//! has the margins of what hangs in Chrome.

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

/// A paragraph of the class `line` and of `names`, which holds `parts`.
fn paragraph(ui: *zui.Ui, comptime names: []const []const u8, parts: []const Part) void {
    const p = ui.openParagraph(.{ .classes = classes(.{"line"} ++ names) }, .{});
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
    paragraph(ui, &.{"auto"}, &.{ .{ .text = "私は" }, .{ .ruby = .{ "志", "こころざし" } }, .{ .text = "を読む。" } });
    paragraph(ui, &.{"auto"}, &.{ .{ .text = "私は" }, .{ .ruby = .{ "文字", "もんじもん" } }, .{ .text = "を" }, .{ .ruby = .{ "読", "よむ" } }, .{ .text = "む。" } });
    paragraph(ui, &.{"auto"}, &.{ .{ .ruby = .{ "志", "こころざし" } }, .{ .text = "を" }, .{ .ruby = .{ "志", "こころざし" } }, .{ .text = "を" } });
    paragraph(ui, &.{"spaces"}, &.{ .{ .text = "私は" }, .{ .ruby = .{ "志", "こころざし" } }, .{ .text = "を読む。" } });
    paragraph(ui, &.{ "auto", "small" }, &.{ .{ .text = "私は" }, .{ .ruby = .{ "志", "こころ" } }, .{ .text = "を読む。" } });
    paragraph(ui, &.{ "auto", "narrow" }, &.{ .{ .text = "国家国" }, .{ .ruby = .{ "志", "こころざし" } }, .{ .text = "家国家" } });
}
