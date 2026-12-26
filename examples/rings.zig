//! A card whose shadows and whose text's shadows move while the pointer is over
//! it, and two buttons that grow a ring of two shadows and an outline as the
//! focus reaches them. `rings.css` says all of it, and the log at the end says
//! how few bodies ran.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.rings" });
    defer app.deinit();
    defer std.log.info("{d} frames, {d} bodies rendered", .{ app.stats.frames, app.stats.views_rendered });
    const window = try app.openWindow(Page, .{}, .{ .title = "Rings", .size = .{ .w = 640, .h = 400 } });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(@embedFile("rings.css"), &diagnostics);
    for (diagnostics.errors) |dropped| std.log.warn("rings.css:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        {
            const card = ui.open(.{ .id = .named("card"), .classes = &.{.named("card")} });
            defer ui.close(card);
            ui.write("The pointer lifts this card", .{});
        }
        const row = ui.open(.{ .classes = &.{.named("row")} });
        defer ui.close(row);
        inline for (.{ .{ "ring", "Two shadows" }, .{ "line", "An outline" } }) |made| {
            const button = ui.open(.{ .id = .named(made[0]), .clickable = true, .focusable = true, .classes = &.{ .named("button"), .named(made[0]) } });
            defer ui.close(button);
            ui.write(made[1], .{});
            ui.describe(button, .{ .role = .button });
        }
    }
};
