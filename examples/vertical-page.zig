//! A page of Japanese in `writing-mode: vertical-rl`, styled by
//! `examples/vertical-page.css`: its lines run down and its blocks go from
//! right to left. A figure, a table and a list that scrolls stand in its flow,
//! and a quote in English runs across in a flow of its own. The page starts at
//! its right edge and scrolls to the left. A click or a tab goes to an item.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;

const sheet = @embedFile("vertical-page.css");

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.vertical-page" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
    });
    const window = try app.openWindow(Page, .{}, .{ .title = "A vertical page", .size = .{ .w = 720, .h = 440 }, .keymap = &zui.input.default_keymap });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("examples/vertical-page.css:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

fn class(comptime name: []const u8) []const zui.Tape.Class {
    return comptime &.{.fromName(name)};
}

const Page = struct {
    chosen: ?usize = null,

    pub const Props = struct {};

    const months = [_][3][]const u8{
        .{ "月", "花", "行事" },
        .{ "三月", "梅", "雛祭り" },
        .{ "四月", "桜", "花見" },
        .{ "五月", "藤", "端午の節句" },
    };
    const items = [_][]const u8{ "一、春はあけぼの", "二、夏は夜", "三、秋は夕暮れ", "四、冬はつとめて", "五、正月一日は", "六、同じことなれど", "七、思はむ子を", "八、大進生昌が家に" };

    pub fn render(page: *Page, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .classes = class("page"), .id = .named("page") });
        defer ui.close(root);
        paragraph(ui, "title", "縦書きの一頁");
        paragraph(ui, "text", "日本語の文章は上から下へ、行は右から左へと進む。この頁の箱はすべて縦書きの流れに従って並び、窓の右端から読み始める。");
        {
            const figure = ui.open(.{ .classes = class("figure") });
            defer ui.close(figure);
            ui.close(ui.open(.{ .classes = class("picture") }));
            paragraph(ui, "caption", "図一　丘の上の空");
        }
        paragraph(ui, "text", "表の行は右から左へ進み、升目は上から下へ並ぶ。");
        {
            const table = ui.open(.{ .classes = class("table") });
            defer ui.close(table);
            for (months, 0..) |cells, i| {
                const row = ui.open(.{ .classes = class("row"), .id = .index(i) });
                defer ui.close(row);
                for (cells) |cell| {
                    if (i == 0) paragraph(ui, "head", cell) else paragraph(ui, "cell", cell);
                }
            }
        }
        paragraph(ui, "quote", "A quote in English keeps its own lines, which run across the page.");
        paragraph(ui, "text", "次の一覧は、それだけで左右に動く。");
        {
            const list = ui.open(.{ .classes = class("list"), .id = .named("list") });
            defer ui.close(list);
            for (items, 0..) |text, i| {
                const item = ui.openParagraph(.{ .classes = class("item"), .id = .index(i), .clickable = true, .focusable = true }, .{});
                defer ui.closeParagraph(item);
                if (ui.clicked(item) != null) page.chosen = i;
                if (page.chosen == i) ui.write("● ", .{});
                ui.write(text, .{});
            }
        }
        paragraph(ui, "text", "終わりの段落は頁の左端にあり、頁を左へ送ると現れる。");
    }

    fn paragraph(ui: *Ui, comptime name: []const u8, text: []const u8) void {
        const node = ui.openParagraph(.{ .classes = class(name) }, .{});
        defer ui.closeParagraph(node);
        ui.write(text, .{});
    }
};
