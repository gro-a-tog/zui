//! A video in a message of a chat, as a chat client lays one out: the
//! message is a view of its own, the player fills a frame there, its
//! controls float over the frame's foot as a dark bar that fades in under
//! the pointer and while the video is paused, and the message puts a tool
//! of its own in the frame's corner, over the bar's end. The tool is
//! raised in 3D, as a sheet that gives every press a depth raises it, and
//! CSS paints it over the bar, since the message declares it after the
//! player. A click on it reaches it, and the line under the frame counts
//! the clicks.
//!
//! The controls have the fullscreen part at their end. A click on it, or F
//! while the player has the focus, reaches the window's body as
//! `zui.video.controls.Fullscreen`, and the body then shows the same player
//! over the whole window, in a modal dialog on black, and asks for
//! fullscreen. The part then reads "Leave fullscreen" where the compositor
//! made the window fullscreen. The part, F and Escape bring the video back
//! to its message and the window out of fullscreen, and so does a
//! compositor that takes the window out of fullscreen.
//!
//! Under the message a text area takes text and pictures from the
//! clipboard. Ctrl+V pastes the best of what the clipboard holds, a
//! picture where it holds one, and Ctrl+Shift+V pastes its text alone
//! where it holds text, and else its picture. The line under the area
//! counts the pictures pasted and gives the length of the last.
//!
//! A build with `-Dvideo` plays `examples/video/hd.mp4`, so run it from
//! the repository's root. A build with no `-Dvideo` has no FFmpeg and
//! plays 250 made-up pictures, which Vulkan shows as black, as
//! `examples/player.zig` shows them. `--play` starts the video playing,
//! and it then loops.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;
const Player = zui.video.Player;
const controls = zui.video.controls;

const keymap = zui.input.default_keymap ++ zui.field.area_keymap ++ zui.slider.keymap ++ controls.keymap;

/// The parts of the player, in the message and over the whole window.
const parts = [_]controls.Part{ .play, .seek, .time, .fullscreen };

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var plays = false;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--play")) {
            plays = true;
        } else {
            std.process.fatal("usage: {s} [--play]", .{args[0]});
        }
    }

    var watch: Watch = .{};
    defer watch.deinit(init.gpa);
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.video-bar" });
    // After the player, whose pictures live on the app's renderer.
    defer app.deinit();
    const player = try open(init.gpa, init.io);
    defer player.destroy();
    if (plays) {
        player.setLooping(true);
        player.play();
    }
    const window = try app.openWindow(Screen, .{ .player = player, .watch = &watch, .gpa = init.gpa }, .{ .title = "Video bar", .size = .{ .w = 720, .h = 560 }, .keymap = &keymap });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    for (diagnostics.errors) |dropped| std.log.warn("sheet:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

const sample = "examples/video/hd.mp4";

fn open(gpa: Allocator, io: std.Io) !*Player {
    if (!zui.video.has_files) return Player.createMade(gpa, io, .{ .width = 320, .height = 180, .count = 250 });
    return Player.openPath(gpa, io, .cwd(), sample, .{ .label = .{ .app_id = "dev.zui.video-bar" } });
}

/// The page, the message's frame with its bar and its tool, the theater
/// over the whole window, and the text area.
const sheet =
    \\.page { box-sizing: border-box; padding: 20px; gap: 12px; background-color: #f4f4f5; color: #18181b; font-size: 15px; }
    \\.frame { position: relative; width: 480px; height: 270px; background-color: #000000; }
    \\.video-player { position: relative; width: 100%; height: 100%; background-color: #000000; }
    \\.video-picture { width: 100%; height: 100%; }
    \\.video-controls { position: absolute; right: 8px; bottom: 8px; left: 8px; box-sizing: border-box; width: auto; height: 38px; gap: 6px; padding: 0 50px 0 5px; border-radius: 10px; background-color: #27272a; color: #fafafa; font-size: 13px; opacity: 0; transition: opacity 250ms ease-out; }
    \\.frame:hover .video-controls, .stage:hover .video-controls, .video-controls:state(paused), .video-controls:state(ended) { opacity: 1; }
    \\.video-fullscreen:state(fullscreen) { background-color: #3f3f46; }
    \\.corner { position: absolute; right: 8px; bottom: 8px; }
    \\.tool { display: flex; align-items: center; justify-content: center; box-sizing: border-box; width: 38px; height: 38px; border-radius: 10px; background-color: #f59e0b; color: #18181b; font-size: 13px; cursor: pointer; transform: perspective(180px) translateZ(0); }
    \\.tool:hover { background-color: #fbbf24; }
    \\.playing { color: #fafafa; margin: auto; }
    \\.stage { box-sizing: border-box; width: 100%; height: 100%; padding: 0; border: 0; border-radius: 0; background-color: #000000; }
    \\.stage .video-controls { right: 24px; bottom: 24px; left: 24px; padding-right: 5px; }
    \\dialog::backdrop { background-color: #000000; }
;

/// What the window keeps between frames: whether the video shows over the
/// whole window, and the text area's text and what it last pasted.
const Watch = struct {
    /// The video shows over the whole window, as the fullscreen part asked.
    is_full: bool = false,
    /// The window went fullscreen since the video went over it, so that a
    /// compositor that takes it out brings the video back.
    was_window_full: bool = false,
    text: std.ArrayList(u8) = .empty,
    field: zui.edit.Field = .{},
    /// How many pictures pastes brought.
    pictures: u32 = 0,
    /// The length of the last picture a paste brought.
    picture_length: usize = 0,

    fn deinit(watch: *Watch, gpa: Allocator) void {
        watch.text.deinit(gpa);
    }

    /// Shows the video over the whole window and asks for fullscreen, or
    /// brings it back to its message and takes the window out.
    fn toggle(watch: *Watch, ui: *Ui) void {
        watch.is_full = !watch.is_full;
        watch.was_window_full = false;
        zui.windowing.setFullscreen(ui, watch.is_full);
    }
};

/// The window: the message, the text area and, while the video is over the
/// whole window, the theater.
const Screen = struct {
    pub const Props = struct { player: *Player, watch: *Watch, gpa: Allocator };

    pub fn render(_: *Screen, ui: *Ui, props: Props) !void {
        const watch = props.watch;
        if (ui.actionData(controls.Fullscreen)) |pressed| {
            if (pressed.player == props.player) watch.toggle(ui);
        }
        if (watch.is_full) {
            if (zui.windowing.state(ui).fullscreen) {
                watch.was_window_full = true;
            } else if (watch.was_window_full) {
                watch.is_full = false;
                watch.was_window_full = false;
            }
        }
        const page = ui.open(.{ .classes = &.{.named("page")}, .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.mount(Message, .{ .player = props.player, .is_full = watch.is_full }, .{ .id = .named("message") });
        const area = ui.textArea(.named("note"), &watch.field, .{
            .text = &watch.text,
            .gpa = props.gpa,
            .placeholder = "Paste here",
            .width = .{ .fixed = 480 },
            .pastes = .initMany(&.{ .text, .png }),
        });
        if (area.picture) |picture| {
            watch.pictures += 1;
            watch.picture_length = picture.bytes.len;
        }
        if (watch.pictures != 0) {
            ui.print("Pictures pasted: {d}, the last of {d} bytes", .{ watch.pictures, watch.picture_length }, .{});
        } else {
            ui.write("No picture pasted", .{});
        }
        if (watch.is_full) theater(ui, props);
    }

    /// The player over the whole window, on black, in a modal dialog that
    /// Escape closes.
    fn theater(ui: *Ui, props: Props) void {
        const dialog = ui.openModal(.{
            .id = .named("stage"),
            .width = .{ .percent = 1 },
            .height = .{ .percent = 1 },
            .position = .relative,
            .classes = &.{.named("stage")},
        }, .{ .name = "Video" });
        defer ui.close(dialog.node);
        if (dialog.was_cancelled) props.watch.toggle(ui);
        ui.videoPlayer(props.player, .{ .id = .named("film"), .width = .fill, .height = .fill }, .{ .parts = &parts });
    }
};

/// A message that holds the video: its frame, with the player and, in the
/// corner, a tool over the end of the player's bar, and a line that counts
/// the tool's clicks.
const Message = struct {
    clicks: u32 = 0,

    pub const Props = struct { player: *Player, is_full: bool };

    pub fn render(message: *Message, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .gap = 8 });
        defer ui.close(column);
        {
            const frame = ui.open(.{ .id = .named("frame"), .classes = &.{.named("frame")} });
            defer ui.close(frame);
            if (props.is_full) {
                const playing = ui.open(.{ .classes = &.{.named("playing")} });
                defer ui.close(playing);
                ui.write("Playing in fullscreen", .{});
            } else {
                ui.videoPlayer(props.player, .{ .id = .named("film"), .width = .fill, .height = .fill }, .{ .parts = &parts });
            }
            const corner = ui.open(.{ .id = .named("corner"), .classes = &.{.named("corner")} });
            defer ui.close(corner);
            const tool = ui.open(.{ .id = .named("tool"), .classes = &.{.named("tool")}, .clickable = true });
            defer ui.close(tool);
            ui.write("Pin", .{});
            ui.describe(tool, .{ .role = .button, .name = "Pin" });
            if (ui.wasClicked(tool)) message.clicks += 1;
        }
        ui.print("Clicks on the tool: {d}", .{message.clicks}, .{});
    }
};
