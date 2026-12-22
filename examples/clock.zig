//! A label of the seconds since the window opened, over a dot lit in even
//! seconds that swells at a click, one step a frame. The view reads the
//! window's clock and asks to run again at the next whole second, so the
//! loop sleeps until then and the app wakes once a second. Each frame of
//! the swell asks for the next, as an animation does.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.clock" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} asked for the next, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.frame_requests,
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
    /// The steps of the swell still to come, none at rest.
    swell: u32 = 0,

    pub const Props = struct {
        /// When the window opened, on the awake clock that the app's timers
        /// count on.
        opened: std.Io.Timestamp,
    };

    const second: zui.Tape.Id = .named("second");
    const step: zui.Tape.Id = .named("step");
    /// How many frames a swell lasts.
    const swell_frames = 30;

    pub fn render(self: *Clock, ui: *zui.Ui, props: Props) !void {
        if (ui.isDue(step)) self.swell -|= 1;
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
        // The dot grows for the first half of the swell and shrinks back in
        // the second.
        const grown: f32 = @floatFromInt(@min(self.swell, swell_frames - self.swell));
        const size = 24 + (1.6 * grown);
        const dot = ui.open(.{
            .id = .named("dot"),
            .width = .{ .fixed = size },
            .height = .{ .fixed = size },
            .radius = .all(size / 2),
            .background = if (@mod(seconds, 2) == 0) lit else dark,
            .clickable = true,
            .cursor = .pointer,
        });
        ui.close(dot);
        if (ui.wasClicked(dot)) self.swell = swell_frames;
        if (self.swell != 0) ui.runNextFrame(step);
    }
};
