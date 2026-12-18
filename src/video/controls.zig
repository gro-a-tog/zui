//! The controls of a video player: a button that plays and pauses, a seek
//! bar over the file's length, the time, a button that mutes, a volume, a
//! button that steps through rates, and a button that asks for fullscreen,
//! which a program lists among the parts. `Ui.videoPlayer` declares a
//! player's picture with them, and `Ui.videoControls` the controls alone.
//!
//! Either mounts a `View`, so that what the controls do runs their body
//! and not the body of the program's view. A sheet styles each part by its
//! class, and reads what the player does from custom states:
//!
//!     .video-player            the picture and the controls, which takes
//!                              the focus and the keys
//!       .video-picture         the picture
//!       .video-controls        the control set, a row
//!         .video-play          a button
//!         .video-seek          a slider, also `.slider`
//!         .video-time          `.video-place`, a stroke and `.video-length`
//!         .video-mute          a button
//!         .video-volume        a slider, also `.slider`
//!         .video-speed         a button
//!         .video-fullscreen    a button, :state(fullscreen) while the
//!                              window is fullscreen
//!
//!     :state(playing) :state(paused) :state(ended)
//!     :state(muted)   :state(silent), a video with no sound
//!
//! on `.video-player` and on `.video-controls`. The picture and the
//! controls are elements of one tape, so a sheet puts the controls under
//! the picture or over its lower edge by positioning, and shows them on
//! `.video-player:hover` or `:has(:focus-visible)` with a transition of
//! its own.
//! `look` is zui's own plain look, rules of the user agent origin under
//! every rule of a program's sheet, and a window with no sheet draws the
//! same look from fields, as `slider.zig` does.
//!
//! `Options.parts` orders the parts and leaves parts out by code, and a
//! program that wants its own elements among them calls the part functions
//! below in a view of its own.
//!
//! The fullscreen part does nothing to the window itself, since only the
//! program knows what fullscreen shows. A press of it, or its key, starts
//! the action `Fullscreen` from the controls' body with `Ui.dispatchAction`,
//! and the body of the program's view that mounts the player reads it with
//! `ui.actionData(zui.video.controls.Fullscreen)`, shows the player over
//! the window and asks for fullscreen with `windowing.setFullscreen`. The
//! part shows whether the window is fullscreen, and only a player that
//! lists it reads the window's state.
//!
//! The keys are the actions of `actions`, bound in `keymap` in the key
//! context `context`, which a window takes in its keymap beside
//! `slider.keymap`: Space plays and pauses, the left and right arrows
//! seek, the up and down arrows change the volume, M mutes, and F presses
//! the fullscreen part where the parts have it, while the player or a part
//! of it has the focus. A focused slider keeps its own
//! arrows, and Enter presses a focused button.
//!
//! A playing video runs no body for its picture, nor for its controls. The
//! seek bar's fill and thumb run by the slider's motion, an animation that
//! `animation.zig` steps, from the place the video is at to its end over
//! the time the rest takes at the player's rate. The time is a clock of
//! the window's videos (`Table.Clock`): when the video reaches its next
//! whole second, `tickClocks` writes the time anew in the view's tape and
//! lays the view out again, as the motion moves the fill, with no body. So
//! a click, a key and the end run the body, and the seconds do not. Each
//! run starts the motion again from where the video is. A paused video
//! declares no clock and no motion, and wakes nothing.
//!
//! Two run the body once a second still, by a timer, which runs the
//! bodies on the way to it as any event does. A window that a tool reads
//! hears the place in the seek bar's name, which a body declares. And a
//! video that takes `Options.glide_under` or longer steps its seek bar with
//! the time, since a step of the bar's fill is a value of its layout that
//! only a body or an animation declares.
//!
//! The actions and the keymap follow `field.zig`, and `Options` is an
//! options struct with its defaults in place, as `std.json.ParseOptions`
//! is (std/json/static.zig). `Fullscreen` names its action by a declaration
//! that `input.Action.of` reads, as std/json/static.zig finds a type's own
//! `jsonParse`.

const std = @import("std");
const Io = std.Io;
const input = @import("../input.zig");
const Look = @import("../css/cascade/Look.zig");
const sliders = @import("../slider.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Core = @import("../Window.zig");
const inherit = @import("../inherit.zig");
const stale_views = @import("../debug/stale.zig");
const videos = @import("../video.zig");
const windowing = @import("../windowing.zig");
const glyphs = @import("controls/glyphs.zig");
const plain = @import("controls/look.zig");
const Player = @import("Player.zig");

/// The name of the key context a player and its controls declare.
const context_name = "zui.video";

/// The key context of every player's controls, which the bindings of
/// `keymap` name.
pub const context: Tape.Id = .named(context_name);

/// The actions a player takes, which a keymap binds in `context`.
pub const actions = struct {
    /// Plays a video that does not play, and pauses one that does.
    pub const toggle: input.Action = .named(context_name ++ ".toggle");
    /// Goes `Options.seek_step` back in the file, and on.
    pub const back: input.Action = .named(context_name ++ ".back");
    pub const forward: input.Action = .named(context_name ++ ".forward");
    /// Makes the sound louder by `Options.volume_step`, and quieter.
    pub const louder: input.Action = .named(context_name ++ ".louder");
    pub const quieter: input.Action = .named(context_name ++ ".quieter");
    /// Mutes the sound, or lets it sound again.
    pub const mute: input.Action = .named(context_name ++ ".mute");
    /// Presses the fullscreen part, where the parts have it.
    pub const fullscreen: input.Action = .named(context_name ++ ".fullscreen");
};

/// What a press of the fullscreen part, or its key, starts: an action that
/// runs once the event pass ends, on the way to the focused element, which
/// is in the player, so that the body of the program's view that mounts the
/// player reads it with `ui.actionData(Fullscreen)`. Only the program knows
/// what fullscreen shows, and asks the window with
/// `windowing.setFullscreen`.
pub const Fullscreen = struct {
    pub const action_name = context_name ++ ".fullscreen_pressed";

    /// The player whose part was pressed, which tells a view that mounts
    /// two players which one.
    player: *Player,
};

/// The keys of a video player, bound in `context`.
pub const keymap = input.keymap(.{
    .{ "space", actions.toggle, context_name },
    .{ "left", actions.back, context_name },
    .{ "right", actions.forward, context_name },
    .{ "up", actions.louder, context_name },
    .{ "down", actions.quieter, context_name },
    .{ "m", actions.mute, context_name },
    .{ "f", actions.fullscreen, context_name },
});

/// zui's own look of a player and its controls: rules of the user agent
/// origin, as `slider.look` is, written over the look of the sliders among
/// them. The body of the controls and each part offer it, so a program
/// names it nowhere.
pub const look: Look = .{ .css = plain.css, .over = &.{&sliders.look} };

/// Nothing, as `slider.sheet` is: a program that has it before its own
/// sheet gets the look once, from `look`.
pub const sheet = "";

/// The classes of the parts, which a sheet's selectors name.
pub const classes = struct {
    pub const player: Tape.Class = .named("video-player");
    pub const picture: Tape.Class = .named("video-picture");
    pub const controls: Tape.Class = .named("video-controls");
    pub const play: Tape.Class = .named("video-play");
    pub const seek: Tape.Class = .named("video-seek");
    pub const time: Tape.Class = .named("video-time");
    pub const place: Tape.Class = .named("video-place");
    pub const length: Tape.Class = .named("video-length");
    pub const mute: Tape.Class = .named("video-mute");
    pub const volume: Tape.Class = .named("video-volume");
    pub const speed: Tape.Class = .named("video-speed");
    pub const fullscreen: Tape.Class = .named("video-fullscreen");
};

/// The custom states of a player and of its controls, which `:state()`
/// names.
pub const states = struct {
    pub const playing: Tape.Class = Tape.custom_state.named("playing");
    pub const paused: Tape.Class = Tape.custom_state.named("paused");
    pub const ended: Tape.Class = Tape.custom_state.named("ended");
    pub const muted: Tape.Class = Tape.custom_state.named("muted");
    pub const silent: Tape.Class = Tape.custom_state.named("silent");
    /// On the fullscreen part, while the window is fullscreen.
    pub const fullscreen: Tape.Class = Tape.custom_state.named("fullscreen");
};

/// The ids of the parts, by which a test or a tool finds one inside a
/// player: `.{ .id = zui.video.controls.ids.play, .in = .named("film") }`.
pub const ids = struct {
    pub const player: Tape.Id = .named("video-player");
    pub const picture: Tape.Id = .named("video-picture");
    pub const controls: Tape.Id = .named("video-controls");
    pub const play: Tape.Id = .named("video-play");
    pub const seek: Tape.Id = .named("video-seek");
    pub const time: Tape.Id = .named("video-time");
    pub const mute: Tape.Id = .named("video-mute");
    pub const volume: Tape.Id = .named("video-volume");
    pub const speed: Tape.Id = .named("video-speed");
    pub const fullscreen: Tape.Id = .named("video-fullscreen");
};

/// A part of the control set.
pub const Part = enum {
    play,
    seek,
    time,
    mute,
    volume,
    speed,
    /// The button that asks the program for fullscreen, as `Fullscreen`
    /// says. `all_parts` leaves it out, so a program that names no parts
    /// gets none it must answer. The players of the web put it last, as
    /// Firefox's controls of `<video>` do.
    fullscreen,
};

/// Every part a player has unless the program names its parts, in the
/// order a player of the web has them: all but `fullscreen`.
pub const all_parts = [_]Part{ .play, .seek, .time, .mute, .volume, .speed };

/// The rates the speed button steps through, from the file's own.
pub const default_rates = [_]f32{ 1, 1.25, 1.5, 2, 0.5, 0.75 };

/// What `Ui.videoPlayer` and `Ui.videoControls` take beside the player.
pub const Options = struct {
    /// The parts the control set has, in their order.
    parts: []const Part = &all_parts,
    /// The rates the speed button steps through. It goes to the one after
    /// the player's rate, and to the first from a rate that is not listed.
    rates: []const f32 = &default_rates,
    /// How far the left and right arrows seek.
    seek_step: Io.Duration = .fromSeconds(5),
    /// A video that plays through in less than this moves its seek bar
    /// between the seconds, by an animation that draws a frame for each
    /// frame of the screen. One that takes longer steps its bar once a
    /// second, with the time, which on a wide bar is a pixel or two, and
    /// draws no frame for it but the video's own: the step runs the body
    /// of the controls and the bodies on the way to it.
    glide_under: Io.Duration = .fromSeconds(600),
    /// How much of the whole volume the up and down arrows change.
    volume_step: f32 = 0.1,
    /// How `Ui.videoPlayer` fits the picture into its box.
    picture: videos.Look = .{},
};

/// The picture of a player with its controls, or the controls alone, as a
/// view of their own: their clicks, their keys and their timer, when they
/// have one, run this body and the bodies on the way to it, and no other.
pub const View = struct {
    pub const Props = struct {
        player: *Player,
        options: Options,
        /// Whether the view declares the picture too.
        has_picture: bool,
        /// What the player did when the view was mounted, so that a
        /// command the program gave it runs this body with the program's.
        seen: Seen,
    };

    pub fn render(_: *View, ui: *Ui, props: Props) !void {
        const player = props.player;
        const options = props.options;
        if (!props.has_picture) return controlSet(ui, player, options, true);

        const is_plain = !look.offer(ui);
        var state_buffer: [state_room]Tape.Class = undefined;
        var box: style.Box = if (is_plain) plain.player() else .{};
        box.id = ids.player;
        box.classes = statesOf(player, classes.player, &state_buffer);
        // A click on the picture is a click on the player, which is the
        // nearest element around it that takes one.
        box.clickable = true;
        box.focusable = true;
        box.key_context = context;
        const root = ui.open(box);
        defer ui.close(root);
        ui.describe(root, .{ .role = .group, .name = "Video player" });
        if (ui.mode == .event) takeKeys(ui, root, player, options);
        if (ui.wasClicked(root)) toggle(player);

        var picture_box: style.Box = if (is_plain) plain.picture() else .{};
        picture_box.id = ids.picture;
        picture_box.classes = &.{classes.picture};
        ui.video(player, picture_box, options.picture);
        controlSet(ui, player, options, false);
    }
};

/// What a `View` hashes of its player, as its props: a change of any of
/// it runs the view's body when the body that mounts it runs.
pub const Seen = struct {
    state: Player.State,
    is_muted: bool,
    has_sound: bool,
    level: f32,
    rate: f32,
    /// Where a player that does not play stands, or a place sought that
    /// its clock has not taken yet, in nanoseconds. A playing video's
    /// place is no news.
    place: i64,

    pub fn of(player: *const Player) Seen {
        const sought: ?Io.Duration = player.wanted_place;
        return .{
            .state = player.state,
            .is_muted = player.isMuted(),
            .has_sound = player.sound != null,
            .level = player.volume(),
            .rate = player.rate(),
            .place = if (sought) |place|
                @intCast(place.nanoseconds)
            else if (player.state == .playing)
                -1
            else
                @intCast(player.position().nanoseconds),
        };
    }
};

/// Declares the picture of `player` with its controls, in a slot that
/// `box` sizes, as `Ui.videoPlayer` says.
pub fn declarePlayer(ui: *Ui, player: *Player, box: style.Box, options: Options) void {
    _ = ui.mount(View, .{ .player = player, .options = options, .has_picture = true, .seen = .of(player) }, box);
}

/// Declares the controls of `player`, in a slot that `box` sizes, as
/// `Ui.videoControls` says.
pub fn declare(ui: *Ui, player: *Player, box: style.Box, options: Options) void {
    _ = ui.mount(View, .{ .player = player, .options = options, .has_picture = false, .seen = .of(player) }, box);
}

/// Room for a class and every state.
const state_room = 4;

/// `class` and the custom states of `player`, in `buffer`.
fn statesOf(player: *const Player, class: Tape.Class, buffer: *[state_room]Tape.Class) []const Tape.Class {
    var list: std.ArrayList(Tape.Class) = .initBuffer(buffer);
    list.appendAssumeCapacity(class);
    list.appendAssumeCapacity(switch (player.state) {
        .playing => states.playing,
        .paused => states.paused,
        .ended => states.ended,
    });
    if (player.isMuted()) list.appendAssumeCapacity(states.muted);
    if (player.sound == null) list.appendAssumeCapacity(states.silent);
    return list.items;
}

/// Declares the control set of `player`: an element with the class
/// `video-controls` and the player's states, and in it the parts of
/// `options.parts`, in order. With `takes_keys` it declares the key
/// context and takes the player's keys itself, as controls with no player
/// element around them do.
pub fn controlSet(ui: *Ui, player: *Player, options: Options, takes_keys: bool) void {
    const is_plain = !look.offer(ui);
    var state_buffer: [state_room]Tape.Class = undefined;
    var box: style.Box = if (is_plain) plain.controls() else .{};
    box.id = ids.controls;
    box.classes = statesOf(player, classes.controls, &state_buffer);
    // The row takes the clicks between its parts, which would else play
    // and pause as a click on the picture does.
    box.clickable = true;
    if (takes_keys) box.key_context = context;
    const row = ui.open(box);
    defer ui.close(row);
    if (is_plain) ui.styleText(plain.text);
    ui.describe(row, .{ .role = .toolbar, .name = "Video controls" });
    if (takes_keys and ui.mode == .event) takeKeys(ui, row, player, options);
    for (options.parts) |part| switch (part) {
        .play => playButton(ui, player),
        .seek => seekBar(ui, player, options),
        .time => time(ui, player),
        .mute => muteButton(ui, player),
        .volume => volume(ui, player, options),
        .speed => speedButton(ui, player, options),
        .fullscreen => fullscreenButton(ui, player),
    };
}

/// Does what the action of the event this body runs for asks of `player`,
/// when a binding of the key context that `node` declares names it.
fn takeKeys(ui: *Ui, node: Ui.Node, player: *Player, options: Options) void {
    const action = ui.takeAction(node) orelse return;
    if (action == actions.toggle) {
        toggle(player);
    } else if (action == actions.back) {
        seekBy(ui, player, -@as(i64, @intCast(options.seek_step.nanoseconds)));
    } else if (action == actions.forward) {
        seekBy(ui, player, @intCast(options.seek_step.nanoseconds));
    } else if (action == actions.louder) {
        setVolume(player, player.volume() + options.volume_step);
    } else if (action == actions.quieter) {
        setVolume(player, player.volume() - options.volume_step);
    } else if (action == actions.mute) {
        player.setMuted(!player.isMuted());
    } else if (action == actions.fullscreen) {
        if (std.mem.findScalar(Part, options.parts, .fullscreen) != null) ui.dispatchAction(Fullscreen{ .player = player });
    }
}

fn toggle(player: *Player) void {
    if (player.state == .playing) player.pause() else player.play();
}

fn seekBy(ui: *const Ui, player: *Player, nanoseconds: i64) void {
    const from = placeNow(ui, player).nanoseconds;
    const end: i96 = if (player.duration()) |whole| whole.nanoseconds else std.math.maxInt(i64);
    player.seek(.fromNanoseconds(std.math.clamp(from + nanoseconds, 0, end)));
}

/// Sets how loud `player` is. A volume above none lets a muted sound be
/// heard again, as moving the volume of a player of the web does.
fn setVolume(player: *Player, level: f32) void {
    player.setVolume(level);
    if (player.volume() > 0 and player.isMuted()) player.setMuted(false);
}

/// Where `player` is at the window's clock as the running body reads it,
/// which is later than the frame `Player.position` speaks of: a timer
/// that comes due between two frames finds the video past the second it
/// waited for. No further than the end of the file.
fn placeNow(ui: *const Ui, player: *const Player) Io.Duration {
    const place = player.wanted_place orelse player.clock.placeAt(ui.now());
    const whole = player.duration() orelse return place;
    return .fromNanoseconds(std.math.clamp(place.nanoseconds, 0, whole.nanoseconds));
}

fn secondsOf(duration: Io.Duration) f32 {
    return @floatCast(@as(f64, @floatFromInt(duration.nanoseconds)) / std.time.ns_per_s);
}

/// Opens a button of the controls with `id` and `button_classes`, which a
/// tool that reads the window calls `name`.
fn openButton(ui: *Ui, id: Tape.Id, button_classes: []const Tape.Class, name: []const u8, is_disabled: bool) Ui.Node {
    const is_plain = !look.offer(ui);
    var box: style.Box = if (is_plain) plain.button(is_disabled) else .{};
    box.id = id;
    box.classes = button_classes;
    box.states = .init(.{ .disabled = is_disabled });
    box.clickable = true;
    box.focusable = true;
    const node = ui.open(box);
    if (is_plain and is_disabled) ui.styleText(plain.text_disabled);
    ui.describe(node, .{ .role = .button, .name = name, .disabled = is_disabled });
    return node;
}

/// A glyph is as tall as the font size a sheet gives its button, and of
/// the plain look's size in a window with no sheet.
fn glyphLook(ui: *const Ui) style.Icon {
    return .{ .size = if (ui.core.styles == null) plain.glyph_size else null };
}

/// Declares the button that plays and pauses `player`: `.video-play`,
/// with the glyph of what a click does.
pub fn playButton(ui: *Ui, player: *Player) void {
    const plays = player.state == .playing;
    const node = openButton(ui, ids.play, &.{classes.play}, if (plays) "Pause" else "Play", false);
    defer ui.close(node);
    ui.icon(if (plays) glyphs.pause else glyphs.play, glyphLook(ui));
    if (ui.wasClicked(node)) toggle(player);
}

/// Declares the seek bar of `player`: `.video-seek`, a slider over the
/// file's length, filled up to the place the video is at. A click and a
/// drag seek, and each step of a drag shows the picture of its place.
/// While a video shorter than `Options.glide_under` plays, the fill runs
/// with it and no body runs. A video whose file says no length has a
/// disabled bar.
pub fn seekBar(ui: *Ui, player: *Player, options: Options) void {
    const whole = player.duration();
    const length: f32 = if (whole) |duration| secondsOf(duration) else 0;
    const place = secondsOf(placeNow(ui, player));
    const rate = player.rate();
    const core = ui.core;
    // The key the slider is about to get, as `slider.declare` finds it.
    const parent_key = if (core.open.items.len > ui.base) core.open.items[core.open.items.len - 1].key else ui.key;
    const is_dragging = core.pointer.isDragging(Tape.hashKey(parent_key, ids.seek, 0));
    const runs = player.state == .playing and rate > 0 and length > place and !is_dragging and
        length / rate < secondsOf(options.glide_under);

    var text_buffer: [48]u8 = undefined;
    var text: Io.Writer = .fixed(&text_buffer);
    writeClock(&text, place) catch {};
    text.writeAll(" of ") catch {};
    writeClock(&text, length) catch {};

    const result = ui.slider(ids.seek, .{
        .value = place,
        .max = if (length > 0) length else 1,
        .key_step = secondsOf(options.seek_step),
        .disabled = !(length > 0),
        .name = "Seek",
        .value_text = text.buffered(),
        .classes = &.{classes.seek},
        .length = plain.seek_length,
        .motion = if (runs) .{ .to = length, .duration = .fromNanoseconds(@intFromFloat((length - place) / rate * std.time.ns_per_s)) } else null,
    });
    if (result.changed) |seconds| player.seek(.fromNanoseconds(@intFromFloat(@as(f64, seconds) * std.time.ns_per_s)));
    // A bar that does not run steps with the body, once a second.
    if (player.state == .playing and !runs) runAtNextSecond(ui, player, placeNow(ui, player));
}

/// The least the time waits before its body runs again when no clock says
/// when the next second comes, so that a video whose clock stands though
/// it counts as playing, as one that waits for its first picture does,
/// runs the body a few times a second at most.
const least_tick: Io.Duration = .fromMilliseconds(100);

/// When the video, which is at `place`, reaches its next whole second, on
/// the window's clock. Null for a video that holds its picture.
fn nextSecond(ui: *const Ui, player: *const Player, place: Io.Duration) ?Io.Timestamp {
    const rate = player.rate();
    if (!(rate > 0)) return null;
    const now = ui.now();
    const next: Io.Duration = .fromNanoseconds((@divFloor(place.nanoseconds, std.time.ns_per_s) + 1) * std.time.ns_per_s);
    // A clock that runs and awaits no command says when, however soon: the
    // sound sets the clock anew as it plays, and a body that came a few
    // milliseconds early by that waits those few and no longer.
    if (player.wanted_place == null and player.wanted_rate == null) {
        if (player.clock.timeOf(next)) |said| {
            if (said.nanoseconds > now.nanoseconds) return said;
        }
    }
    // One that has yet to start, or to take a seek or a rate, will run
    // from about now.
    const left: f64 = @floatFromInt(next.nanoseconds - place.nanoseconds);
    const due = now.addDuration(.fromNanoseconds(@intFromFloat(@ceil(left / rate))));
    const soonest = now.addDuration(least_tick);
    return if (due.nanoseconds < soonest.nanoseconds) soonest else due;
}

/// Declares the time of `player`: `.video-time`, the place the video is at
/// in `.video-place`, a stroke and the file's length in `.video-length`,
/// each as minutes and seconds, with the hours before them in a file that has an
/// hour. While the video plays, the place turns with it, once a second:
/// with no body when the window shows the video (`Ui.video`) and no tool
/// reads the window, and otherwise by running the body that declares it.
pub fn time(ui: *Ui, player: *Player) void {
    const is_plain = !look.offer(ui);
    var box: style.Box = if (is_plain) plain.time() else .{};
    box.id = ids.time;
    box.classes = &.{classes.time};
    const node = ui.open(box);
    defer ui.close(node);

    const place = placeNow(ui, player);
    const whole = player.duration();
    const has_hours = if (whole) |duration| duration.nanoseconds >= std.time.ns_per_hour else place.nanoseconds >= std.time.ns_per_hour;
    const shown = shown: {
        const part = ui.open(.{ .classes = &.{classes.place} });
        defer ui.close(part);
        printClock(ui, secondsOf(place), has_hours);
        break :shown ui.tape.texts.items.len -% 1;
    };
    if (whole) |duration| {
        ui.write("/", .{});
        const part = ui.open(.{ .classes = &.{classes.length} });
        defer ui.close(part);
        printClock(ui, secondsOf(duration), has_hours);
    }

    if (player.state != .playing) return;
    if (ui.mode == .render and ui.err == null and !ui.core.is_accessible) if (player.attachment) |attachment| {
        const table = &ui.core.scene.videos;
        if (attachment.table == table) {
            table.noteClock(ui.core.gpa, .{
                .entry = attachment.index,
                .view = ui.current,
                .view_key = ui.key,
                .renders = ui.core.views.items(.renders)[ui.current],
                .text = @intCast(shown),
                .second = @intCast(@divFloor(place.nanoseconds, std.time.ns_per_s)),
                .has_hours = has_hours,
                .from = place,
                .since = ui.now(),
                .rate = player.rate(),
            }) catch |err| {
                ui.err = err;
            };
            return;
        }
    };
    runAtNextSecond(ui, player, place);
}

/// Asks to run the body that declares the controls of `player`, which
/// plays and is at `place`, when it reaches its next whole second.
fn runAtNextSecond(ui: *Ui, player: *const Player, place: Io.Duration) void {
    const due = nextSecond(ui, player, place) orelse return;
    // A timer keeps the deadline it was first declared with, so the timer
    // is named by its deadline: after a seek or at another rate the next
    // second comes at another time, and that is another timer.
    const id: Tape.Id = .index(@truncate(@as(u96, @bitCast(due.nanoseconds))));
    ui.runAfter(id, ui.now().durationTo(due));
}

/// How far a video may be from where the seek bar's motion has it before
/// the turn of a second runs the body, which starts the motion again from
/// where the video is: about a pixel of a bar 300 wide over 20 seconds,
/// and less than a picture of a file of 25 a second.
const drift_limit: Io.Duration = .fromMilliseconds(30);

/// Writes anew each clock of the window's videos whose video plays and
/// reached another second than its text says, with no body run, and marks
/// its view and the views around it to lay out again, as an animation of
/// a size marks them. It runs the view's body instead when the video is
/// no longer where the seek bar's motion has it, as after a loop, a stall
/// or a clock that the sound set anew, and when the new second makes the
/// text longer or shorter, as at ten minutes. Forgets a clock whose view went or rendered since, which
/// declared its clocks anew. The window calls this when the platform takes
/// a frame, after the videos stepped, and only while its table has an
/// entry. Allocates nothing.
pub fn tickClocks(core: *Core) void {
    const table = &core.scene.videos;
    var at: usize = 0;
    while (at < table.clocks.items.len) {
        const clock = &table.clocks.items[at];
        const views = core.views.slice();
        const is_live = clock.view < views.len and views.items(.key)[clock.view] == clock.view_key and
            views.items(.renders)[clock.view] == clock.renders;
        const player = (if (is_live) table.playerAt(clock.entry) else null) orelse {
            _ = table.clocks.swapRemove(at);
            continue;
        };
        at += 1;
        if (player.state != .playing) continue;
        const place = player.wanted_place orelse player.clock.placeAt(core.now);
        const whole = player.duration() orelse place;
        // Through 64 bits, as `Clock.scaled` goes: the compiler's own
        // backend has no float of 96 bits.
        const ran: i64 = @intCast(clock.since.durationTo(core.now).nanoseconds);
        const moved: i64 = @intFromFloat(@as(f64, @floatFromInt(ran)) * clock.rate);
        const expected = @min(clock.from.nanoseconds + moved, whole.nanoseconds);
        if (@abs(std.math.clamp(place.nanoseconds, 0, whole.nanoseconds) - expected) > drift_limit.nanoseconds) {
            // The body declares the clock anew, so this runs it once.
            core.invalidate(clock.view);
            continue;
        }
        const second: i64 = @intCast(@divFloor(std.math.clamp(place.nanoseconds, 0, whole.nanoseconds), std.time.ns_per_s));
        if (second == clock.second) continue;
        clock.second = second;
        var buffer: [24]u8 = undefined;
        var writer: Io.Writer = .fixed(&buffer);
        writeClockWith(&writer, @floatFromInt(second), clock.has_hours) catch continue;
        const tape = &views.items(.tape)[clock.view];
        if (clock.text < tape.texts.items.len and tape.rewriteText(clock.text, writer.buffered())) {
            if (stale_views.is_compiled) stale_views.noteRewrite(core, clock.view, clock.text, writer.buffered());
            inherit.markLayout(core, clock.view);
        } else core.invalidate(clock.view);
    }
}

fn printClock(ui: *Ui, seconds: f32, has_hours: bool) void {
    var buffer: [24]u8 = undefined;
    var writer: Io.Writer = .fixed(&buffer);
    writeClockWith(&writer, seconds, has_hours) catch {};
    ui.write(writer.buffered(), .{});
}

fn writeClock(writer: *Io.Writer, seconds: f32) Io.Writer.Error!void {
    return writeClockWith(writer, seconds, seconds >= std.time.s_per_hour);
}

/// Writes `seconds` as `m:ss`, or as `h:mm:ss` with `has_hours`. A part of
/// a second does not count, as a clock shows the second it is in.
fn writeClockWith(writer: *Io.Writer, seconds: f32, has_hours: bool) Io.Writer.Error!void {
    const whole: u64 = @trunc(@max(seconds, 0));
    const minutes = whole / 60;
    if (has_hours) {
        try writer.print("{d}:{d:0>2}:{d:0>2}", .{ minutes / 60, minutes % 60, whole % 60 });
    } else {
        try writer.print("{d}:{d:0>2}", .{ minutes, whole % 60 });
    }
}

/// Declares the button that mutes `player`: `.video-mute`, with a
/// speaker, crossed out while the sound is muted. It is disabled for a
/// video with no sound.
pub fn muteButton(ui: *Ui, player: *Player) void {
    const is_muted = player.isMuted();
    const node = openButton(ui, ids.mute, &.{classes.mute}, if (is_muted) "Unmute" else "Mute", player.sound == null);
    defer ui.close(node);
    ui.icon(if (is_muted) glyphs.muted else glyphs.sound, glyphLook(ui));
    if (ui.wasClicked(node)) player.setMuted(!is_muted);
}

/// Declares the volume of `player`: `.video-volume`, a slider from silent
/// to the file's own level, which shows none while the sound is muted. It
/// is disabled for a video with no sound.
pub fn volume(ui: *Ui, player: *Player, options: Options) void {
    const result = ui.slider(ids.volume, .{
        .value = if (player.isMuted()) 0 else player.volume(),
        .key_step = options.volume_step,
        .disabled = player.sound == null,
        .name = "Volume",
        .classes = &.{classes.volume},
        .length = .{ .fixed = plain.volume_length },
    });
    if (result.changed) |level| setVolume(player, level);
}

/// Declares the button that asks the program for fullscreen:
/// `.video-fullscreen`, with corners that point out, or in while the window
/// is fullscreen, when it also has `:state(fullscreen)`. A click starts
/// `Fullscreen`. It reads the window's state, so the body that declares it
/// runs again when that changes.
pub fn fullscreenButton(ui: *Ui, player: *Player) void {
    const is_fullscreen = windowing.state(ui).fullscreen;
    const node = openButton(ui, ids.fullscreen, if (is_fullscreen) &fullscreen_states else &.{classes.fullscreen}, if (is_fullscreen) "Leave fullscreen" else "Fullscreen", false);
    defer ui.close(node);
    ui.icon(if (is_fullscreen) glyphs.leave_fullscreen else glyphs.enter_fullscreen, glyphLook(ui));
    if (ui.wasClicked(node)) ui.dispatchAction(Fullscreen{ .player = player });
}

const fullscreen_states = [_]Tape.Class{ classes.fullscreen, states.fullscreen };

/// Declares the button that steps `player` through `options.rates`:
/// `.video-speed`, which reads the rate, as `1.5×`.
pub fn speedButton(ui: *Ui, player: *Player, options: Options) void {
    const rate = player.rate();
    var buffer: [24]u8 = undefined;
    var writer: Io.Writer = .fixed(&buffer);
    writer.print("{d}×", .{rate}) catch {};
    var name_buffer: [40]u8 = undefined;
    var name: Io.Writer = .fixed(&name_buffer);
    name.print("Speed, {d} times", .{rate}) catch {};
    const node = openButton(ui, ids.speed, &.{classes.speed}, name.buffered(), options.rates.len == 0);
    defer ui.close(node);
    ui.write(writer.buffered(), .{});
    if (!ui.wasClicked(node)) return;
    const at = std.mem.findScalar(f32, options.rates, rate);
    const next = if (at) |found| (found + 1) % options.rates.len else 0;
    player.setRate(options.rates[next]);
}

test {
    _ = glyphs;
    _ = plain;
    _ = @import("controls/test.zig");
}
