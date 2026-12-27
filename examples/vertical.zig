//! A page of Japanese whose lines run down the screen, as a sheet's
//! `writing-mode` has them. A drag selects along the lines, and in the
//! field and the area under them the up and down arrows go along a line and
//! left and right across the lines. The app owns the texts and the carets.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const Native = @import("native");
const Tape = zui.Tape;
const Ui = zui.Ui;

const keymap = zui.input.default_keymap ++ zui.field.keymap ++ zui.field.area_keymap ++ zui.field.enter_breaks;

const sheet =
    \\.page { width: 100%; height: 100%; padding: 24px; gap: 20px; writing-mode: vertical-rl; background-color: #fafaf9; color: #1c1917; font-family: "Noto Sans CJK JP", sans-serif }
    \\.title { font-size: 26px; font-weight: 700 }
    \\.text { font-size: 18px; line-height: 32px; height: 100% }
    \\.write { font-family: inherit; font-size: 18px; box-sizing: border-box; height: 320px }
;

pub fn main(init: std.process.Init) !void {
    var texts: Texts = .{};
    defer texts.deinit(init.gpa);
    try texts.line.appendSlice(init.gpa, "\u{6771}\u{4eac} Tokyo");
    try texts.note.appendSlice(init.gpa, "\u{4e00}\u{884c}\u{76ee}\u{3002}\n\u{4e8c}\u{884c}\u{76ee} two\n\u{4e09}\u{884c}\u{76ee}\u{3002}");
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.vertical" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    const window = try app.openWindow(Page, .{ .texts = &texts, .gpa = init.gpa }, .{ .title = "Vertical text", .size = .{ .w = 640, .h = 480 }, .keymap = &keymap });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("examples/vertical.zig sheet:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

/// The texts of the field and the area and their carets, which the app owns.
const Texts = struct {
    line: std.ArrayList(u8) = .empty,
    note: std.ArrayList(u8) = .empty,
    line_field: zui.edit.Field = .{},
    note_field: zui.edit.Field = .{},

    fn deinit(texts: *Texts, gpa: Allocator) void {
        texts.line.deinit(gpa);
        texts.note.deinit(gpa);
    }
};

/// The window: a title at the right, a paragraph beside it, and then a field
/// of one line and an area of up to four.
const Page = struct {
    pub const Props = struct { texts: *Texts, gpa: Allocator };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const texts = props.texts;
        const page = ui.open(.{ .classes = class("page") });
        defer ui.close(page);
        {
            const title = ui.openParagraph(.{ .classes = class("title") }, .{});
            defer ui.closeParagraph(title);
            ui.write("\u{7e26}\u{66f8}\u{304d}\u{306e}\u{6587}\u{7ae0}", .{});
        }
        {
            const text = ui.openParagraph(.{ .classes = class("text") }, .{});
            defer ui.closeParagraph(text);
            ui.write("\u{65e5}\u{672c}\u{8a9e}\u{306e}\u{6587}\u{7ae0}\u{306f}\u{4e0a}\u{304b}\u{3089}\u{4e0b}\u{3078}\u{3001}\u{53f3}\u{304b}\u{3089}\u{5de6}\u{3078}\u{8aad}\u{3080}\u{3002}" ++
                "\u{300c}\u{30c6}\u{30b9}\u{30c8}\u{300d}\u{3068} Latin text \u{3082}\u{540c}\u{3058}\u{884c}\u{306b}\u{4e26}\u{3076}\u{3002}", .{});
        }
        _ = ui.textField(.named("line"), &texts.line_field, .{ .text = &texts.line, .gpa = props.gpa, .width = .{ .fit = .{} }, .classes = class("write") });
        _ = ui.textArea(.named("note"), &texts.note_field, .{ .text = &texts.note, .gpa = props.gpa, .width = .{ .fit = .{} }, .classes = class("write"), .rows = .{ .least = 1, .most = 4 }, .line_height = 28 });
    }

    fn class(comptime name: []const u8) []const Tape.Class {
        return comptime &.{.fromName(name)};
    }
};
