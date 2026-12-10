//! Opens one window of an article styled by `examples/article.css`, whose
//! paragraphs take their first lines and first letters from the sheet's
//! `::first-line` and `::first-letter` rules (css-pseudo-4 §2). The first
//! paragraph opens on a drop cap, a first letter that floats beside its
//! first lines, and sets its first line larger and heavier, so that the
//! line breaks where that face breaks it. The second marks its first line
//! with a background, across a span that runs past the line's end, and the
//! third takes the punctuation before its first letter with it.
//!
//! The pointer over the first paragraph turns its first line another
//! color, which restyles the view and runs no body. The view declares only
//! classes and texts, so the looks of the first lines and letters come
//! from the sheet alone.
//!
//! When the window closes it logs how often the app woke, how many frames it
//! drew, and how many times a view's body ran.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

const sheet = @embedFile("article.css");

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.article" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
    });
    const window = try app.openWindow(Article, .{}, .{ .title = "First lines and letters" });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("examples/article.css:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// The window: a title over three paragraphs.
const Article = struct {
    pub const Props = struct {};

    pub fn render(_: *Article, ui: *zui.Ui, _: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        const article = ui.open(.{ .classes = classes(&.{"article"}) });
        defer ui.close(article);
        {
            const title = ui.open(.{ .classes = classes(&.{"title"}) });
            defer ui.close(title);
            ui.write("The first line and the first letter", .{});
        }
        {
            const p = ui.openParagraph(.{ .classes = classes(&.{"lead"}) }, .{});
            defer ui.closeParagraph(p);
            ui.write("Once a sheet styles the first letter of a paragraph to float, the letter " ++
                "becomes a drop cap, and the first lines of the paragraph run beside it. " ++
                "The first line of this paragraph is set larger and heavier than the rest, " ++
                "and breaks where that face breaks it, as a browser lays a first line out " ++
                "in the first line's own style.", .{});
        }
        {
            const p = ui.openParagraph(.{ .classes = classes(&.{"marked"}) }, .{});
            defer ui.closeParagraph(p);
            ui.write("A background marks the first line of this paragraph, ", .{});
            const term = ui.open(.{ .classes = classes(&.{"term"}) });
            ui.write("across a span that runs past the end of that line", .{});
            ui.close(term);
            ui.write(", and the lines after it stay plain.", .{});
        }
        {
            const p = ui.openParagraph(.{ .classes = classes(&.{"quoted"}) }, .{});
            defer ui.closeParagraph(p);
            ui.write("\u{201c}Quoted,\u{201d} said the third paragraph, whose first letter takes " ++
                "the quotation mark before it.", .{});
        }
    }
};
