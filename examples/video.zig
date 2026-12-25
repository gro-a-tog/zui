//! A window that plays a video: the file named on the command line, or
//! `examples/video/clip.mp4` from the repository's root, in a 640 by 360
//! box, with the example's own buttons to play, pause, seek, change speed
//! and loop. A playing video runs no body, since the window's clock shows
//! each picture. Without `-Dvideo` it plays 250 made-up pictures.
//!
//! - `--software` decodes on the processor where the GPU could;
//! - `--play` starts playing at once, `--loop` starts looping, and
//!   `--rate=2` starts at twice the file's rate, or the rate it names;
//! - `--round=80` rounds the corners of the box by that many pixels;
//! - `--sound` plays the sound through PipeWire, which the pictures then
//!   follow, and adds buttons for the volume; without it nothing reaches a
//!   sound daemon;
//! - `--probe` opens no window and says what the player makes of a file, as
//!   `video/probe.zig` describes.
//!
//! It logs each run of the body with the app's wakes, and on close its
//! wakes, frames, runs, and the pictures shown and dropped.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;
const Player = zui.video.Player;
const probe = @import("video/probe.zig");

const sample = "examples/video/clip.mp4";

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var path: ?[]const u8 = null;
    var decodes_on_gpu = true;
    var plays = false;
    var loops = false;
    var sounds = false;
    var rate: f32 = 1;
    var radius: f32 = 0;
    if (args.len > 1 and std.mem.eql(u8, args[1], "--probe")) {
        return probe.run(init.gpa, init.io, probe.parse(init.arena.allocator(), args[2..]));
    }
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--software")) {
            decodes_on_gpu = false;
        } else if (std.mem.eql(u8, arg, "--play")) {
            plays = true;
        } else if (std.mem.eql(u8, arg, "--loop")) {
            loops = true;
        } else if (std.mem.eql(u8, arg, "--sound")) {
            sounds = true;
        } else if (std.mem.cutPrefix(u8, arg, "--rate=")) |number| {
            rate = std.fmt.parseFloat(f32, number) catch std.process.fatal("{s} names no rate", .{arg});
        } else if (std.mem.cutPrefix(u8, arg, "--round=")) |number| {
            radius = std.fmt.parseFloat(f32, number) catch std.process.fatal("{s} names no radius", .{arg});
        } else if (std.mem.startsWith(u8, arg, "--") or path != null) {
            std.process.fatal("usage: {s} [--software] [--play] [--loop] [--sound] [--rate=number] [--round=pixels] [file]", .{args[0]});
        } else {
            path = arg;
        }
    }

    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.video" });
    // After the player, whose decoder works on the device of the app's
    // renderer.
    defer app.deinit();
    const player = try open(init.gpa, init.io, path, decodes_on_gpu, sounds);
    defer player.destroy();
    defer if (player.sound) |sound| {
        const stats = player.stats;
        std.log.info("sound: {d} reads found too little, {d} moments never read, {s}", .{
            sound.starved,
            sound.dropped,
            if (player.soundFailed() == null) "an output played it" else "nothing played it",
        });
        std.log.info("sound: the output took {d} us to make; the pictures waited {d} us for the sound over {d} starts; {d} words moved the clock by {d} us in all and {d} us at most; {d} pictures showed {d} us after their time in all and {d} us at most", .{
            stats.opening.toMicroseconds(),
            stats.held.toMicroseconds(),
            stats.flows,
            stats.words,
            stats.moved.toMicroseconds(),
            stats.moved_max.toMicroseconds(),
            stats.shown,
            stats.late.toMicroseconds(),
            stats.late_max.toMicroseconds(),
        });
        std.log.info("sound: the clock took another rate from the sound {d} times, and was {d} us from the sound's place then in all and {d} us at most", .{
            stats.turns,
            stats.turned.toMicroseconds(),
            stats.turned_max.toMicroseconds(),
        });
    };
    if (rate != 1) player.setRate(rate);
    if (loops) player.setLooping(true);
    if (plays) player.play();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes, {d} layouts; {d} pictures shown, {d} dropped, {d} stalls", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
        app.stats.layouts,
        player.stats.shown,
        player.stats.dropped,
        player.stats.stalls,
    });
    _ = try app.openWindow(Screen, .{ .player = player, .wakeups = &app.stats.wakeups, .radius = radius }, .{ .title = "zui video", .size = .{ .w = 680, .h = if (player.sound != null) 528 else 480 } });
    try app.run();
}

fn open(gpa: std.mem.Allocator, io: std.Io, path: ?[]const u8, decodes_on_gpu: bool, sounds: bool) !*Player {
    if (!zui.video.has_files) {
        if (path != null) std.process.fatal("this build has no -Dvideo, so it plays no file", .{});
        if (sounds) std.process.fatal("this build has no -Dvideo, so it plays no sound", .{});
        return Player.createMade(gpa, io, .{ .width = 320, .height = 180, .count = 250 });
    }
    return Player.openPath(gpa, io, .cwd(), path orelse sample, .{
        .decodes_on_gpu = decodes_on_gpu,
        .sound = if (sounds) .{} else null,
        .label = .{ .app_id = "dev.zui.video" },
    });
}

const page: Color = .rgb(0x14161a);
const stage: Color = .rgb(0x000000);
const key: Color = .rgb(0x2b2f36);
const ink: Color = .rgb(0xe6e9ef);

/// The window: the video, the buttons, and the line.
const Screen = struct {
    /// What the player was told last.
    said: []const u8 = "opened",
    /// How often the body ran, which the line shows.
    runs: u32 = 0,

    pub const Props = struct {
        player: *Player,
        /// How often the app has woken.
        wakeups: *const u64,
        /// The radius of the corners of the video's box.
        radius: f32,
    };

    const second: std.Io.Duration = .fromSeconds(1);

    /// The rates the speed button steps through, and what the button
    /// reads before the click that sets each.
    const speeds = [_]struct { rate: f32, label: []const u8 }{
        .{ .rate = 1, .label = "Once" },
        .{ .rate = 2, .label = "Twice" },
        .{ .rate = 0.5, .label = "Half" },
        .{ .rate = 4, .label = "Four times" },
        .{ .rate = 0.25, .label = "A quarter" },
    };

    /// The speed after the one of `rate`, and the first after the last or
    /// after a rate that is none of them.
    fn speedAfter(rate: f32) usize {
        for (speeds, 0..) |speed, index| {
            if (speed.rate == rate) return (index + 1) % speeds.len;
        }
        return 0;
    }

    pub fn render(self: *Screen, ui: *zui.Ui, props: Props) !void {
        const player = props.player;
        self.runs += 1;
        // The player wakes its view at the end, and when its sound finds
        // no output.
        if (ui.wasWoken()) self.said = if (player.state == .ended) "ended" else "lost its sound";

        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .gap = 12, .background = page });
        defer ui.close(root);
        ui.video(player, .{ .width = .{ .fixed = 640 }, .height = .{ .fixed = 360 }, .background = stage, .radius = .all(props.radius) }, .{ .fit = .contain });
        {
            const row = ui.open(.{ .direction = .row, .gap = 8 });
            defer ui.close(row);
            if (button(ui, "play", if (player.state == .playing) "Pause" else "Play")) {
                if (player.state == .playing) {
                    player.pause();
                    self.said = "paused";
                } else {
                    player.play();
                    self.said = "playing";
                }
            }
            if (button(ui, "back", "Back 1 s")) {
                player.seek(.fromNanoseconds(player.position().nanoseconds - second.nanoseconds));
                self.said = "moved back";
            }
            if (button(ui, "on", "On 1 s")) {
                player.seek(.fromNanoseconds(player.position().nanoseconds + second.nanoseconds));
                self.said = "moved on";
            }
            if (button(ui, "to", "To 2.5 s")) {
                player.seek(.fromMilliseconds(2500));
                self.said = "sought";
            }
            const next = speeds[speedAfter(player.rate())];
            if (button(ui, "speed", next.label)) {
                player.setRate(next.rate);
                self.said = "changed speed";
            }
            if (button(ui, "loop", if (player.is_looping) "No loop" else "Loop")) {
                player.setLooping(!player.is_looping);
                self.said = "changed looping";
            }
        }
        if (player.sound != null) {
            const row = ui.open(.{ .direction = .row, .gap = 8 });
            defer ui.close(row);
            if (button(ui, "mute", if (player.isMuted()) "Unmute" else "Mute")) {
                player.setMuted(!player.isMuted());
                self.said = if (player.isMuted()) "muted" else "unmuted";
            }
            if (button(ui, "quieter", "Quieter")) {
                player.setVolume(player.volume() - 0.25);
                self.said = "made quieter";
            }
            if (button(ui, "louder", "Louder")) {
                player.setVolume(player.volume() + 0.25);
                self.said = "made louder";
            }
        }
        if (player.failed()) |err| {
            ui.print("the video failed: {t}", .{err}, .{ .color = ink, .size = 14 });
            return;
        }
        const place = player.position().toMilliseconds();
        std.log.info("body {d}: {s} at {d} ms, after {d} wakeups", .{ self.runs, self.said, place, props.wakeups.* });
        const rate = player.rate();
        if (player.sound == null) {
            ui.print("{s} at {d} ms, body {d}, rate {d}", .{ self.said, place, self.runs, rate }, .{ .color = ink, .size = 14 });
            return;
        }
        const shown: i64 = if (player.showing()) |picture| picture.time.toMilliseconds() else -1;
        const percent: u32 = @intFromFloat(@round(player.volume() * 100));
        if (player.soundFailed()) |err| {
            std.log.info("sound {d}: the picture of {d} ms shows, and nothing plays the sound: {t}, at a rate of {d}", .{ self.runs, shown, err, rate });
            ui.print("{s} at {d} ms, body {d}, no sound: {t}, rate {d}", .{ self.said, place, self.runs, err, rate }, .{ .color = ink, .size = 14 });
            return;
        }
        const loudness: []const u8 = if (player.isMuted()) "muted at" else "sound at";
        std.log.info("sound {d}: the picture of {d} ms shows, {s} {d}%, at a rate of {d}", .{ self.runs, shown, loudness, percent, rate });
        ui.print("{s} at {d} ms, body {d}, {s} {d}%, rate {d}", .{ self.said, place, self.runs, loudness, percent, rate }, .{ .color = ink, .size = 14 });
    }
};

/// A box of 96 by 36 that reads `label`, and whether it was clicked.
fn button(ui: *zui.Ui, comptime name: []const u8, label: []const u8) bool {
    const node = ui.open(.{
        .id = .named(name),
        .width = .{ .fixed = 96 },
        .height = .{ .fixed = 36 },
        .radius = .all(6),
        .align_main = .center,
        .align_cross = .center,
        .background = key,
        .clickable = true,
        .cursor = .pointer,
    });
    defer ui.close(node);
    ui.write(label, .{ .color = ink, .size = 14 });
    return ui.wasClicked(node);
}
