//! The seek scene of `bench/scenes.md`: a path of views, the innermost of
//! which holds a playing video with zui's controls, and a window's clock
//! that each frame moves by a sixtieth of a second, so that the seek bar
//! moves with the video and no body runs.
//!
//! `depth` is the number of the app's views on the path, the root
//! counted: each is a column with a header row, and each but the
//! innermost mounts the next in the rest of its column. The innermost
//! mounts the player with `Ui.videoPlayer`, whose controls are one view
//! more. The variant says how the bar moves:
//!
//!   - `glide`: as the controls ship, by the slider's animation of the
//!     fill's width, which lays out the controls' view and every view
//!     around it each frame.
//!   - `step`: once a second, as the controls step the bar of a video of
//!     `Options.glide_under` or longer, which runs the body of the
//!     controls and the bodies around them.
//!   - `transform`: by a transform, as `step` with a sheet that hides the
//!     fill and moves the thumb, stretched over the track, by `scaleX()`.
//!     A sheet cannot stop the fill's animation of its width, which lays
//!     out the path even under `display: none`, so the bar steps under it.
//!   - `paused`: not at all, with the video paused.
//!
//! The time of the controls turns each second, which writes its text
//! anew and lays out the path once, as `tickClocks` of
//! `src/video/controls.zig` says, and a bar that steps runs the bodies on
//! the path then. Those frames are counted apart, as `turn`, and the
//! others are the scene's samples. What a second of playing costs is the
//! sum of every frame over the seconds they span.
//!
//! The JSON printing follows `gradients.zig`, and both take their samples
//! with `Samples.zig`.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Player = zui.video.Player;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

pub const Variant = enum { glide, step, transform, paused };

/// The depths `bench/run.sh` and `zig build bench-check` run: a root that
/// holds the player, and a path as deep as a chat client's and one more.
pub const depths = [_]u32{ 1, 6 };

/// The deepest path the program builds.
pub const max_depth = 64;

/// The video plays this long: 500 made-up pictures, one each 40 ms.
pub const video_seconds = 20;
const pictures = 500;

/// The frames of the screen in a second, by which each frame moves the
/// window's clock.
pub const rate = 60;

/// The player's slot in the innermost view.
pub const player_width = 640;
pub const player_height = 400;

/// The colors the check finds the seek bar by.
pub const bar_color: u24 = 0xe0483c;
pub const track_color: u24 = 0x3a4151;

/// The sheet of every variant: the views' columns, and the player's look,
/// after `examples/player.css`.
pub const source =
    \\.layer { flex-direction: column; padding: 8px; gap: 8px; background-color: #111318 }
    \\.layer-head { height: 24px; flex-shrink: 0; background-color: #1c1f26 }
    \\.video-player { display: flex; flex-direction: column; width: 100%; height: 100%; overflow: hidden; border-radius: 10px; background-color: #000000 }
    \\.video-picture { flex: 1 1 0; width: 100%; min-height: 0 }
    \\.video-controls { display: flex; flex-direction: row; align-items: center; gap: 10px; box-sizing: border-box; width: 100%; padding: 8px 14px; background-color: #1c1f26; color: #e6e9ef; font-size: 14px }
    \\.video-play, .video-mute, .video-speed { display: flex; flex-direction: row; flex-shrink: 0; align-items: center; justify-content: center; box-sizing: border-box; min-width: 34px; height: 34px; padding: 0 6px; border-radius: 17px }
    \\.video-play, .video-mute { font-size: 20px }
    \\.video-play { background-color: #e5484d; color: #ffffff }
    \\.video-speed { min-width: 52px; border: 2px solid #3a4150; font-size: 13px }
    \\.video-time { display: flex; flex-direction: row; flex-shrink: 0; gap: 5px; color: #9aa3b2 }
    \\.video-place { color: #e6e9ef }
    \\.slider { display: flex; flex-direction: row; align-items: center; box-sizing: border-box; height: 24px; padding: 0 7px }
    \\.slider-track { align-items: center; width: 100%; height: 4px; border-radius: 2px; background-color: #3a4150 }
    \\.slider-fill { height: 100%; border-radius: 2px; background-color: #e5484d }
    \\.slider-thumb { flex-shrink: 0; box-sizing: border-box; width: 14px; height: 14px; margin: -5px -7px; border-radius: 7px; background-color: #ffffff }
    \\.video-seek { flex: 1 1 0; min-width: 60px }
    \\.video-seek .slider-track { background-color: #3a4151 }
    \\.video-seek .slider-fill { background-color: #e0483c }
    \\.video-volume { flex-shrink: 0; width: 90px }
    \\
;

/// What the `transform` variant adds: the fill hidden, and the thumb
/// stretched over the track as the bar, which grows from the track's
/// start by `scaleX()` over the video's length from the frame it plays.
/// The fill still steps, hidden, once a second.
pub const transform_source = source ++
    \\@keyframes seek-glide { from { transform: scaleX(0) } to { transform: scaleX(1) } }
    \\.video-seek .slider-fill { display: none }
    \\.video-seek .slider-thumb { width: 100%; height: 4px; margin: 0; border-radius: 2px; background-color: #e0483c; transform-origin: 0 50% }
    \\.video-player:state(playing) .video-seek .slider-thumb { animation: seek-glide 20s linear forwards }
    \\
;

/// One view of the path: a column with a header row, and in the rest of
/// it the next view, or the player in the innermost.
pub const Layer = struct {
    pub const Props = struct {
        /// The views still to come under this one.
        left: u32,
        player: *Player,
        /// Whether the controls step the seek bar once a second.
        steps: bool,
    };

    pub fn render(_: *Layer, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("layer")} });
        defer ui.close(column);
        ui.close(ui.open(.{ .width = .fill, .classes = &.{.named("layer-head")} }));
        if (props.left == 0) {
            const options: zui.video.controls.Options = if (props.steps) .{ .glide_under = .zero } else .{};
            ui.videoPlayer(props.player, .{ .id = .named("film"), .width = .{ .fixed = player_width }, .height = .{ .fixed = player_height } }, options);
        } else {
            _ = ui.mount(Layer, .{ .left = props.left - 1, .player = props.player, .steps = props.steps }, .{ .id = .named("layer"), .width = .fill, .height = .fill });
        }
    }
};

/// What the frames of one kind did: how they spread, and what each did,
/// or the most of each counter for the frames at a turn, which differ.
pub const Kind = struct {
    frames: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
};

/// What a second of playing costs: the sum over every measured frame,
/// those at a turn among them, over the seconds they span.
pub const Second = struct {
    ns: u64,
    instructions: ?u64,
};

/// What `measure` saw: the frames between the turns of a second, those at
/// a turn, and where the bar ends.
pub const Measurement = struct {
    variant: Variant,
    depth: u32,
    frames: usize,
    warmup: usize,
    between: Kind,
    turn: ?Kind,
    second: Second,
    elements: usize,
    views: usize,
    quads: usize,
    /// The place the video is at after the last frame, in seconds.
    place: f32,
    /// The share of the track the bar shows, from its record or its
    /// plane, or null for a bar that was not found.
    bar: ?f32,
    bar_matches: bool,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads. `rows_rendered_per_frame` is
    /// the bodies a frame between two turns ran.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const between = measurement.between;
        const time = between.time;
        const instructions = between.instructions;
        const stats = between.stats;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"seek\",\"size\":\"{d}\",\"variant\":\"{t}\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"elements\":{d},\"views\":{d},\"quads\":{d},\"rows_rendered_per_frame\":{d}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"elements_laid_out_per_frame\":{d},\"segments_painted_per_frame\":{d},\"placements_per_frame\":{d},",
            .{
                measurement.depth,                                  measurement.variant,                             measurement.frames,
                measurement.warmup,                                 time.median,                                     time.p10,
                time.p90,                                           time.min,                                        time.max,
                if (instructions) |spread| spread.median else null, if (instructions) |spread| spread.min else null, if (instructions) |spread| spread.max else null,
                measurement.elements,                               measurement.views,                               measurement.quads,
                stats.views_rendered,                               stats.views_rendered,                            stats.layouts,
                stats.elements_laid_out,                            stats.segments_painted,                          stats.placements,
            },
        );
        if (measurement.turn) |turn| {
            try out.print(
                "\"turn_frames\":{d},\"turn_median_ns\":{d},\"turn_median_instructions\":{?d},\"turn_layouts_most\":{d},\"turn_views_rendered_most\":{d},",
                .{ turn.frames, turn.time.median, if (turn.instructions) |spread| spread.median else null, turn.stats.layouts, turn.stats.views_rendered },
            );
        } else try out.writeAll("\"turn_frames\":0,");
        try out.print("\"second_ns\":{d},\"second_instructions\":{?d},", .{ measurement.second.ns, measurement.second.instructions });
        try out.print("\"place\":{d},\"bar\":{?d},\"bar_matches\":{}}}\n", .{ measurement.place, measurement.bar, measurement.bar_matches });
    }
};

/// Measures `frames` frames with `meter` after `warmup` more, and counts
/// the frames at the turn of a second apart. A sample is what the platform
/// does at a frame: the clock moved by a sixtieth of a second, the
/// window's timers and its frame timers, and the frame. A frame at a turn
/// is one in which the video reached another whole second or a body ran.
/// It returns `error.SceneFailed` when a frame between two turns ran a
/// body or did other work than the first of them, when one of `glide` laid
/// out fewer tapes than there are views on the path, or one of another
/// variant laid out any, and when the bar does not end where the video is.
pub fn measure(gpa: std.mem.Allocator, io: Io, variant: Variant, depth: u32, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    if (depth == 0 or depth > max_depth) return fail("a depth of {d} is not from 1 to {d}", .{ depth, max_depth });
    if ((warmup + frames) / rate >= video_seconds) return fail("{d} frames run past the video of {d} seconds", .{ warmup + frames, video_seconds });
    const Window = zui.testing.Window;
    const player = try Player.createMade(gpa, io, .{ .width = 640, .height = 360, .count = pictures });
    defer player.destroy();
    const steps = variant == .step or variant == .transform;
    var window: Window = try .init(gpa, io, Layer, .{ .left = depth - 1, .player = player, .steps = steps }, .{
        .size = .{ .w = 1920, .h = 1080 },
        .sheet = if (variant == .transform) transform_source else source,
    });
    defer window.deinit();
    if (variant != .paused) player.play();
    try window.frame();

    var between: Samples = .{};
    defer between.deinit(gpa);
    var turns: Samples = .{};
    defer turns.deinit(gpa);
    try between.ensureTotalCapacity(gpa, frames);
    try turns.ensureTotalCapacity(gpa, frames);
    var between_stats: ?Window.FrameStats = null;
    var turn_most: ?Window.FrameStats = null;
    var sum_ns: u64 = 0;
    var sum_instructions: u64 = 0;
    // The views on the path: the player's controls are one view more than
    // the app's. Today each is measured and then placed, which lays out
    // more tapes than views, and a design that keeps the measure lays out
    // each once (`.audit/probes/seek-cost/keep-measure.patch`).
    const path_views = depth + 1;
    var second = secondOf(player, &window);
    for (1..warmup + frames + 1) |frame| {
        const now: Io.Timestamp = .fromNanoseconds(@intCast(@divFloor(frame * std.time.ns_per_s, rate)));
        const mark = try meter.start();
        try window.runTimers(now);
        try stepFrame(&window);
        try window.frame();
        const sample = try meter.stop(mark);

        const was = second;
        second = secondOf(player, &window);
        if (frame <= warmup) continue;
        sum_ns += sample.ns;
        sum_instructions += sample.instructions orelse 0;
        const stats = window.core.stats;
        if (second != was or stats.views_rendered != 0 or stats.event_passes != 0) {
            try turns.append(gpa, sample);
            turn_most = mostOf(turn_most orelse stats, stats);
            continue;
        }
        try between.append(gpa, sample);
        if (between_stats) |kept| {
            if (!std.meta.eql(kept, stats)) return fail("frame {d} did other work than the first between two turns: {any} then {any}", .{ frame, kept, stats });
        } else between_stats = stats;
        const is_laid_out = if (variant == .glide) stats.layouts >= path_views else stats.layouts == 0;
        if (!is_laid_out) return fail("frame {d} of {t} laid out {d} tapes", .{ frame, variant, stats.layouts });
    }
    if (between_stats == null) return fail("no frame came between two turns of a second", .{});

    const place = placeOf(player, &window);
    if (variant != .paused and @abs(place - (@as(f32, @floatFromInt(warmup + frames)) / rate)) > 2.0 / @as(f32, rate)) {
        return fail("the video is at {d} s after {d} frames", .{ place, warmup + frames });
    }
    const shown = try barOf(gpa, &window, variant);
    // A bar that steps shows where the video was when the body last ran,
    // at the turn of the second.
    const expected_place = switch (variant) {
        .glide, .transform => place,
        .step => @floor(place),
        .paused => 0,
    };
    const expected = expected_place / video_seconds;
    // A frame's step of the clock, as a share of the track, and the
    // pixel a fill's width snaps to.
    const one_frame: f32 = 1.0 / @as(f32, rate * video_seconds);
    const bar_matches = if (shown) |bar| @abs(bar.share - expected) <= one_frame + bar.pixel + 0.0001 else false;
    if (!bar_matches) return fail("the bar shows {?d} of the track where the video is at {d} of it", .{ if (shown) |bar| bar.share else null, expected });

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    var quads: usize = 0;
    for (records) |record| quads += @intFromBool(record.kind == .quad);
    var elements: usize = 0;
    for (window.core.views.items(.tape)) |*tape| elements += tape.nodes.len;
    const measured: u64 = @intCast(frames);
    return .{
        .variant = variant,
        .depth = depth,
        .frames = frames,
        .warmup = warmup,
        .between = .{ .frames = between.ns.items.len, .time = between.time(), .instructions = between.instructionSpread(), .stats = between_stats.? },
        .turn = if (turn_most) |most| .{ .frames = turns.ns.items.len, .time = turns.time(), .instructions = turns.instructionSpread(), .stats = most } else null,
        .second = .{
            .ns = sum_ns * rate / measured,
            .instructions = if (meter.counter != null) sum_instructions * rate / measured else null,
        },
        .elements = elements,
        .views = window.core.by_key.count(),
        .quads = quads,
        .place = place,
        .bar = if (shown) |bar| bar.share else null,
        .bar_matches = bar_matches,
    };
}

/// What `runFrameTimers` of the window does for a playing video: the
/// motions, the step of the videos, the turn of the controls' clocks, and
/// the screen held awake. Its other steps have nothing to do here.
///
/// A second caller of `runFrameTimers` in this program keeps the compiler
/// from inlining it into the gradients scene, as `pictures.zig` says, and
/// a second call of `animation.step` keeps it from inlining that step,
/// which costs the gradients scene 0.22% (`bench/compare.py --patch` of
/// this scene over c2d9f49e on "gradients radius" names `animation.step`
/// and `gradients.measure`). The step is inlined here instead, which
/// leaves the one call the compiler sees where it was.
fn stepFrame(window: *zui.testing.Window) !void {
    const core = &window.core;
    try @call(.always_inline, zui.animation.step, .{core});
    core.scene.videos.step(&core.scene, core.now);
    if (core.scene.videos.clocks.items.len != 0) zui.video.controls.tickClocks(core);
    zui.windowing.followVideos(core);
}

/// The most of each counter of `a` and `b`.
fn mostOf(a: zui.testing.Window.FrameStats, b: zui.testing.Window.FrameStats) zui.testing.Window.FrameStats {
    var most = a;
    inline for (@typeInfo(zui.testing.Window.FrameStats).@"struct".field_names) |name| {
        @field(most, name) = @max(@field(a, name), @field(b, name));
    }
    return most;
}

/// Where the video of `player` is on the window's clock, in seconds.
fn placeOf(player: *const Player, window: *const zui.testing.Window) f32 {
    const place = player.wanted_place orelse player.clock.placeAt(window.core.now);
    return @floatCast(@as(f64, @floatFromInt(place.nanoseconds)) / std.time.ns_per_s);
}

/// The whole second the video of `player` is in, which the controls' time
/// shows.
fn secondOf(player: *const Player, window: *const zui.testing.Window) i64 {
    return @intFromFloat(@floor(placeOf(player, window)));
}

/// What the seek bar shows: the share of its track, and the share one
/// pixel of the track is, which a width snaps to.
const Bar = struct {
    share: f32,
    pixel: f32,
};

/// What the seek bar shows: the width of the fill's record over the
/// track's, or for `transform` the scale of the thumb's plane, which no
/// pixel snaps. Null when the scene holds no such bar.
fn barOf(gpa: std.mem.Allocator, window: *const zui.testing.Window, variant: Variant) !?Bar {
    if (variant == .transform) {
        for (window.core.scene.spatial.items) |*spatial| {
            const planes = spatial.planes.items;
            if (planes.len == 1) return .{ .share = planes[0].transform.r0.x, .pixel = 0 };
        }
        return null;
    }
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    var track: ?zui.geometry.Rect = null;
    var fill: ?zui.geometry.Rect = null;
    for (records) |record| {
        if (record.kind != .quad) continue;
        if (std.meta.eql(record.color, zui.geometry.Color.rgb(bar_color))) fill = record.rect;
        if (std.meta.eql(record.color, zui.geometry.Color.rgb(track_color))) track = record.rect;
    }
    const whole = track orelse return null;
    // A fill of no width draws no record.
    const width = if (fill) |rect| rect.w else 0;
    return .{ .share = width / whole.w, .pixel = 1 / whole.w };
}

/// Says what a check of the scene found and returns the error that stops
/// the run, as `std.testing` reports a failed expectation, so that a test
/// names the check that failed and the program exits with it.
fn fail(comptime format: []const u8, args: anytype) error{SceneFailed} {
    std.debug.print("zui-bench: " ++ format ++ "\n", args);
    return error.SceneFailed;
}

/// Runs `measure` with a meter that reads the clock, and `counter` when
/// there is one, and prints what it saw as one line of JSON.
pub fn run(gpa: std.mem.Allocator, io: Io, variant: Variant, depth: u32, frames: usize, warmup: usize, counter: ?Counter) !void {
    const measurement = try measure(gpa, io, variant, depth, frames, warmup, try .init(io, counter, .{}));
    var buffer: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    try measurement.write(&stdout.interface);
    try stdout.interface.flush();
}

const testing = std.testing;

test "a gliding bar lays out the path each frame and runs no body, and ends where the video is" {
    const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
    for (depths) |depth| {
        const measurement = try measure(testing.allocator, testing.io, .glide, depth, 70, 2, meter);
        try testing.expect(measurement.bar_matches);
        try testing.expect(measurement.between.stats.layouts >= depth + 1);
        try testing.expectEqual(0, measurement.between.stats.views_rendered);
        try testing.expectEqual(depth + 1, measurement.views);
        try testing.expectEqual(1, measurement.turn.?.frames);
        try testing.expectEqual(0, measurement.turn.?.stats.views_rendered);
    }
}

test "a bar that steps runs the bodies on the path at the turn of a second and nothing between, and so does one that glides by a transform" {
    const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
    for ([_]Variant{ .step, .transform }) |variant| {
        const measurement = try measure(testing.allocator, testing.io, variant, 6, 70, 2, meter);
        try testing.expect(measurement.bar_matches);
        try testing.expectEqual(0, measurement.between.stats.layouts);
        try testing.expectEqual(0, measurement.between.stats.segments_painted);
        try testing.expect(measurement.turn.?.stats.views_rendered >= 7);
    }
}

test "a paused video lays out nothing and its bar stays at the start" {
    const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
    const still = try measure(testing.allocator, testing.io, .paused, 6, 70, 2, meter);
    try testing.expectEqual(0, still.between.stats.layouts);
    try testing.expectEqual(null, still.turn);
    try testing.expectEqual(0, still.bar.?);
}
