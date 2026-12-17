//! Opens one window that plays a video behind glass: a pane whose
//! `backdrop-filter` blurs the stripes of the page behind it, as the glass
//! of a chat client's shell does, holds the picture and a row of buttons.
//! A renderer draws the pane and everything in it into a texture of its
//! own before it composites it, so the picture plays inside an effect
//! group.
//!
//! The video is the file named on the command line, or
//! `examples/video/clip.mp4`. The example reads the whole file into memory
//! and plays it from there with `Player.openBytes`, as a program plays a
//! video it decrypted: the decoder reads the bytes where they are, seeks in
//! them as in a file, and nothing of them is written anywhere. The buttons
//! play and pause it, move it to the middle of the video and back to its
//! start, and a line under them says what the player was told last and
//! where it then was.
//!
//! A build with no `-Dvideo` has no FFmpeg, and the window then plays 100
//! made-up pictures, each two fields of color, and takes no file.
//!
//! `--play` starts playing at once. Each time the body runs it logs what
//! the line says.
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
    var plays = false;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--play")) {
            plays = true;
        } else if (std.mem.startsWith(u8, arg, "--") or path != null) {
            std.process.fatal("usage: {s} [--play] [file]", .{args[0]});
        } else {
            path = arg;
        }
    }

    // The bytes outlive the player, which reads them until it goes.
    const bytes: []const u8 = if (zui.video.has_files)
        try std.Io.Dir.cwd().readFileAlloc(init.io, path orelse sample, init.gpa, .unlimited)
    else if (path != null)
        std.process.fatal("this build has no -Dvideo, so it plays no file", .{})
    else
        &.{};
    defer init.gpa.free(bytes);

    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.glass-video" });
    // After the player, whose decoder works on the device of the app's
    // renderer.
    defer app.deinit();
    const player = if (zui.video.has_files)
        try Player.openBytes(init.gpa, init.io, bytes, .{})
    else
        try Player.createMade(init.gpa, init.io, .{ .width = 320, .height = 180, .count = 100 });
    defer player.destroy();
    if (plays) player.play();
    std.log.info("{d} bytes in memory, {d} ms long", .{ bytes.len, if (player.duration()) |whole| whole.toMilliseconds() else 0 });
    _ = try app.openWindow(Screen, .{ .player = player }, .{ .title = "zui glass video", .size = .{ .w = 640, .h = 480 } });
    try app.run();
}

const ink: Color = .rgb(0x0f172a);
const key: Color = .rgba(0xffffffcc);
const stripes = [_]zui.style.Background{.{ .image = .{ .linear = .{ .angle = 45, .repeating = true, .stops = &.{
    .{ .color = .rgb(0xf59e0b), .at = .pixels(0) },  .{ .color = .rgb(0xf59e0b), .at = .pixels(18) },
    .{ .color = .rgb(0x2563eb), .at = .pixels(18) }, .{ .color = .rgb(0x2563eb), .at = .pixels(36) },
} } } }};
const frost = [_]zui.style.Filter{.{ .blur = 10 }};

/// The window: the stripes, and the pane of glass with the video, the
/// buttons and the line.
const Screen = struct {
    /// What the player was told last.
    said: []const u8 = "opened",

    pub const Props = struct { player: *Player };

    pub fn render(self: *Screen, ui: *zui.Ui, props: Props) !void {
        const player = props.player;
        if (ui.wasWoken() and player.state == .ended) self.said = "ended";

        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(40), .backgrounds = &stripes });
        defer ui.close(root);
        const glass = ui.open(.{
            .id = .named("glass"),
            .padding = .all(16),
            .gap = 12,
            .radius = .all(16),
            .background = .rgba(0xffffff40),
            .backdrop_filter = &frost,
        });
        defer ui.close(glass);
        ui.video(player, .{ .width = .{ .fixed = 480 }, .height = .{ .fixed = 270 } }, .{ .fit = .contain });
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
            if (button(ui, "middle", "Middle")) {
                const whole = player.duration() orelse std.Io.Duration.fromSeconds(4);
                player.seek(.fromNanoseconds(@divFloor(whole.nanoseconds, 2)));
                self.said = "sought the middle";
            }
            if (button(ui, "start", "Start")) {
                player.seek(.zero);
                self.said = "sought the start";
            }
        }
        if (player.failed()) |err| {
            ui.print("the video failed: {t}", .{err}, .{ .color = ink, .size = 14 });
            return;
        }
        const place = player.position().toMilliseconds();
        std.log.info("{s} at {d} ms", .{ self.said, place });
        ui.print("{s} at {d} ms, from memory", .{ self.said, place }, .{ .color = ink, .size = 14 });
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
