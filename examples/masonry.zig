//! A gallery of cards of many heights in a container of `display: grid-lanes`,
//! which `masonry.css` styles: as many columns as the window has room for, each
//! card in the shortest of them, and now and then a card across two. The button
//! puts the cards in rows, and a resize of the window lays them out again.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.masonry" });
    defer app.deinit();
    defer std.log.info("{d} frames, {d} bodies rendered", .{ app.stats.frames, app.stats.views_rendered });
    const window = try app.openWindow(Gallery, .{}, .{ .title = "Masonry", .size = .{ .w = 900, .h = 640 } });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(@embedFile("masonry.css"), &diagnostics);
    for (diagnostics.errors) |dropped| std.log.warn("masonry.css:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

/// How long the picture of each card is, in steps that the sheet names, in the
/// order of the gallery.
const lengths = [_]Length{ .long, .short, .middle, .short, .long, .middle, .middle, .short, .long, .short, .middle, .long };

const Length = enum { short, middle, long };

const card_count = 36;

const Gallery = struct {
    is_in_rows: bool = false,

    pub const Props = struct {};

    pub fn render(gallery: *Gallery, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        {
            const button = ui.open(.{ .id = .named("turn"), .clickable = true, .focusable = true, .classes = &.{.named("turn")} });
            defer ui.close(button);
            if (ui.wasClicked(button)) gallery.is_in_rows = !gallery.is_in_rows;
            ui.write(if (gallery.is_in_rows) "Stack in columns" else "Stack in rows", .{});
            ui.describe(button, .{ .role = .button });
        }
        const lanes = ui.open(.{ .id = .named("lanes"), .scroll = if (gallery.is_in_rows) .horizontal else .vertical, .classes = &.{ .named("lanes"), if (gallery.is_in_rows) .named("rows") else .named("columns") } });
        defer ui.close(lanes);
        for (0..card_count) |number| {
            const is_wide = number % 9 == 4;
            const length: zui.Tape.Class = switch (lengths[number % lengths.len]) {
                inline else => |length| .named(@tagName(length)),
            };
            const card = ui.open(.{ .id = .index(number), .classes = &.{ .named("card"), length, if (is_wide) .named("wide") else .named("single") } });
            defer ui.close(card);
            ui.close(ui.open(.{ .classes = &.{.named("picture")} }));
            ui.print("Card {d}", .{number + 1}, .{});
        }
    }
};
