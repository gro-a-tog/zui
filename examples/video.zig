//! Opens one window that plays a video: the file named on the command
//! line, or `examples/video/clip.mp4`, in a box of 640 by 360 that the
//! picture fits into whole, with a row of buttons under it that play and
//! pause it, move it a second back or on, move it to 2.5 seconds, play it
//! at twice the speed, and loop it. A line under the buttons says what the
//! player was told last and where it then was.
//!
//! The buttons are the example's own boxes: zui draws no controls for a
//! video. The line changes when a button is clicked and when the video
//! ends, and at no other time, since a playing video runs no body: the
//! window's clock shows each picture when its time comes.
//!
//! A build with no `-Dvideo` has no FFmpeg, and the window then plays 250
//! made-up pictures, each two fields of color, and takes no file.
//!
//! Each time the body runs it logs what the line says and how often the
//! app has woken until then, so the wakes between two clicks are the
//! difference of two lines. When the window closes the example logs how
//! often the app woke, how many frames it drew and how many bodies it ran,
//! and how many pictures the player showed and dropped. With a file it
//! also logs, when the first picture is decoded, whether the GPU or the
//! processor decodes it.
//!
//! `--software` decodes on the processor also where the GPU could,
//! `--play` starts playing at once, and `--loop` starts looping.
//!
//! `--sound` plays the file's sound through PipeWire, and the pictures
//! then follow the sound. The window gains a second row of buttons that
//! mute the sound and make it quieter or louder, the line says how loud
//! the sound is, or why nothing plays it, and each run of the body also
//! logs which picture shows. When the window closes the example logs how
//! often the output found less sound than it asked for. Without the flag
//! the example decodes no sound and reaches no sound daemon, so that
//! nothing plays where nobody asked for it.
//!
//! Run it from the repository's root, since it names its sample by the
//! path from there.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;
const Player = zui.video.Player;

const sample = "examples/video/clip.mp4";

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var path: ?[]const u8 = null;
    var decodes_on_gpu = true;
    var plays = false;
    var loops = false;
    var sounds = false;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--software")) {
            decodes_on_gpu = false;
        } else if (std.mem.eql(u8, arg, "--play")) {
            plays = true;
        } else if (std.mem.eql(u8, arg, "--loop")) {
            loops = true;
        } else if (std.mem.eql(u8, arg, "--sound")) {
            sounds = true;
        } else if (std.mem.startsWith(u8, arg, "--") or path != null) {
            std.process.fatal("usage: {s} [--software] [--play] [--loop] [--sound] [file]", .{args[0]});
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
    };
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
    _ = try app.openWindow(Screen, .{ .player = player, .wakeups = &app.stats.wakeups }, .{ .title = "zui video", .size = .{ .w = 680, .h = if (player.sound != null) 528 else 480 } });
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
    };

    const second: std.Io.Duration = .fromSeconds(1);

    pub fn render(self: *Screen, ui: *zui.Ui, props: Props) !void {
        const player = props.player;
        self.runs += 1;
        // The player wakes its view at the end, and when its sound finds
        // no output.
        if (ui.wasWoken()) self.said = if (player.state == .ended) "ended" else "lost its sound";

        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .gap = 12, .background = page });
        defer ui.close(root);
        ui.video(player, .{ .width = .{ .fixed = 640 }, .height = .{ .fixed = 360 }, .background = stage }, .{ .fit = .contain });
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
            if (button(ui, "speed", if (player.rate() == 1) "Twice" else "Once")) {
                player.setRate(if (player.rate() == 1) 2 else 1);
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
        if (player.sound == null) {
            ui.print("{s} at {d} ms, body {d}", .{ self.said, place, self.runs }, .{ .color = ink, .size = 14 });
            return;
        }
        const shown: i64 = if (player.showing()) |picture| picture.time.toMilliseconds() else -1;
        const percent: u32 = @intFromFloat(@round(player.volume() * 100));
        if (player.soundFailed()) |err| {
            std.log.info("sound {d}: the picture of {d} ms shows, and nothing plays the sound: {t}", .{ self.runs, shown, err });
            ui.print("{s} at {d} ms, body {d}, no sound: {t}", .{ self.said, place, self.runs, err }, .{ .color = ink, .size = 14 });
            return;
        }
        const loudness: []const u8 = if (player.isMuted()) "muted at" else "sound at";
        std.log.info("sound {d}: the picture of {d} ms shows, {s} {d}%", .{ self.runs, shown, loudness, percent });
        ui.print("{s} at {d} ms, body {d}, {s} {d}%", .{ self.said, place, self.runs, loudness, percent }, .{ .color = ink, .size = 14 });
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
