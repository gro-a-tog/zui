//! Opens one window that draws a ripple where a click lands, every frame of
//! it moved by `examples/ripple.css`.
//!
//! When a click lands, the program gives one of two layers the click's
//! place as the custom properties `--x` and `--y`, with `Ui.printCustom`,
//! and the class `grow`, and takes the class from the other layer. The
//! sheet draws each layer as a radial gradient at `var(--x) var(--y)`,
//! whose radius, the registered `<length>` `--r`, and tint, the registered
//! `<color>` `--tint`, its transition moves, so that a circle grows from
//! the click and fades. No code of the program runs while a ripple grows.
//! When the window closes it logs how often the app woke, how many frames
//! it drew, and how many times a view's body ran, which stays at one for
//! each click however many frames a ripple took.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.ripple" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    const window = try app.openWindow(Ripples, .{}, .{ .title = "Ripple", .size = .{ .w = 640, .h = 480 } });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(@embedFile("ripple.css"), &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("examples/ripple.css:{f}", .{diagnostics.fmt(dropped)});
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

const Ripples = struct {
    clicks: u32 = 0,
    /// Where the ripple of each layer started, in the window's logical
    /// pixels, which are the surface's.
    starts: [2]zui.geometry.Point = @splat(.{ .x = 0, .y = 0 }),

    pub const Props = struct {};

    pub fn render(self: *Ripples, ui: *zui.Ui, _: Props) !void {
        const surface = ui.open(.{ .classes = classes(&.{"surface"}), .clickable = true });
        defer ui.close(surface);
        if (ui.clicked(surface)) |click| if (click.button == .left) {
            self.clicks += 1;
            self.starts[self.clicks % 2] = click.position;
        };
        for (self.starts, 0..) |start, i| {
            const is_growing = self.clicks != 0 and self.clicks % 2 == i;
            const layer = ui.open(.{ .id = .index(i), .classes = if (is_growing) classes(&.{ "ripple", "grow" }) else classes(&.{"ripple"}) });
            defer ui.close(layer);
            ui.printCustom(layer, "--x", "{d}px", .{start.x});
            ui.printCustom(layer, "--y", "{d}px", .{start.y});
        }
        const caption = ui.open(.{ .classes = classes(&.{"caption"}) });
        defer ui.close(caption);
        ui.write("Click anywhere", .{});
    }
};
