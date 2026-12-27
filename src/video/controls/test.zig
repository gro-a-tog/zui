//! Tests of a video player's controls through the whole frame, as a person
//! uses them. The players play made-up pictures, so the tests run in a
//! build with no FFmpeg, and a playing video runs by the window's clock.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const input = @import("../../input.zig");
const scene = @import("../../scene.zig");
const slider = @import("../../slider.zig");
const software = @import("../../software/root.zig");
const Harness = @import("../../testing.zig").Harness;
const TestBackend = @import("../../testing.zig").Backend;
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const video = @import("../../video.zig");
const Wake = @import("../../input/Wake.zig");
const WindowOf = @import("../../Window.zig").Window;
const controls = video.controls;
const Player = video.Player;
const Rect = geometry.Rect;
const Color = geometry.Color;

const test_keymap = input.default_keymap ++ slider.keymap ++ controls.keymap;

/// What the bodies around the controls counted.
const Log = struct {
    /// How often the body that declares the player ran to render.
    stage: u32 = 0,
    /// How often it ran for an event, which a timer of the controls is.
    stage_events: u32 = 0,
    /// How often the body of the view beside the player ran.
    beside: u32 = 0,
};

/// A view beside the player, which nothing of the player runs.
const Beside = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Beside, ui: *Ui, props: Props) !void {
        props.log.beside += 1;
        ui.write("Beside", .{});
    }
};

/// A page with a player and its controls, and a view beside them.
const Stage = struct {
    pub const Props = struct {
        player: *Player,
        log: *Log,
        options: *const controls.Options = &.{},
        /// Whether the page declares the picture itself and the controls
        /// alone under it.
        is_apart: bool = false,
    };

    pub fn render(_: *Stage, ui: *Ui, props: Props) !void {
        if (ui.mode == .render) props.log.stage += 1 else props.log.stage_events += 1;
        const page = ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.mount(Beside, .{ .log = props.log }, .{ .id = .named("beside") });
        if (props.is_apart) {
            ui.video(props.player, .{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 100 } }, .{});
            _ = ui.videoControls(props.player, .{ .id = .named("film"), .width = .fill }, props.options.*);
        } else {
            _ = ui.videoPlayer(props.player, .{ .id = .named("film"), .width = .fill, .height = .{ .fixed = 240 } }, props.options.*);
        }
    }
};

fn part(id: @import("../../Tape.zig").Id) Harness.Target {
    return .{ .id = id, .in = .named("film") };
}

const whole = part(controls.ids.player);
const picture = part(controls.ids.picture);
const bar = part(controls.ids.controls);
const play = part(controls.ids.play);
const seek = part(controls.ids.seek);
const mute = part(controls.ids.mute);
const volume = part(controls.ids.volume);
const speed = part(controls.ids.speed);
const seek_track: Harness.Target = .{ .id = slider.ids.track, .in = controls.ids.seek };
const seek_fill: Harness.Target = .{ .id = slider.ids.fill, .in = controls.ids.seek };
const volume_track: Harness.Target = .{ .id = slider.ids.track, .in = controls.ids.volume };
const volume_fill: Harness.Target = .{ .id = slider.ids.fill, .in = controls.ids.volume };

const window_size: geometry.Size = .{ .w = 640, .h = 300 };

fn rectOf(driver: *const Harness.Driver, target: Harness.Target) !Rect {
    return (try driver.find(target)).rect;
}

fn seconds(player: *const Player) f64 {
    return @as(f64, @floatFromInt(player.position().nanoseconds)) / std.time.ns_per_s;
}

/// A player of ten seconds of made-up pictures and no sound.
fn tenSeconds() !*Player {
    return Player.createMade(testing.allocator, testing.io, .{ .width = 40, .height = 20, .count = 250 });
}

/// Gives `player` a sound that nothing plays, for a test that never has
/// the player play: only a playing video opens an output. The caller takes
/// it back with `dropSound` before the player is destroyed.
fn lendSound(player: *Player) !void {
    player.sound = try video.Sound.create(testing.allocator, .{}, .{});
}

fn dropSound(player: *Player) void {
    player.sound.?.destroy(testing.allocator);
    player.sound = null;
}

test "a click on the play button plays and pauses, and so does a click on the picture, and one between the parts does neither" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size });

    try driver.click(play);
    try testing.expectEqual(.playing, player.state);
    try driver.click(play);
    try testing.expectEqual(.paused, player.state);
    try driver.click(picture);
    try testing.expectEqual(.playing, player.state);
    try driver.click(picture);
    try testing.expectEqual(.paused, player.state);

    // Between the play button and the seek bar, in the gap of the row.
    const button = try rectOf(driver, play);
    const row = try rectOf(driver, bar);
    try driver.clickAt(bar, .{ .x = button.x + button.w + 3 - row.x, .y = row.h / 2 });
    try testing.expectEqual(.paused, player.state);
    try testing.expectEqual(1, log.beside);
}

test "a click on the seek bar and a drag of its thumb seek, and the bar is filled up to the place" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size });

    const on = try rectOf(driver, seek_track);
    const root = try rectOf(driver, seek);
    try testing.expectEqual(0, (try rectOf(driver, seek_fill)).w);
    try driver.clickAt(seek, .{ .x = (on.x - root.x) + on.w * 0.75, .y = root.h / 2 });
    try testing.expectApproxEqAbs(7.5, seconds(player), 0.05);
    try testing.expectApproxEqAbs(on.w * 0.75, (try rectOf(driver, seek_fill)).w, 1);
    try driver.expectText("0:07");
    try driver.expectText("0:10");

    const thumb: Harness.Target = .{ .id = slider.ids.thumb, .in = controls.ids.seek };
    const held = (try driver.find(thumb)).center();
    try driver.act(&.{
        .{ .pointer_move = held },
        .{ .pointer_button = .{ .position = held, .button = .left, .pressed = true } },
    });
    try driver.moveTo(.{ .x = held.x - on.w * 0.25, .y = held.y });
    try testing.expectApproxEqAbs(5, seconds(player), 0.05);
    try driver.moveTo(.{ .x = held.x - on.w * 0.5, .y = held.y + 40 });
    try testing.expectApproxEqAbs(2.5, seconds(player), 0.05);
    try driver.release();
    try testing.expectApproxEqAbs(2.5, seconds(player), 0.05);
    try testing.expectEqual(.paused, player.state);
    try driver.expectText("0:02");
}

test "the mute button mutes, the volume sets how loud the sound is, and moving it lets a muted sound be heard" {
    const player = try tenSeconds();
    defer player.destroy();
    try lendSound(player);
    defer dropSound(player);
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size });

    const on = try rectOf(driver, volume_track);
    const root = try rectOf(driver, volume);
    try testing.expectEqual(on.w, (try rectOf(driver, volume_fill)).w);
    try driver.clickAt(volume, .{ .x = (on.x - root.x) + on.w * 0.5, .y = root.h / 2 });
    try testing.expectApproxEqAbs(0.5, player.volume(), 0.02);
    try testing.expectApproxEqAbs(@as(f32, 0.5), player.sound.?.gain, 0.02);

    try driver.click(mute);
    try testing.expect(player.isMuted());
    try testing.expectEqual(0, player.sound.?.gain);
    try testing.expectEqual(0, (try rectOf(driver, volume_fill)).w);
    try testing.expectApproxEqAbs(0.5, player.volume(), 0.02);
    try driver.click(mute);
    try testing.expect(!player.isMuted());
    try testing.expectApproxEqAbs(on.w * 0.5, (try rectOf(driver, volume_fill)).w, 1);

    try driver.click(mute);
    try driver.clickAt(volume, .{ .x = (on.x - root.x) + on.w * 0.25, .y = root.h / 2 });
    try testing.expect(!player.isMuted());
    try testing.expectApproxEqAbs(0.25, player.volume(), 0.02);
}

test "a video with no sound has a disabled mute button and a disabled volume" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size });

    try driver.click(mute);
    try testing.expect(!player.isMuted());
    const root = try rectOf(driver, volume);
    try driver.clickAt(volume, .{ .x = root.w / 2, .y = root.h / 2 });
    try testing.expectEqual(1, player.volume());
    try testing.expectError(error.NotFocusable, driver.focus(mute));
    try testing.expectError(error.NotFocusable, driver.focus(volume));
}

test "the speed button steps the player through the rates and reads the rate" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size });

    try driver.expectText("1×");
    for ([_]f32{ 1.25, 1.5, 2, 0.5, 0.75, 1 }) |rate| {
        try driver.click(speed);
        try testing.expectEqual(rate, player.rate());
    }
    try driver.click(speed);
    try driver.expectText("1.25×");

    const own: controls.Options = .{ .rates = &.{ 1, 3 } };
    const other = try tenSeconds();
    defer other.destroy();
    other.setRate(0.25);
    const second = try harness.openWindow(Stage, .{ .player = other, .log = &log, .options = &own }, .{ .size = window_size });
    try second.expectText("0.25×");
    try second.click(speed);
    try testing.expectEqual(1, other.rate());
    try second.click(speed);
    try testing.expectEqual(3, other.rate());
}

test "Space plays and pauses, the arrows seek and set the volume, and M mutes, while the player or a button has the focus" {
    const player = try tenSeconds();
    defer player.destroy();
    try lendSound(player);
    defer dropSound(player);
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size });

    try driver.key("right");
    try driver.key("m");
    try testing.expectEqual(0, seconds(player));
    try testing.expect(!player.isMuted());

    try driver.focus(whole);
    try driver.key("right");
    try testing.expectApproxEqAbs(5, seconds(player), 0.001);
    try driver.key("right");
    try driver.key("right");
    try testing.expectApproxEqAbs(10, seconds(player), 0.001);
    try driver.key("left");
    try testing.expectApproxEqAbs(5, seconds(player), 0.001);
    try driver.key("left");
    try driver.key("left");
    try testing.expectEqual(0, seconds(player));

    try driver.key("down");
    try testing.expectApproxEqAbs(0.9, player.volume(), 0.001);
    try driver.key("m");
    try testing.expect(player.isMuted());
    try driver.key("m");
    try testing.expect(!player.isMuted());
    try driver.key("m");
    try driver.key("up");
    try testing.expect(!player.isMuted());
    try testing.expectApproxEqAbs(1, player.volume(), 0.001);

    try driver.focus(speed);
    try driver.key("right");
    try testing.expectApproxEqAbs(5, seconds(player), 0.001);
    try driver.key("m");
    try testing.expect(player.isMuted());
    try driver.key("m");

    try driver.focus(volume);
    try driver.key("left");
    try testing.expectApproxEqAbs(0.9, player.volume(), 0.001);
    try testing.expectApproxEqAbs(5, seconds(player), 0.001);
    try driver.focus(seek);
    try driver.key("up");
    try testing.expectApproxEqAbs(10, seconds(player), 0.001);
    try driver.key("home");
    try testing.expectEqual(0, seconds(player));
    try testing.expectApproxEqAbs(0.9, player.volume(), 0.001);
    try testing.expectEqual(.paused, player.state);
}

test "Space plays and pauses a focused player, and Enter presses the focused button" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size });

    try driver.focus(whole);
    try driver.key("space");
    try testing.expectEqual(.playing, player.state);
    try driver.key("space");
    try testing.expectEqual(.paused, player.state);
    try driver.focus(speed);
    try driver.key("space");
    try testing.expectEqual(.playing, player.state);
    try testing.expectEqual(1, player.rate());
    try driver.key("enter");
    try testing.expectEqual(1.25, player.rate());
    try driver.focus(play);
    try driver.key("enter");
    try testing.expectEqual(.paused, player.state);
}

/// A button that starts the player and gives its place to it, with the focus.
const Poster = struct {
    is_open: bool = false,

    pub const Props = struct { player: *Player, is_apart: bool };

    pub fn render(poster: *Poster, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        var was_opened = false;
        if (!poster.is_open) {
            const button = ui.open(.{ .id = .named("poster"), .width = .{ .fixed = 200 }, .height = .{ .fixed = 100 }, .clickable = true, .focusable = true });
            ui.close(button);
            was_opened = ui.wasClicked(button);
            if (was_opened) {
                poster.is_open = true;
                props.player.play();
            }
        }
        if (!poster.is_open) return;
        const film = if (props.is_apart)
            ui.videoControls(props.player, .{ .id = .named("film"), .width = .fill }, .{})
        else
            ui.videoPlayer(props.player, .{ .id = .named("film"), .width = .fill, .height = .{ .fixed = 240 } }, .{});
        if (was_opened) ui.focus(film);
    }
};

test "a player, or its controls alone, that a button gives its place and the focus takes the keys at once" {
    for ([_]bool{ false, true }) |is_apart| {
        const player = try tenSeconds();
        defer player.destroy();
        var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
        defer harness.deinit();
        const driver = try harness.openWindow(Poster, .{ .player = player, .is_apart = is_apart }, .{ .size = window_size });

        try driver.click(.{ .id = .named("poster") });
        try testing.expectEqual(.playing, player.state);
        try testing.expect(try driver.isFocused(if (is_apart) play else whole));
        try driver.key("space");
        try testing.expectEqual(.paused, player.state);
    }
}

test "controls declared apart from the picture take the pointer, and the keys while one of their parts has the focus" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log, .is_apart = true }, .{ .size = window_size });

    try testing.expectError(error.TargetNotFound, driver.find(whole));
    try driver.click(play);
    try testing.expectEqual(.playing, player.state);
    try driver.focus(play);
    try driver.key("space");
    try testing.expectEqual(.paused, player.state);
    try driver.key("right");
    try testing.expectApproxEqAbs(5, seconds(player), 0.001);
}

test "the control set has the parts its options name, in their order" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const few: controls.Options = .{ .parts = &.{ .time, .play } };
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log, .options = &few }, .{ .size = window_size });
    const clock = try rectOf(driver, part(controls.ids.time));
    const button = try rectOf(driver, play);
    try testing.expect(clock.x + clock.w <= button.x);
    for ([_]Harness.Target{ seek, mute, volume, speed }) |left_out| {
        try testing.expectError(error.TargetNotFound, driver.find(left_out));
    }
}

/// A sheet that colors the controls by the states of the player, hides
/// the speed button, and lays the controls over the foot of the picture.
const state_sheet =
    \\.video-player { position: relative; width: 100%; height: 100%; }
    \\.video-picture { width: 100%; height: 100%; }
    \\.video-controls { position: absolute; left: 0; right: 0; bottom: 0; display: flex; flex-direction: row; height: 40px; background-color: #101010; }
    \\.video-controls:state(playing) { background-color: #00ff00; }
    \\.video-controls:state(ended) { background-color: #ff0000; }
    \\.video-controls:state(muted) { background-color: #0000ff; }
    \\.video-play { width: 40px; height: 40px; background-color: #303030; color: #ffffff; font-size: 20px; }
    \\.video-player:state(paused) .video-play { background-color: #404040; }
    \\.video-player:state(ended) .video-play { background-color: #ff0000; }
    \\.video-play:hover { background-color: #505050; }
    \\.video-mute { width: 40px; height: 40px; }
    \\.video-mute:disabled { background-color: #606060; }
    \\.video-controls:state(silent) .video-volume { display: none; }
    \\.video-speed { display: none; }
    \\.video-seek { display: flex; flex: 1 1 0; height: 40px; }
    \\.video-seek .slider-track { width: 100%; height: 100%; }
    \\.video-seek .slider-fill { height: 100%; background-color: #ffff00; }
    \\
;

/// The same, with controls that show while the pointer is over the player.
const fade_sheet = state_sheet ++
    \\.video-controls { opacity: 0; transition: opacity 200ms linear; }
    \\.video-player:hover .video-controls { opacity: 1; }
    \\
;

fn colorOf(driver: *const Harness.Driver, rect: Rect) !?Color {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var found: ?Color = null;
    for (records) |record| {
        if (record.kind != .quad) continue;
        if (record.rect.x == rect.x and record.rect.y == rect.y and record.rect.w == rect.w and record.rect.h == rect.h) found = record.color;
    }
    return found;
}

test "a sheet styles each part by its class and the player's states, hides a part, and lays the controls over the picture" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size, .sheet = state_sheet });

    const shown = try rectOf(driver, picture);
    const row = try rectOf(driver, bar);
    try testing.expectEqual(Rect{ .x = 0, .y = shown.y, .w = 640, .h = 240 }, shown);
    try testing.expectEqual(Rect{ .x = 0, .y = shown.y + 200, .w = 640, .h = 40 }, row);
    try testing.expectEqual(Color.rgb(0x101010), (try colorOf(driver, row)).?);
    try testing.expectEqual(Color.rgb(0x404040), (try colorOf(driver, try rectOf(driver, play))).?);
    try testing.expectEqual(Color.rgb(0x606060), (try colorOf(driver, try rectOf(driver, mute))).?);
    try testing.expectEqual(0, (try rectOf(driver, volume)).w);
    try testing.expectEqual(0, (try rectOf(driver, speed)).w);
    try testing.expect(try hasGlyph(driver, try rectOf(driver, play), 20));

    try driver.click(play);
    try testing.expectEqual(Color.rgb(0x00ff00), (try colorOf(driver, row)).?);
    try testing.expectEqual(Color.rgb(0x505050), (try colorOf(driver, try rectOf(driver, play))).?);
    try driver.click(play);
    player.setMuted(true);
    driver.window.invalidate();
    try driver.settle();
    try testing.expectEqual(Color.rgb(0x0000ff), (try colorOf(driver, row)).?);
}

/// Whether a record that draws a glyph `size` tall lies inside `rect`.
fn hasGlyph(driver: *const Harness.Driver, rect: Rect, size: f32) !bool {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (record.kind == .quad) continue;
        if (record.rect.h != size) continue;
        if (record.rect.x >= rect.x and record.rect.y >= rect.y and record.rect.x + record.rect.w <= rect.x + rect.w and record.rect.y + record.rect.h <= rect.y + rect.h) return true;
    }
    return false;
}

test "controls that a sheet shows while the pointer is over the player fade in and out with no body run" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size, .sheet = fade_sheet });
    const stage_runs = log.stage;

    try testing.expectEqual(0, try opacityOf(driver, bar));
    const middle = (try driver.find(picture)).center();
    try driver.moveTo(middle);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try harness.advance(.fromMilliseconds(100));
    try testing.expectApproxEqAbs(0.5, try opacityOf(driver, bar), 0.01);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(1, try opacityOf(driver, bar));

    try driver.moveTo(.{ .x = middle.x, .y = 290 });
    try harness.advance(.fromMilliseconds(200));
    try testing.expectEqual(0, try opacityOf(driver, bar));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(stage_runs, log.stage);
}

/// The same, with controls that show while a key gave a part of the player
/// the focus, by `:has()` around `:focus-visible`.
const key_focus_sheet = state_sheet ++
    \\.video-controls { opacity: 0; }
    \\.video-player:has(:focus-visible) .video-controls { opacity: 1; }
    \\
;

test "controls that a sheet shows under :has(:focus-visible) show while a key gave a part the focus and hide once a click gives it, with no body run for the focus" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size, .sheet = key_focus_sheet });
    try testing.expectEqual(0, try opacityOf(driver, bar));

    try driver.key("tab");
    try testing.expect(try driver.isFocused(whole));
    try testing.expectEqual(0, try opacityOf(driver, bar));
    const stage_runs = log.stage;
    for ([_]Harness.Target{ play, seek }) |focused| {
        try driver.key("tab");
        try testing.expect(try driver.isFocused(focused));
        try testing.expectEqual(1, try opacityOf(driver, bar));
        try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    }
    try testing.expectEqual(stage_runs, log.stage);

    try driver.click(play);
    try testing.expect(try driver.isFocused(play));
    try testing.expectEqual(.playing, player.state);
    try testing.expectEqual(0, try opacityOf(driver, bar));
    // A key shows the focus the click gave, as WebKit shows it.
    try driver.key("space");
    try testing.expectEqual(.paused, player.state);
    try testing.expectEqual(1, try opacityOf(driver, bar));

    try driver.key("tab");
    try testing.expect(try driver.isFocused(seek));
    try testing.expectEqual(1, try opacityOf(driver, bar));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try driver.key("shift+tab");
    try driver.key("shift+tab");
    try testing.expect(try driver.isFocused(whole));
    try testing.expectEqual(0, try opacityOf(driver, bar));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
}

/// How much of the element shows: the alpha of its background's record, as
/// far as the groups around it show it.
fn opacityOf(driver: *const Harness.Driver, target: Harness.Target) !f32 {
    const rect = try rectOf(driver, target);
    const placed = try driver.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    var found: ?f32 = null;
    for (placed) |drawn| {
        if (drawn.record.kind != .quad or !std.meta.eql(drawn.record.rect, rect)) continue;
        if (drawn.record.groupOf() != null) continue;
        found = drawn.opacity * @as(f32, @floatFromInt(drawn.record.color.a)) / 255;
    }
    return found orelse error.TargetNotFound;
}

/// The records a window draws that show.
fn visibleRecords(driver: *const Harness.Driver) ![]scene.Record {
    const records = try driver.records(testing.allocator);
    var kept: usize = 0;
    for (records) |record| {
        if (record.color.a == 0 and record.border_color.a == 0) continue;
        records[kept] = record;
        kept += 1;
    }
    return testing.allocator.realloc(records, kept);
}

test "controls in a window with no sheet look as zui's sheet draws them" {
    for ([_]bool{ false, true }) |has_sound| {
        // A player shows in one window, so each window has its own.
        var players: [2]*Player = undefined;
        for (&players) |*player| {
            player.* = try tenSeconds();
            if (has_sound) try lendSound(player.*);
            player.*.seek(.fromSeconds(4));
            player.*.setVolume(0.5);
        }
        defer for (players) |player| {
            if (has_sound) dropSound(player);
            player.destroy();
        };
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var log: Log = .{};
        const plain = try harness.openWindow(Stage, .{ .player = players[0], .log = &log }, .{ .size = window_size });
        // A sheet that says nothing leaves the controls to their look.
        const sheeted = try harness.openWindow(Stage, .{ .player = players[1], .log = &log }, .{ .size = window_size, .sheet = "" });
        const drawn = try visibleRecords(plain);
        defer testing.allocator.free(drawn);
        const styled = try visibleRecords(sheeted);
        defer testing.allocator.free(styled);
        try testing.expectEqual(drawn.len, styled.len);
        for (drawn, styled) |one, other| try testing.expectEqual(one, other);
        try testing.expect(drawn.len >= 12);
    }
}

test "controls whose window gets its sheet after its first frame, then another and then none, are drawn as those of a window that started so" {
    // Each is what a program might give: the parts restyled, one rule
    // over zui's look, no sheet, and zui's old names in front of a rule.
    const sheets = [_]?[]const u8{
        state_sheet,
        ".video-play { background-color: #00ff00; }",
        null,
        slider.sheet ++ controls.sheet ++ ".video-seek .slider-fill { background-color: #ffff00; }",
        state_sheet,
        "",
    };
    // A player shows in one window, so each window has its own.
    var players: [sheets.len + 1]*Player = undefined;
    for (&players) |*player| {
        player.* = try tenSeconds();
        player.*.seek(.fromSeconds(4));
    }
    defer for (players) |player| player.destroy();
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var log: Log = .{};
    const late = try harness.openWindow(Stage, .{ .player = players[0], .log = &log }, .{ .size = window_size });
    for (sheets, players[1..]) |sheet, player| {
        try late.window.core.setSheet(sheet, null);
        try late.window.frame();
        try late.settle();
        const fresh = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size, .sheet = sheet });
        const drawn = try late.records(testing.allocator);
        defer testing.allocator.free(drawn);
        const wanted = try fresh.records(testing.allocator);
        defer testing.allocator.free(wanted);
        try testing.expectEqual(wanted.len, drawn.len);
        for (wanted, drawn) |one, other| {
            // A glyph is where each window's atlas put it, and the late
            // window has drawn glyphs that the fresh one never did.
            var same_place = other;
            if (one.kind == .glyph or one.kind == .image) same_place.a[0..2].* = one.a[0..2].*;
            try testing.expectEqual(one, same_place);
        }
    }
}

test "a tool that reads the window is told each control's role and name, and the place in the seek bar's" {
    const player = try tenSeconds();
    defer player.destroy();
    try lendSound(player);
    defer dropSound(player);
    player.seek(.fromSeconds(4));
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size });
    try driver.enableAccessibility();
    _ = try driver.findAccessible(.{ .role = .group, .name = "Video player" });
    _ = try driver.findAccessible(.{ .role = .toolbar, .name = "Video controls" });
    _ = try driver.findAccessible(.{ .role = .button, .name = "Play" });
    _ = try driver.findAccessible(.{ .role = .slider, .name = "Seek, 0:04 of 0:10" });
    _ = try driver.findAccessible(.{ .role = .button, .name = "Mute" });
    _ = try driver.findAccessible(.{ .role = .slider, .name = "Volume, 100 percent" });
    _ = try driver.findAccessible(.{ .role = .button, .name = "Speed, 1 times" });

    try driver.invoke(.{ .role = .button, .name = "Mute" }, .click);
    try testing.expect(player.isMuted());
    _ = try driver.findAccessible(.{ .role = .button, .name = "Unmute" });
    _ = try driver.findAccessible(.{ .role = .slider, .name = "Volume, 0 percent" });
    try driver.invoke(.{ .role = .button, .name = "Speed, 1 times" }, .click);
    _ = try driver.findAccessible(.{ .role = .button, .name = "Speed, 1.25 times" });
}

test "ten seconds of playing run no body: the time turns each second and the seek bar moves between, with no body" {
    const player = try Player.createMade(testing.allocator, testing.io, .{ .width = 40, .height = 20, .count = 500 });
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size });
    const on = try rectOf(driver, seek_track);

    try testing.expectEqual(@as(?Io.Timestamp, null), driver.window.nextDeadline());
    try testing.expect(!driver.window.hasFrameTimers());
    try harness.advance(.fromSeconds(10));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);

    try driver.click(play);
    // The frame after the click starts the video's clock.
    try harness.advance(.zero);
    const stage_runs = log.stage;
    const stage_events = log.stage_events;
    var bodies: u32 = 0;
    var text_buffer: [8]u8 = undefined;
    // A frame each 40 milliseconds, as a screen of 25 hertz takes them.
    for (1..251) |frame| {
        try harness.advance(.fromMilliseconds(40));
        bodies += driver.lastFrame().stats.views_rendered;
        if (frame % 25 != 12) continue;
        // The fill's motion moves a width, so each frame lays out the page's
        // tape, and the controls' twice: as the page measures them and in their
        // slot.
        try testing.expectEqual(3, driver.lastFrame().stats.layouts);
        const place: f32 = @floatCast(seconds(player));
        try testing.expectApproxEqAbs(@as(f32, @floatFromInt(frame)) * 0.04, place, 0.001);
        try driver.expectText(try std.mem.print(&text_buffer, "0:{d:0>2}", .{frame / 25}));
        try testing.expectApproxEqAbs(on.w * place / 20, (try rectOf(driver, seek_fill)).w, 1.5);
    }
    try testing.expectEqual(0, bodies);
    try testing.expectEqual(stage_runs, log.stage);
    try testing.expectEqual(stage_events, log.stage_events);
    try testing.expectEqual(1, log.beside);
    try driver.expectText("0:10");

    player.setRate(2);
    driver.window.invalidate();
    try driver.settle();
    // The frame after it gives the clock the rate.
    try harness.advance(.zero);
    bodies = 0;
    for (0..50) |_| {
        try harness.advance(.fromMilliseconds(40));
        bodies += driver.lastFrame().stats.views_rendered;
    }
    try testing.expectEqual(0, bodies);
    try testing.expectApproxEqAbs(14, seconds(player), 0.1);
    try driver.expectText("0:14");
    try testing.expectApproxEqAbs(on.w * 14 / 20, (try rectOf(driver, seek_fill)).w, 1.5);

    try driver.click(play);
    try harness.advance(.fromMilliseconds(40));
    try testing.expectEqual(@as(?Io.Timestamp, null), driver.window.nextDeadline());
    try testing.expect(!driver.window.hasFrameTimers());
    const fill = (try rectOf(driver, seek_fill)).w;
    try harness.advance(.fromSeconds(10));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(fill, (try rectOf(driver, seek_fill)).w);
    try testing.expectEqual(1, log.beside);
}

test "a paused player stays where the click that paused it drew it, however late the next frame comes" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size });
    try driver.click(play);
    try harness.advance(.zero);
    for (0..24) |_| try harness.advance(.fromMilliseconds(40));
    try driver.click(play);
    try driver.expectText("0:00");
    const fill = (try rectOf(driver, seek_fill)).w;
    const place = seconds(player);

    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(place, seconds(player));
    driver.window.invalidate();
    try driver.settle();
    try driver.expectText("0:00");
    try testing.expectEqual(fill, (try rectOf(driver, seek_fill)).w);
}

test "a window that a tool reads runs the controls' body once a second, and the body around it, so that the seek bar's name says the place" {
    const player = try Player.createMade(testing.allocator, testing.io, .{ .width = 40, .height = 20, .count = 500 });
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size });
    try driver.enableAccessibility();
    try driver.click(play);
    try harness.advance(.zero);
    const stage_events = log.stage_events;
    const beside = log.beside;
    var frames_with_bodies: u32 = 0;
    for (0..50) |_| {
        try harness.advance(.fromMilliseconds(40));
        if (driver.lastFrame().stats.views_rendered != 0) frames_with_bodies += 1;
    }
    // Each runs for the timer, as for any event, and then to render.
    try testing.expectEqual(2, frames_with_bodies);
    try testing.expectEqual(stage_events + 2, log.stage_events);
    _ = try driver.findAccessible(.{ .role = .slider, .name = "Seek, 0:02 of 0:20" });
    try testing.expectEqual(beside, log.beside);
}

test "a video that takes longer than `Options.glide_under` steps its seek bar once a second, with the time" {
    const player = try Player.createMade(testing.allocator, testing.io, .{ .width = 40, .height = 20, .count = 500 });
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const options: controls.Options = .{ .glide_under = .fromSeconds(20) };
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log, .options = &options }, .{ .size = window_size });
    const on = try rectOf(driver, seek_track);

    try driver.click(play);
    try harness.advance(.zero);
    for (0..12) |_| try harness.advance(.fromMilliseconds(40));
    // Half way through the first second the bar is where the last body
    // put it, at the start.
    try testing.expectApproxEqAbs(0.48, seconds(player), 0.001);
    try testing.expectApproxEqAbs(0, (try rectOf(driver, seek_fill)).w, 0.5);
    for (0..14) |_| try harness.advance(.fromMilliseconds(40));
    try driver.expectText("0:01");
    try testing.expectApproxEqAbs(on.w / 20, (try rectOf(driver, seek_fill)).w, 0.5);
    for (0..12) |_| try harness.advance(.fromMilliseconds(40));
    try testing.expectApproxEqAbs(on.w / 20, (try rectOf(driver, seek_fill)).w, 0.5);

    // At twice the rate the video plays through in ten seconds, which is
    // less, and the bar runs with it.
    player.setRate(2);
    driver.window.invalidate();
    try driver.settle();
    try harness.advance(.zero);
    const from: f32 = @floatCast(seconds(player));
    for (0..5) |_| try harness.advance(.fromMilliseconds(40));
    try testing.expectApproxEqAbs(on.w * (from + 0.4) / 20, (try rectOf(driver, seek_fill)).w, 1.5);
}

test "a playing player's frames allocate nothing, the turns of the seconds among them, once the window has drawn each time it shows" {
    const player = try Player.createMade(testing.allocator, testing.io, .{ .width = 40, .height = 20, .count = 500 });
    defer player.destroy();
    var log: Log = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Stage, .{ .player = player, .log = &log }, .{ .size = window_size });
    try driver.click(play);
    try harness.advance(.zero);
    // A text the window never drew is shaped once and kept, as any text
    // is, so the first five seconds warm the five times they show.
    for (0..2) |round| {
        const before = harness.counter.allocated_bytes;
        const runs = log.stage;
        for (0..125) |_| try harness.advance(.fromMilliseconds(40));
        try driver.expectText("0:05");
        try testing.expectEqual(runs, log.stage);
        if (round == 1) try testing.expectEqual(before, harness.counter.allocated_bytes);
        player.seek(.zero);
        driver.window.invalidate();
        try driver.settle();
        try harness.advance(.zero);
    }
}

/// A window that the software renderer draws, which asks the player for
/// pictures, so that the video reaches its end.
const DrawnWindow = WindowOf(struct {
    pub const Platform = TestBackend.Platform;
    pub const Renderer = software.Renderer;
    pub const Text = TestBackend.Text;
});

/// Whether a pixel of column `x` of the window has the color.
fn columnHas(renderer: *const software.Renderer, x: usize, color: [3]u8) bool {
    for (0..renderer.size[1]) |y| {
        const pixel = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
        if (std.mem.eql(u8, pixel[0..3], &color)) return true;
    }
    return false;
}

fn at(milliseconds: i64) Io.Timestamp {
    return .fromNanoseconds(milliseconds * std.time.ns_per_ms);
}

var notified: std.atomic.Value(u32) = .init(0);

fn notify(_: *Wake, _: Io) void {
    _ = notified.fetchAdd(1, .monotonic);
}

/// What the platform does when it takes a frame at `now`.
fn frameAt(window: anytype, now: Io.Timestamp) !void {
    try window.runTimers(now);
    try window.runFrameTimers();
    if (window.needsFrame()) try window.frame();
}

test "the end of the video runs the controls' body, which shows the state and waits for nothing more" {
    const gpa = testing.allocator;
    const io = testing.io;
    const player = try Player.createMade(gpa, io, .{ .width = 40, .height = 20, .count = 5 });
    defer player.destroy();
    var log: Log = .{};
    var queue: Wake = .init(notify);
    var window: DrawnWindow = try .init(gpa, io, Stage, .{ .player = player, .log = &log }, .{ .size = .{ .w = 300, .h = 300 }, .background = .rgb(0xffffff), .wake = &queue, .sheet = state_sheet });
    defer window.deinit();
    try frameAt(&window, at(0));
    // The play button is the first of the row and 40 wide, and the sheet
    // colors it by the player's state.
    try testing.expect(columnHas(&window.renderer, 37, .{ 0x40, 0x40, 0x40 }));
    player.play();
    window.invalidate();
    var tokens: [Wake.capacity]Wake.Token = undefined;
    var now: i64 = 0;
    while (now < 400) : (now += 20) {
        player.waitQueued(1);
        try frameAt(&window, at(now));
        if (now == 100) try testing.expect(columnHas(&window.renderer, 37, .{ 0x30, 0x30, 0x30 }));
        try window.wake(queue.drain(io, &tokens));
    }
    try frameAt(&window, at(now));
    try testing.expectEqual(.ended, player.state);
    try testing.expect(columnHas(&window.renderer, 37, .{ 0xff, 0x00, 0x00 }));
    try testing.expect(!columnHas(&window.renderer, 37, .{ 0x30, 0x30, 0x30 }));
    try testing.expectEqual(1, log.beside);
    try testing.expectEqual(@as(?Io.Timestamp, null), window.nextDeadline());
    try testing.expect(!window.hasFrameTimers());
}

test "a video that loops runs the body around the controls once each time it starts again, which starts the seek bar's motion again, and none between" {
    const gpa = testing.allocator;
    const io = testing.io;
    // Two seconds of pictures, 25 a second.
    const player = try Player.createMade(gpa, io, .{ .width = 40, .height = 20, .count = 50 });
    defer player.destroy();
    player.setLooping(true);
    var log: Log = .{};
    var queue: Wake = .init(notify);
    var window: TestWindow = try .init(gpa, io, Stage, .{ .player = player, .log = &log }, .{ .size = window_size, .wake = &queue });
    defer window.deinit();
    try frameAt(&window, at(0));
    // A renderer that draws the picture asks for it, and then the video
    // reaches its end.
    player.begin(.{ .format = .rgba });
    player.play();
    window.invalidate();
    var tokens: [Wake.capacity]Wake.Token = undefined;
    var ran_at: [4]i64 = undefined;
    var ran: std.ArrayList(i64) = .initBuffer(&ran_at);
    var now: i64 = 0;
    while (now < 5000) : (now += 20) {
        player.waitQueued(1);
        const runs = log.stage;
        try frameAt(&window, at(now));
        if (log.stage != runs) try ran.appendBounded(now);
        try window.wake(queue.drain(io, &tokens));
    }
    // To render the click's play, and then at each start of the file,
    // where the video is no longer where the motion has it.
    try testing.expectEqualSlices(i64, &.{ 0, 2000, 4000 }, ran.items);
    try testing.expectEqual(0, log.stage_events);
    try testing.expectEqual(1, log.beside);
}

/// A sheet as a chat's video has it: the control bar floats over the foot
/// of the picture and fades in while the pointer is over the frame, and a
/// tool at the frame's corner, over the bar's end, recedes when pressed by
/// a 3D transform, which makes it a plane.
const corner_sheet =
    \\.video .video-picture { width: 100%; height: 100%; }
    \\.video .video-controls { position: absolute; right: 8px; bottom: 8px; left: 8px; width: auto; height: 38px; opacity: 0; transition: opacity 250ms ease-out; }
    \\.video:hover .video-controls, .video .video-controls:state(paused) { opacity: 1; }
    \\.corner { right: 8px; bottom: 8px; }
    \\.tool { width: 38px; height: 38px; transform: translateZ(1px); }
    \\
;

/// A message's view, which holds a video in a frame positioned relative
/// and, after the player, a tool in a corner positioned absolute.
const Message = struct {
    pub const Props = struct { player: *Player, clicks: *u32 };

    pub fn render(_: *Message, ui: *Ui, props: Props) !void {
        const frame = ui.open(.{ .id = .named("frame"), .width = .{ .fixed = 480 }, .height = .{ .fixed = 270 }, .position = .relative, .classes = comptime &.{.named("video")} });
        defer ui.close(frame);
        _ = ui.videoPlayer(props.player, .{ .id = .named("film"), .width = .fill, .height = .fill }, .{});
        const corner = ui.open(.{ .position = .absolute, .classes = comptime &.{.named("corner")} });
        defer ui.close(corner);
        const tool = ui.open(.{ .id = .named("tool"), .clickable = true, .classes = comptime &.{.named("tool")} });
        ui.close(tool);
        if (ui.wasClicked(tool)) props.clicks.* += 1;
    }
};

/// A page that mounts the message, as a timeline mounts each of its own.
const Timeline = struct {
    pub const Props = struct { player: *Player, clicks: *u32 };

    pub fn render(_: *Timeline, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
        defer ui.close(page);
        _ = ui.mount(Message, .{ .player = props.player, .clicks = props.clicks }, .{ .id = .named("message") });
    }
};

test "a tool in 3D that a view declares after the player takes a click over the end of the fading bar, as CSS paints it on top" {
    const player = try tenSeconds();
    defer player.destroy();
    var clicks: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Timeline, .{ .player = player, .clicks = &clicks }, .{ .size = .{ .w = 600, .h = 400 }, .sheet = corner_sheet });
    const tool: Harness.Target = .{ .id = .named("tool") };
    const shown = try rectOf(driver, bar);
    const corner = try rectOf(driver, tool);
    try testing.expect(shown.x + shown.w >= corner.x + corner.w and shown.y <= corner.y);
    try driver.click(tool);
    try testing.expectEqual(1, clicks);
    try harness.advance(.fromMilliseconds(300));
    try driver.click(tool);
    try testing.expectEqual(2, clicks);
    try driver.click(play);
    try testing.expectEqual(.playing, player.state);
    try harness.advance(.fromMilliseconds(300));
    try driver.click(tool);
    try testing.expectEqual(3, clicks);
    try testing.expectEqual(.playing, player.state);
}

/// What the page heard of the fullscreen part.
const Heard = struct {
    presses: u32 = 0,
    player: ?*Player = null,
};

/// A page with a view beside a player whose parts are `parts`, which hears
/// the fullscreen part as a program that shows the player over the window
/// does.
const Listening = struct {
    pub const Props = struct {
        player: *Player,
        log: *Log,
        heard: *Heard,
        parts: []const controls.Part,
    };

    pub fn render(_: *Listening, ui: *Ui, props: Props) !void {
        if (ui.mode == .render) props.log.stage += 1 else props.log.stage_events += 1;
        if (ui.actionData(controls.Fullscreen)) |pressed| {
            props.heard.presses += 1;
            props.heard.player = pressed.player;
        }
        const page = ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.mount(Beside, .{ .log = props.log }, .{ .id = .named("beside") });
        _ = ui.videoPlayer(props.player, .{ .id = .named("film"), .width = .fill, .height = .{ .fixed = 240 } }, .{ .parts = props.parts });
    }
};

const fullscreen_part = part(controls.ids.fullscreen);

test "a press of the fullscreen part and its key reach the program's view, which shows what fullscreen does, and no view beside it" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var heard: Heard = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const parts = [_]controls.Part{ .play, .seek, .time, .fullscreen };
    const driver = try harness.openWindow(Listening, .{ .player = player, .log = &log, .heard = &heard, .parts = &parts }, .{ .size = window_size });
    try driver.enableAccessibility();
    const beside_runs = log.beside;

    const time = try rectOf(driver, part(controls.ids.time));
    const pressed = try rectOf(driver, fullscreen_part);
    try testing.expect(pressed.x >= time.x + time.w);
    _ = try driver.findAccessible(.{ .role = .button, .name = "Fullscreen" });
    try driver.click(fullscreen_part);
    try testing.expectEqual(1, heard.presses);
    try testing.expectEqual(player, heard.player.?);
    try testing.expectEqual(.paused, player.state);
    try driver.key("f");
    try testing.expectEqual(2, heard.presses);
    try driver.click(picture);
    try driver.click(picture);
    try driver.key("f");
    try testing.expectEqual(3, heard.presses);
    try testing.expectEqual(beside_runs, log.beside);

    try driver.act(&.{.{ .state = .{ .fullscreen = true } }});
    _ = try driver.findAccessible(.{ .role = .button, .name = "Leave fullscreen" });
    try driver.click(fullscreen_part);
    try testing.expectEqual(4, heard.presses);
    try driver.act(&.{.{ .state = .{} }});
    _ = try driver.findAccessible(.{ .role = .button, .name = "Fullscreen" });
    try testing.expectEqual(beside_runs, log.beside);
}

test "a player whose program names no parts has no fullscreen part, and F asks for nothing" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var heard: Heard = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const driver = try harness.openWindow(Listening, .{ .player = player, .log = &log, .heard = &heard, .parts = &controls.all_parts }, .{ .size = window_size });
    try testing.expectError(error.TargetNotFound, driver.find(fullscreen_part));
    try driver.click(play);
    try driver.key("f");
    try testing.expectEqual(0, heard.presses);
    const stage_runs = log.stage;
    try driver.act(&.{.{ .state = .{ .fullscreen = true } }});
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(stage_runs, log.stage);
}

/// A sheet that colors the fullscreen part by its state.
const fullscreen_sheet =
    \\.video-fullscreen { width: 30px; height: 30px; background-color: #102030; }
    \\.video-fullscreen:state(fullscreen) { background-color: #302010; }
    \\
;

test "a sheet styles the fullscreen part by whether the window is fullscreen" {
    const player = try tenSeconds();
    defer player.destroy();
    var log: Log = .{};
    var heard: Heard = .{};
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &test_keymap });
    defer harness.deinit();
    const parts = [_]controls.Part{ .play, .fullscreen };
    const driver = try harness.openWindow(Listening, .{ .player = player, .log = &log, .heard = &heard, .parts = &parts }, .{ .size = window_size, .sheet = fullscreen_sheet });
    try testing.expectEqual(Color.rgb(0x102030), (try colorOf(driver, try rectOf(driver, fullscreen_part))).?);
    try driver.act(&.{.{ .state = .{ .fullscreen = true } }});
    try testing.expectEqual(Color.rgb(0x302010), (try colorOf(driver, try rectOf(driver, fullscreen_part))).?);
}
