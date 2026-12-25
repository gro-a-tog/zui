//! Folder tabs whose feet curve into the border of their panel, and a
//! popover whose nub points at the open one, each an element with a
//! `border-shape`. A click opens a tab, which grows while the nub slides to
//! it. The pointer lights a tab only inside its outline.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.tabs" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    const window = try app.openWindow(Page, .{}, .{ .title = "Tabs", .size = .{ .w = 640, .h = 400 } });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    for (diagnostics.errors) |dropped| std.log.warn("sheet:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

/// The front tab's line ends half a pixel lower than its feet do, on the
/// border of the panel, which its background covers.
const sheet =
    \\.page { padding: 32px; background-color: #e2e8f0; color: #0f172a; font-size: 16px }
    \\.strip { display: flex; padding-left: 16px }
    \\.tab {
    \\  position: relative; width: 130px; height: 41px; margin: 0 -8px -1px 0; padding: 10px 0 0 28px;
    \\  border: 1px solid #475569; background-color: #cbd5e1; cursor: pointer;
    \\  border-shape: shape(from 0.5px 100%, vline by -0.5px, arc by 10px -10px of 10px ccw, vline to 10.5px,
    \\    arc by 10px -10px of 10px cw, hline to calc(100% - 20.5px), arc by 10px 10px of 10px cw,
    \\    vline to calc(100% - 10.5px), arc by 10px 10px of 10px ccw, vline by 0.5px) border-box;
    \\  transition: width 200ms, background-color 200ms
    \\}
    \\.tab:hover { background-color: #f1f5f9 }
    \\.tab:open { z-index: 2; width: 190px; background-color: #ffffff }
    \\.panel { position: relative; z-index: 1; width: 100%; height: 220px; padding: 24px; border: 1px solid #475569; background-color: #ffffff }
    \\.tip {
    \\  --at: 80px; width: 440px; height: 84px; padding: 32px 20px 0;
    \\  border: 1px solid #64748b; background-color: #f8fafc; box-shadow: 0 6px 12px #0f172a66;
    \\  border-shape: shape(from 10.5px 12.5px, hline to calc(var(--at) - 12px), line by 12px -12px, line by 12px 12px,
    \\    hline to calc(100% - 10.5px), arc by 10px 10px of 10px cw, vline to calc(100% - 10.5px), arc by -10px 10px of 10px cw,
    \\    hline to 10.5px, arc by -10px -10px of 10px cw, vline to 22.5px, arc by 10px -10px of 10px cw, close) border-box;
    \\  transition: border-shape 200ms
    \\}
    \\.second { --at: 200px }
    \\.third { --at: 320px }
;

const Page = struct {
    open: usize = 0,

    pub const Props = struct {};

    const names = [_][]const u8{ "Letters", "Drafts", "Archive" };
    const places = [_]zui.Tape.Class{ .named("first"), .named("second"), .named("third") };

    pub fn render(page: *Page, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("page")} });
        defer ui.close(root);
        const strip = ui.open(.{ .direction = .row, .classes = &.{.named("strip")} });
        for (names, 0..) |name, i| {
            const tab = ui.open(.{ .id = .index(i), .clickable = true, .focusable = true, .classes = &.{.named("tab")}, .states = .init(.{ .open = i == page.open }) });
            ui.write(name, .{});
            ui.describe(tab, .{ .role = .tab });
            ui.close(tab);
            if (ui.wasClicked(tab)) page.open = i;
        }
        ui.close(strip);
        const panel = ui.open(.{ .classes = &.{.named("panel")} });
        defer ui.close(panel);
        const tip = ui.open(.{ .classes = &.{ .named("tip"), places[page.open] } });
        defer ui.close(tip);
        ui.print("This is about {s}.", .{names[page.open]}, .{});
    }
};
