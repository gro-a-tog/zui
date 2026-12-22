//! Text shadows and a decoration in motion from `examples/shadows.css`: a
//! heading over a picture casts a blurred dark shadow and a sharp blue one,
//! painted as css-text-decor-3 §4 orders them, and a link turns red in two
//! seconds under the pointer, its `currentcolor` underline with it. No code
//! of the program runs while the link moves.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.shadows" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    var picture: zui.image.Handle = undefined;
    const window = try app.openWindow(Page, .{ .picture = &picture }, .{ .title = "Shadows", .size = .{ .w = 560, .h = 380 } });
    picture = try window.content.loadImage(.cwd(), "examples/images.png");
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(@embedFile("shadows.css"), &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("examples/shadows.css:{f}", .{diagnostics.fmt(dropped)});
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

/// The window: the picture with its heading, and a line with the link.
const Page = struct {
    pub const Props = struct {
        /// The handle of the picture, which `main` fills before the first
        /// frame.
        picture: *const zui.image.Handle,
    };

    pub fn render(_: *Page, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        {
            const stage = ui.open(.{ .classes = classes(&.{"stage"}) });
            defer ui.close(stage);
            _ = ui.image(.{ .handle = props.picture.* }, .{ .width = .{ .fixed = 480 }, .height = .{ .fixed = 240 } }, .{ .fit = .cover });
            const heading = ui.open(.{ .classes = classes(&.{"heading"}) });
            defer ui.close(heading);
            ui.write("Over a picture", .{});
        }
        const line = ui.open(.{ .classes = classes(&.{"line"}) });
        defer ui.close(line);
        ui.write("Hover over ", .{});
        const link = ui.open(.{ .id = .named("link"), .classes = classes(&.{"link"}) });
        defer ui.close(link);
        ui.write("this link", .{});
    }
};
