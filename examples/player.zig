//! A video player from one call, `ui.videoPlayer`: the file named on the
//! command line, or `examples/video/clip.mp4` from the repository's root,
//! with zui's controls, which `examples/player.css` draws. Once the player
//! has the focus, Space plays and pauses, the arrows seek and set the
//! volume, and M mutes. A playing video runs no body for its picture.
//!
//! - `--sheet <file>` takes another sheet, such as
//!   `examples/player-cinema.css`, which floats the controls over the
//!   picture with no change to the Zig;
//! - `--plain` takes no sheet, and zui draws its own plain look;
//! - `--late` gives the window its sheet a second after it shows;
//! - `--sound` plays the sound through PipeWire and enables the volume;
//! - `--software` decodes on the processor where the GPU could;
//! - `--play` starts playing, and `--loop` plays again at each end;
//! - `--step` steps the seek bar once a second, as the controls do for a
//!   video of ten minutes or more.
//!
//! Without `-Dvideo` it plays 250 made-up pictures. It logs each run of the
//! window's body, and on close its wakes, frames and runs.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Player = zui.video.Player;

const sample = "examples/video/clip.mp4";
const default_sheet = "examples/player.css";

const keymap = zui.input.default_keymap ++ zui.slider.keymap ++ zui.video.controls.keymap;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var path: ?[]const u8 = null;
    var sheet_path: ?[]const u8 = default_sheet;
    var decodes_on_gpu = true;
    var plays = false;
    var loops = false;
    var steps = false;
    var sounds = false;
    var is_late = false;
    var index: usize = 1;
    while (index < args.len) : (index += 1) {
        const arg = args[index];
        if (std.mem.eql(u8, arg, "--software")) {
            decodes_on_gpu = false;
        } else if (std.mem.eql(u8, arg, "--play")) {
            plays = true;
        } else if (std.mem.eql(u8, arg, "--loop")) {
            loops = true;
        } else if (std.mem.eql(u8, arg, "--step")) {
            steps = true;
        } else if (std.mem.eql(u8, arg, "--sound")) {
            sounds = true;
        } else if (std.mem.eql(u8, arg, "--late")) {
            is_late = true;
        } else if (std.mem.eql(u8, arg, "--plain")) {
            sheet_path = null;
        } else if (std.mem.eql(u8, arg, "--sheet") and index + 1 < args.len) {
            index += 1;
            sheet_path = args[index];
        } else if (std.mem.startsWith(u8, arg, "--") or path != null) {
            std.process.fatal("usage: {s} [--sheet file.css | --plain] [--late] [--software] [--play] [--loop] [--step] [--sound] [file]", .{args[0]});
        } else {
            path = arg;
        }
    }

    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.player" });
    // After the player, whose decoder works on the device of the app's
    // renderer.
    defer app.deinit();
    const player = try open(init.gpa, init.io, path, decodes_on_gpu, sounds);
    defer player.destroy();
    if (loops) player.setLooping(true);
    if (plays) player.play();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes, {d} layouts; {d} pictures shown", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
        app.stats.layouts,
        player.stats.shown,
    });
    const window = try app.openWindow(Screen, .{ .player = player, .wakeups = &app.stats.wakeups, .steps = steps }, .{ .title = "zui player", .size = .{ .w = 720, .h = 480 }, .keymap = &keymap });
    if (is_late) {
        const shown = std.Io.Clock.awake.now(init.io);
        while (app.windows.items.len != 0 and shown.durationTo(std.Io.Clock.awake.now(init.io)).nanoseconds < std.time.ns_per_s) {
            try app.poll(.{ .duration = .{ .raw = .fromMilliseconds(50), .clock = .awake } });
        }
        if (app.windows.items.len == 0) return;
        std.log.info("the sheet comes after {d} frames", .{app.stats.frames});
    }
    if (sheet_path) |name| {
        const source = try std.Io.Dir.cwd().readFileAlloc(init.io, name, init.arena.allocator(), .limited(1 << 20));
        var diagnostics: zui.css.Diagnostics = .{};
        try window.content.setSheet(source, &diagnostics);
        // An error in the sheet drops what CSS drops for it, and the rest
        // styles the window.
        for (diagnostics.errors) |dropped| std.log.warn("{s}:{f}", .{ name, diagnostics.fmt(dropped) });
    }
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
        .label = .{ .app_id = "dev.zui.player" },
    });
}

/// The window: a page that the player fills.
const Screen = struct {
    /// How often the body ran to render.
    runs: u32 = 0,

    pub const Props = struct {
        player: *Player,
        /// How often the app has woken.
        wakeups: *const u64,
        /// Whether the seek bar steps once a second.
        steps: bool,
    };

    pub fn render(self: *Screen, ui: *zui.Ui, props: Props) !void {
        const player = props.player;
        // The page fills the window whatever the sheet says, and the
        // sheet colors and pads it.
        const page = ui.open(.{ .classes = &.{.named("page")}, .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.videoPlayer(player, .{ .id = .named("film"), .width = .fill, .height = .fill }, if (props.steps) .{ .glide_under = .zero } else .{});
        if (ui.mode != .render) return;
        self.runs += 1;
        const percent: u32 = @intFromFloat(@round(player.volume() * 100));
        std.log.info("body {d}: {t} at {d} ms, {s} {d}%, rate {d}, after {d} wakeups", .{
            self.runs,
            player.state,
            player.position().toMilliseconds(),
            if (player.sound == null) "no sound at" else if (player.isMuted()) "muted at" else "sound at",
            percent,
            player.rate(),
            props.wakeups.*,
        });
    }
};
