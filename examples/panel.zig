//! Opens a window with a button, a spinner and a panel. A click on the
//! button slides the panel open and fades it in, by a transition of its
//! width and its opacity, and a click while it moves sends it back from
//! where it is, as css-transitions-1 reverses a transition. The spinner
//! turns forever, by an animation through keyframes of its transform.
//!
//! No frame of the slide, the fade or the turn runs app code: the slide
//! lays the window out again, the fade paints it, and the turn moves the
//! spinner's plane. When the window closes the example logs how often the
//! app woke, how many frames it drew, how many times a view's body ran,
//! and how many tapes were laid out and segments painted, which is how the
//! slide shows that it ran no body.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.panel" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes, {d} layouts, {d} segments painted, {d} records uploaded", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
        app.stats.layouts,
        app.stats.segments_painted,
        app.stats.records_uploaded,
    });
    _ = try app.openWindow(Panel, .{}, .{ .title = "Panel", .size = .{ .w = 720, .h = 420 } });
    try app.run();
}

const page: Color = .rgb(0x14161a);
const ink: Color = .rgb(0xe6e9ef);
const muted: Color = .rgb(0x9aa3b2);
const accent: Color = .rgb(0x3e63dd);
const sheet: Color = .rgb(0x232833);

/// A slide and a fade of four tenths of a second that slow to a stop, as
/// `transition: width 400ms ease-out, opacity 400ms ease-out`.
const slide: zui.style.Transition = .{
    .properties = .initMany(&.{ .width, .opacity }),
    .timing = .{ .eased = .{ .duration = .fromMilliseconds(400), .easing = .ease_out } },
};

/// One turn, as `@keyframes spin { to { transform: rotate(360deg) } }`.
const spin: zui.style.Keyframes = .{ .name = "spin", .frames = &.{
    .{ .offset = 1, .transform = .{ .rotate = .{ .x = 0, .y = 0, .z = 360 } } },
} };

/// A turn a second that never ends, as `animation: spin 1s linear infinite`.
const spinning: zui.style.Animation = .{ .keyframes = &spin, .duration = .fromSeconds(1), .easing = .linear, .iterations = std.math.inf(f32) };

const Panel = struct {
    is_open: bool = false,

    pub const Props = struct {};

    pub fn render(self: *Panel, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .background = page });
        defer ui.close(root);
        {
            const side = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(32), .gap = 24 });
            defer ui.close(side);
            const toggle = ui.open(.{
                .id = .named("toggle"),
                .padding = .symmetric(18, 10),
                .radius = .all(8),
                .background = accent,
                .hover = .{ .background = .rgb(0x5472e4) },
                .active = .{ .background = .rgb(0x2f4fbf) },
                .clickable = true,
                .cursor = .pointer,
            });
            ui.write(if (self.is_open) "Close the panel" else "Open the panel", .{ .size = 18, .color = ink });
            if (ui.wasClicked(toggle)) self.is_open = !self.is_open;
            ui.close(toggle);
            const spinner = ui.open(.{
                .id = .named("spinner"),
                .width = .{ .fixed = 56 },
                .height = .{ .fixed = 56 },
                .radius = .all(12),
                .background = .rgb(0x2b3142),
                .align_cross = .center,
                .padding = .all(6),
                .animation = &spinning,
            });
            ui.close(ui.open(.{ .width = .{ .fixed = 14 }, .height = .{ .fixed = 14 }, .radius = .all(7), .background = .rgb(0xf5a524) }));
            ui.close(spinner);
        }
        const panel = ui.open(.{
            .id = .named("panel"),
            .width = .{ .fixed = if (self.is_open) 320 else 0 },
            .height = .fill,
            .background = sheet,
            .opacity = if (self.is_open) 1 else 0,
            .clip = true,
            .transition = &slide,
        });
        defer ui.close(panel);
        const content = ui.open(.{ .width = .{ .fixed = 320 }, .padding = .all(28), .gap = 14 });
        defer ui.close(content);
        ui.write("Details", .{ .size = 24, .color = ink });
        ui.write("This panel slides open and fades in.", .{ .size = 16, .color = muted, .width = .fill, .wrap = .words });
        ui.write("Its frames lay the window out again and run no app code.", .{ .size = 16, .color = muted, .width = .fill, .wrap = .words });
    }
};
