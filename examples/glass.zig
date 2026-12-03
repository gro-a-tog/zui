//! Opens one window of Meniscus's glass: see-through, with the compositor
//! asked to blur what lies behind it, a sidebar of utility glass and a
//! page of paper, styled by `examples/glass.css`.
//!
//!     example-glass [--clear] [--reduce-transparency]
//!
//! Where the compositor blurs nothing, the window draws a wallpaper of its
//! own under the glass and blurs it with `backdrop-filter`, which is
//! Meniscus's in-app blur, since glass over what it cannot blur reads as a
//! dim tint. `--clear` leaves that wallpaper out, so that whatever the
//! compositor shows behind the window shows through the tint and the
//! rounded corners. `--reduce-transparency` chooses less transparency, as
//! an app's own setting does where the desktop has none, and the sheet then
//! makes the glass solid and the window asks for no blur.
//!
//! It logs each change of whether the compositor blurs behind the window.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

const sheet = @embedFile("glass.css");

pub fn main(init: std.process.Init) !void {
    var has_wallpaper = true;
    var is_transparency_reduced = false;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--clear")) {
            has_wallpaper = false;
        } else if (std.mem.eql(u8, arg, "--reduce-transparency")) {
            is_transparency_reduced = true;
        } else std.process.fatal("usage: {s} [--clear] [--reduce-transparency]", .{args[0]});
    }

    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.glass" });
    defer app.deinit();
    const window = try app.openWindow(Glass, .{ .has_wallpaper = has_wallpaper }, .{
        .title = "Glass",
        .backdrop = .blur,
        .corner_radius = 14,
    });
    try window.content.setSheet(sheet, null);
    if (is_transparency_reduced) window.content.setPreferences(.{ .is_transparency_reduced = true });
    var was_blurred: ?bool = null;
    while (app.windows.items.len != 0) {
        try app.poll(.none);
        if (app.windows.items.len == 0) break;
        const is_blurred = window.state().blurred;
        if (was_blurred != is_blurred) std.log.info("the compositor blurs behind the window: {}", .{is_blurred});
        was_blurred = is_blurred;
    }
}

const Glass = struct {
    pub const Props = struct { has_wallpaper: bool };

    const rows = [_][]const u8{ "Inbox", "Rooms", "People", "Settings" };

    pub fn render(_: *Glass, ui: *zui.Ui, props: Props) !void {
        // Glass over what the compositor does not blur needs something of
        // the app's own to blur.
        const draws_wallpaper = props.has_wallpaper and !zui.windowing.state(ui).blurred;
        const window = ui.open(.{ .classes = if (draws_wallpaper) &.{ .named("window"), .named("wallpaper") } else &.{.named("window")} });
        defer ui.close(window);
        const glass = ui.open(.{ .classes = &.{.named("glass")} });
        defer ui.close(glass);
        {
            const sidebar = ui.open(.{ .classes = &.{.named("sidebar")} });
            defer ui.close(sidebar);
            for (rows, 0..) |label, i| {
                const row = ui.open(.{ .classes = if (i == 0) &.{ .named("row"), .named("selected") } else &.{.named("row")} });
                defer ui.close(row);
                ui.write(label, .{});
            }
        }
        const paper = ui.open(.{ .classes = &.{.named("paper")} });
        defer ui.close(paper);
        {
            const title = ui.open(.{ .classes = &.{.named("title")} });
            defer ui.close(title);
            ui.write("Paper on glass", .{});
        }
        ui.write("The window behind this page is glass: a tint over what lies behind the window, which the compositor blurs.", .{ .width = .fill, .wrap = .words });
    }
};
