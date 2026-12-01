//! Opens one window with a label that reads how many seconds have passed
//! since it opened, and a dot under it that is lit in even seconds and dark
//! in odd ones.
//!
//! Nothing but a timer moves it. The view reads the window's clock to say
//! how long it has been, and asks to run again when the next whole second
//! since the window opened comes. The loop sleeps until then.
//!
//! When the window closes it logs how often the app woke, how many frames it
//! drew, and how many times a view's body ran.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.clock" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    _ = try app.openWindow(Clock, .{ .opened = std.Io.Clock.awake.now(init.io) }, .{ .title = "Clock" });
    try app.run();
}

const page: Color = .rgb(0x14161a);
const ink: Color = .rgb(0xe6e9ef);
const lit: Color = .rgb(0x30a46c);
const dark: Color = .rgb(0x2b2f36);

/// The window: the seconds, and the dot under them.
const Clock = struct {
    pub const Props = struct {
        /// When the window opened, on the awake clock that the app's timers
        /// count on.
        opened: std.Io.Timestamp,
    };

    const second: zui.Tape.Id = .named("second");

    pub fn render(_: *Clock, ui: *zui.Ui, props: Props) !void {
        const since = props.opened.durationTo(ui.now());
        const seconds = since.toSeconds();
        // A beat counted from the first frame would fall a fraction of a
        // second away from the window's opening, and the label would skip
        // a number whenever a wake came that fraction late.
        const into_second = @mod(since.nanoseconds, std.time.ns_per_s);
        ui.runAfter(second, .fromNanoseconds(std.time.ns_per_s - into_second));

        const root = ui.open(.{
            .width = .fill,
            .height = .fill,
            .align_main = .center,
            .align_cross = .center,
            .gap = 16,
            .background = page,
        });
        defer ui.close(root);
        ui.print("{d} {s}", .{ seconds, if (seconds == 1) "second" else "seconds" }, .{ .size = 32, .color = ink });
        ui.close(ui.open(.{
            .id = .named("dot"),
            .width = .{ .fixed = 24 },
            .height = .{ .fixed = 24 },
            .radius = .all(12),
            .background = if (@mod(seconds, 2) == 0) lit else dark,
        }));
    }
};
