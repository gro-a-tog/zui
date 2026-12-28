//! Lines in the gaps of three containers, as css-gaps-1 has them: between the
//! rows of a list, between chips that wrap, and across a grid of figures.
//! `examples/gap-rules.css` says all of it, and the page declares no line and no
//! element for one. The button changes between light and dark, which restyles
//! the lines with the rest.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.gap-rules" });
    defer app.deinit();
    defer std.log.info("{d} frames, {d} bodies rendered", .{ app.stats.frames, app.stats.views_rendered });
    const window = try app.openWindow(Page, .{}, .{ .title = "Lines in gaps", .size = .{ .w = 640, .h = 480 } });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(@embedFile("gap-rules.css"), &diagnostics);
    for (diagnostics.errors) |dropped| std.log.warn("examples/gap-rules.css:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

const Page = struct {
    is_dark: bool = false,

    pub const Props = struct {};

    const files = [_][2][]const u8{
        .{ "Wake the reader when a page turns", "2 hours ago" },
        .{ "Keep the cursor where it was", "yesterday" },
        .{ "Read the sheet once", "last week" },
    };
    const languages = [_][]const u8{ "Zig", "Assembly", "C", "C++", "Fortran", "Forth", "Haskell", "Julia", "Lisp", "OCaml", "Pascal", "Prolog", "Smalltalk" };
    const figures = [_][3][]const u8{
        .{ "North", "1,204", "18%" },
        .{ "South", "986", "7%" },
        .{ "West", "2,310", "31%" },
    };

    pub fn render(page: *Page, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{ .classes = if (page.is_dark) &.{ .named("page"), .named("dark") } else &.{.named("page")} });
        defer ui.close(root);
        {
            const toggle = ui.openParagraph(.{ .id = .named("toggle"), .clickable = true, .focusable = true, .classes = &.{.named("toggle")} }, .{});
            defer ui.closeParagraph(toggle);
            ui.describe(toggle, .{ .role = .button });
            ui.write(if (page.is_dark) "Light" else "Dark", .{});
            if (ui.wasClicked(toggle)) page.is_dark = !page.is_dark;
        }
        {
            const list = ui.open(.{ .classes = &.{.named("list")} });
            defer ui.close(list);
            for (files, 0..) |file, i| {
                const row = ui.open(.{ .id = .index(i), .classes = &.{.named("row")} });
                defer ui.close(row);
                for (file, 0..) |words, part| cell(ui, part, &.{}, words);
            }
        }
        {
            const chips = ui.open(.{ .classes = &.{.named("chips")} });
            defer ui.close(chips);
            for (languages, 0..) |language, i| cell(ui, i, &.{.named("chip")}, language);
        }
        const grid = ui.open(.{ .classes = &.{.named("figures")} });
        defer ui.close(grid);
        cell(ui, 0, &.{.named("head")}, "Visits by region");
        for (figures, 0..) |line, i| {
            for (line, 1..) |figure, column| cell(ui, i * 3 + column, &.{.named("cell")}, figure);
        }
    }

    fn cell(ui: *zui.Ui, index: usize, classes: []const zui.Tape.Class, words: []const u8) void {
        const p = ui.openParagraph(.{ .id = .index(index), .classes = classes }, .{});
        defer ui.closeParagraph(p);
        ui.write(words, .{});
    }
};
