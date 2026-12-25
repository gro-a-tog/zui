//! Tests of a video through the whole frame: a body that shows a player,
//! the window's clock and frame timers, the table, the decoding task, and
//! the software renderer's image, read pixel by pixel. The players play
//! made-up pictures, so the tests run in a build with no FFmpeg.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const software = @import("../software/root.zig");
const style = @import("../style.zig");
const TestBackend = @import("../testing.zig").Backend;
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const video = @import("../video.zig");
const Wake = @import("../input/Wake.zig");
const WindowOf = @import("../Window.zig").Window;
const windowing = @import("../windowing.zig");
const Player = video.Player;

const white = [4]u8{ 0xff, 0xff, 0xff, 0xff };

fn at(milliseconds: i64) Io.Timestamp {
    return .fromNanoseconds(milliseconds * std.time.ns_per_ms);
}

/// The colors of the left and right half of made-up picture `index`.
fn left(index: u32) [4]u8 {
    return video.Made.colorsOf(index)[0];
}

fn right(index: u32) [4]u8 {
    return video.Made.colorsOf(index)[1];
}

/// A box that shows one player, in a box that may hide it.
const Screen = struct {
    pub const Props = struct {
        player: *Player,
        box: *const style.Box,
        look: video.Look = .{},
        is_hidden: *const bool = &false,
        runs: *u32,
        /// How often the body ran because the video woke it.
        woken: *u32,
    };

    pub fn render(_: *Screen, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        if (ui.wasWoken()) props.woken.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const around = ui.open(.{});
        defer ui.close(around);
        if (props.is_hidden.*) ui.styleVisibility(.hidden);
        ui.video(props.player, props.box.*, props.look);
    }
};

/// A window that the software renderer draws, which draws only the damage.
const DrawnWindow = WindowOf(struct {
    pub const Platform = TestBackend.Platform;
    pub const Renderer = software.Renderer;
    pub const Text = TestBackend.Text;
});

fn pixelAt(renderer: *const software.Renderer, x: usize, y: usize) [4]u8 {
    return renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4].*;
}

/// What the platform does when it takes a frame at `now`: the clock, the
/// frame timers, and a frame when the window needs one. Returns whether it
/// drew.
fn frameAt(window: anytype, now: Io.Timestamp) !bool {
    try window.runTimers(now);
    try window.runFrameTimers();
    if (!window.needsFrame()) return false;
    const undrawn = window.undrawn_frames;
    try window.frame();
    return window.undrawn_frames == undrawn;
}

const own_size: style.Box = .{};

test "a video shows its first picture until it plays, and then each picture at its time with no body run" {
    const gpa = testing.allocator;
    const player = try Player.createMade(gpa, testing.io, .{ .width = 20, .height = 10, .count = 10 });
    defer player.destroy();
    var runs: u32 = 0;
    var woken: u32 = 0;
    var window: DrawnWindow = try .init(gpa, testing.io, Screen, .{ .player = player, .box = &own_size, .runs = &runs, .woken = &woken }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();

    try testing.expect(try frameAt(&window, at(0)));
    try testing.expectEqual(white, pixelAt(&window.renderer, 5, 5));
    player.waitQueued(1);
    try testing.expect(try frameAt(&window, at(10)));
    try testing.expectEqual(left(0), pixelAt(&window.renderer, 5, 5));
    try testing.expectEqual(right(0), pixelAt(&window.renderer, 15, 5));
    try testing.expectEqual(white, pixelAt(&window.renderer, 25, 5));
    try testing.expectEqual(white, pixelAt(&window.renderer, 5, 15));

    player.waitQueued(Player.queue_len);
    try testing.expect(!try frameAt(&window, at(500)));
    try testing.expectEqual(@as(?Io.Timestamp, null), window.nextDeadline());

    player.play();
    try testing.expect(!try frameAt(&window, at(1000)));
    for (1..6) |turn| {
        const index: u32 = @intCast(turn);
        player.waitQueued(1);
        try testing.expectEqual(@as(?Io.Timestamp, at(1000 + 40 * @as(i64, index))), window.nextDeadline());
        try testing.expect(try frameAt(&window, at(1000 + 40 * @as(i64, index))));
        try testing.expectEqual(left(index), pixelAt(&window.renderer, 5, 5));
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try testing.expectEqual(0, window.core.stats.layouts);
        try testing.expectEqual(0, window.core.stats.segments_painted);
    }
    try testing.expectEqual(1, runs);

    player.pause();
    player.waitQueued(Player.queue_len);
    const decoded = player.decoded;
    try testing.expect(!try frameAt(&window, at(5000)));
    try testing.expectEqual(left(5), pixelAt(&window.renderer, 5, 5));
    try testing.expectEqual(@as(?Io.Timestamp, null), window.nextDeadline());
    try testing.expectEqual(decoded, player.decoded);
    try testing.expectEqual(1, runs);
}

test "a seek shows the picture at the place sought while the video is paused" {
    const gpa = testing.allocator;
    const player = try Player.createMade(gpa, testing.io, .{ .width = 20, .height = 10, .count = 20 });
    defer player.destroy();
    var runs: u32 = 0;
    var woken: u32 = 0;
    var window: DrawnWindow = try .init(gpa, testing.io, Screen, .{ .player = player, .box = &own_size, .runs = &runs, .woken = &woken }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    try testing.expect(try frameAt(&window, at(0)));
    player.waitQueued(1);
    try testing.expect(try frameAt(&window, at(10)));

    player.seek(.fromMilliseconds(490));
    player.waitQueued(1);
    try testing.expect(try frameAt(&window, at(20)));
    try testing.expectEqual(left(12), pixelAt(&window.renderer, 5, 5));
    try testing.expectEqual(.paused, player.state);
    try testing.expectEqual(1, runs);
}

test "a new picture damages the video's box and nothing else" {
    const gpa = testing.allocator;
    const player = try Player.createMade(gpa, testing.io, .{ .width = 20, .height = 10, .count = 10 });
    defer player.destroy();
    var runs: u32 = 0;
    var woken: u32 = 0;
    const box: style.Box = .{ .margin = .{ .left = .{ .fixed = 30 }, .top = .{ .fixed = 20 } } };
    var window: TestWindow = try .init(gpa, testing.io, Screen, .{ .player = player, .box = &box, .runs = &runs, .woken = &woken }, .{ .size = .{ .w = 100, .h = 60 }, .has_damage = true });
    defer window.deinit();
    try testing.expect(try frameAt(&window, at(0)));
    // The test window's renderer draws no record, so nothing started the
    // decoding.
    player.begin(.{});
    player.play();
    player.waitQueued(1);
    try testing.expect(try frameAt(&window, at(10)));
    window.core.scene.damage.clear();

    player.waitQueued(1);
    try testing.expect(try frameAt(&window, at(50)));
    try testing.expectEqualSlices(scene.PixelRect, &.{.{ .x = 30, .y = 20, .w = 20, .h = 10 }}, window.core.scene.damage.rects());
    try testing.expectEqual(1, runs);
}

test "a video that is hidden stays on its picture and decodes nothing, and goes on when it shows" {
    const gpa = testing.allocator;
    const player = try Player.createMade(gpa, testing.io, .{ .width = 20, .height = 10, .count = 50 });
    defer player.destroy();
    var runs: u32 = 0;
    var woken: u32 = 0;
    var is_hidden = false;
    var window: DrawnWindow = try .init(gpa, testing.io, Screen, .{ .player = player, .box = &own_size, .is_hidden = &is_hidden, .runs = &runs, .woken = &woken }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    try testing.expect(try frameAt(&window, at(0)));
    player.play();
    player.waitQueued(1);
    try testing.expect(try frameAt(&window, at(10)));
    player.waitQueued(1);
    try testing.expect(try frameAt(&window, at(50)));
    try testing.expectEqual(left(1), pixelAt(&window.renderer, 5, 5));

    is_hidden = true;
    window.invalidate();
    try testing.expect(try frameAt(&window, at(60)));
    try testing.expectEqual(white, pixelAt(&window.renderer, 5, 5));
    player.waitQueued(Player.queue_len);
    const decoded = player.decoded;
    const shown = player.stats.shown;
    for ([_]i64{ 90, 130, 2000 }) |now| {
        try testing.expect(!try frameAt(&window, at(now)));
    }
    try testing.expectEqual(decoded, player.decoded);
    try testing.expectEqual(shown, player.stats.shown);
    try testing.expectEqual(@as(?Io.Timestamp, null), window.nextDeadline());

    is_hidden = false;
    window.invalidate();
    try testing.expect(try frameAt(&window, at(2010)));
    try testing.expect(try frameAt(&window, at(2020)));
    try testing.expectEqual(left(2), pixelAt(&window.renderer, 5, 5));
    player.waitQueued(1);
    try testing.expect(try frameAt(&window, at(2060)));
    try testing.expectEqual(left(3), pixelAt(&window.renderer, 5, 5));
}

/// A wake queue whose posts a test counts.
var notified: std.atomic.Value(u32) = .init(0);

fn notify(_: *Wake, _: Io) void {
    _ = notified.fetchAdd(1, .monotonic);
}

test "the end of a video wakes its view once, and a video that loops wakes none" {
    const gpa = testing.allocator;
    const io = testing.io;
    const player = try Player.createMade(gpa, io, .{ .width = 20, .height = 10, .count = 3 });
    defer player.destroy();
    var runs: u32 = 0;
    var woken: u32 = 0;
    var queue: Wake = .init(notify);
    var window: DrawnWindow = try .init(gpa, io, Screen, .{ .player = player, .box = &own_size, .runs = &runs, .woken = &woken }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff), .wake = &queue });
    defer window.deinit();
    try testing.expect(try frameAt(&window, at(0)));
    player.play();

    var tokens: [Wake.capacity]Wake.Token = undefined;
    var now: i64 = 0;
    while (now < 400) : (now += 20) {
        player.waitQueued(1);
        _ = try frameAt(&window, at(now));
        try window.wake(queue.drain(io, &tokens));
    }
    try testing.expectEqual(.ended, player.state);
    try testing.expectEqual(left(2), pixelAt(&window.renderer, 5, 5));
    try testing.expectEqual(1, woken);
    try testing.expectEqual(1, player.stats.ends);
    try testing.expectEqual(@as(?Io.Timestamp, null), window.nextDeadline());

    player.setLooping(true);
    player.play();
    var shown_first: u32 = 0;
    while (now < 1000) : (now += 20) {
        player.waitQueued(1);
        _ = try frameAt(&window, at(now));
        try window.wake(queue.drain(io, &tokens));
        if (std.mem.eql(u8, &pixelAt(&window.renderer, 5, 5), &left(0))) shown_first += 1;
    }
    try testing.expectEqual(.playing, player.state);
    try testing.expect(shown_first >= 3);
    try testing.expectEqual(1, woken);
}

test "a video fits its box as its look says and is turned as its file says" {
    const gpa = testing.allocator;
    // Stored 20 by 10, and shown after a quarter turn as 10 by 20: the
    // stored left half is the top.
    const player = try Player.createMade(gpa, testing.io, .{ .width = 20, .height = 10, .count = 2, .turns = 1 });
    defer player.destroy();
    try testing.expectEqual([2]u32{ 10, 20 }, player.size());
    var runs: u32 = 0;
    var woken: u32 = 0;
    var box: style.Box = .{};
    var window: DrawnWindow = try .init(gpa, testing.io, Screen, .{ .player = player, .box = &box, .runs = &runs, .woken = &woken }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    try testing.expect(try frameAt(&window, at(0)));
    player.waitQueued(1);
    try testing.expect(try frameAt(&window, at(10)));
    try testing.expectEqual(left(0), pixelAt(&window.renderer, 5, 5));
    try testing.expectEqual(right(0), pixelAt(&window.renderer, 5, 15));
    try testing.expectEqual(white, pixelAt(&window.renderer, 15, 5));
    try testing.expectEqual(white, pixelAt(&window.renderer, 5, 25));

    // In a box 40 by 40 it is contained: 20 by 40, in the middle.
    box = .{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 } };
    window.invalidate();
    try testing.expect(try frameAt(&window, at(20)));
    try testing.expectEqual(white, pixelAt(&window.renderer, 5, 20));
    try testing.expectEqual(left(0), pixelAt(&window.renderer, 20, 10));
    try testing.expectEqual(right(0), pixelAt(&window.renderer, 20, 30));
    try testing.expectEqual(white, pixelAt(&window.renderer, 35, 20));
}

test "a video that covers its box shows the middle of its picture" {
    const gpa = testing.allocator;
    const player = try Player.createMade(gpa, testing.io, .{ .width = 40, .height = 10, .count = 2 });
    defer player.destroy();
    var runs: u32 = 0;
    var woken: u32 = 0;
    // The picture is 40 by 10 and the box 20 by 10, so the box shows the
    // middle half: the end of the left color and the start of the right.
    const box: style.Box = .{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 } };
    var window: DrawnWindow = try .init(gpa, testing.io, Screen, .{ .player = player, .box = &box, .look = .{ .fit = .cover }, .runs = &runs, .woken = &woken }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    try testing.expect(try frameAt(&window, at(0)));
    player.waitQueued(1);
    try testing.expect(try frameAt(&window, at(10)));
    try testing.expectEqual(left(0), pixelAt(&window.renderer, 5, 5));
    try testing.expectEqual(right(0), pixelAt(&window.renderer, 15, 5));
    try testing.expectEqual(white, pixelAt(&window.renderer, 25, 5));
}

/// One player in a box of `look` and the class `picture`, which a box of
/// `clip` and the class `clip` holds when there is one.
const Cornered = struct {
    pub const Props = struct { player: *Player, look: *const style.Box, clip: ?*const style.Box, fit: *const video.Look };

    pub fn render(_: *Cornered, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(4) });
        defer ui.close(page);
        var holder: style.Box = if (props.clip) |look| look.* else .{};
        if (props.clip != null) holder.classes = &.{.fromName("clip")};
        const around = ui.open(holder);
        defer ui.close(around);
        var look = props.look.*;
        look.classes = &.{.fromName("picture")};
        ui.video(props.player, look, props.fit.*);
    }
};

/// What a window of 100 by 100 device pixels, `scale` to a logical one,
/// shows of the first picture of a video 40 by 20 in a `Cornered` under
/// `sheet`. The caller owns the pixels.
fn drawCornered(scale: f32, look: style.Box, clip: ?style.Box, fit: video.Look, sheet: []const u8) ![]u8 {
    const gpa = testing.allocator;
    const player = try Player.createMade(gpa, testing.io, .{ .width = 40, .height = 20, .count = 1 });
    defer player.destroy();
    const side = 100 / scale;
    var window: DrawnWindow = try .init(gpa, testing.io, Cornered, .{ .player = player, .look = &look, .clip = if (clip) |*around| around else null, .fit = &fit }, .{ .size = .{ .w = side, .h = side }, .scale = scale, .background = .rgb(0xffffff), .sheet = sheet });
    defer window.deinit();
    try testing.expect(try frameAt(&window, at(0)));
    // The first frame that shows a video starts its decoding, and a wait for
    // the picture of one that shows nowhere never ends.
    try testing.expect(player.task != null);
    player.waitQueued(1);
    try testing.expect(try frameAt(&window, at(10)));
    return gpa.dupe(u8, window.renderer.pixels());
}

/// Expects that a video in a box of `rounded` shows as it does in a square
/// box inside a rounded clip of that box, and that the corners cut it.
fn expectCutAsClipped(scale: f32, rounded: style.Box, fit: video.Look, sheet: []const u8, clip_sheet: []const u8) !void {
    const gpa = testing.allocator;
    var box = rounded;
    box.radius = .{};
    var clip = rounded;
    clip.clip = true;
    const drawn = try drawCornered(scale, rounded, null, fit, sheet);
    defer gpa.free(drawn);
    const expected = try drawCornered(scale, box, clip, fit, clip_sheet);
    defer gpa.free(expected);
    const square = try drawCornered(scale, box, null, fit, "");
    defer gpa.free(square);
    var cut: usize = 0;
    for (drawn, expected, square) |got, want, uncut| {
        try testing.expect(@max(got, want) - @min(got, want) <= 1);
        if (want != uncut) cut += 1;
    }
    try testing.expect(cut > 0);
}

test "a video that does not fill its box is cut by the box's round corners, as a rounded clip of that box cuts it" {
    const cases = [_]struct { fit: video.Look, height: f32 = 40, radius: geometry.Corners }{
        // Bars of 10 above and below it, and corners that reach past them.
        .{ .fit = .{ .fit = .contain }, .radius = .all(20) },
        .{ .fit = .{ .fit = .contain }, .radius = .{ .top_left = 16, .top_right = 9, .bottom_right = 20, .bottom_left = 0 } },
        // A bar on one side of it.
        .{ .fit = .{ .fit = .contain, .position = .top_left }, .radius = .all(14) },
        .{ .fit = .{ .fit = .none }, .height = 30, .radius = .all(15) },
        // It fills the box.
        .{ .fit = .{ .fit = .cover }, .radius = .all(16) },
        .{ .fit = .{ .fit = .fill }, .radius = .all(20) },
    };
    for (cases, 0..) |case, index| for ([_]f32{ 1, 2 }) |scale| {
        errdefer std.debug.print("case {d} at scale {d}\n", .{ index, scale });
        try expectCutAsClipped(scale, .{ .width = .{ .fixed = 40 }, .height = .{ .fixed = case.height }, .radius = case.radius }, case.fit, "", "");
    };
}

test "the corners that a sheet rounds by an ellipse cut a video that does not fill its box" {
    const box: style.Box = .{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 } };
    for ([_]f32{ 1, 2 }) |scale| {
        try expectCutAsClipped(scale, box, .{ .fit = .contain }, ".picture { border-radius: 20px / 16px }", ".clip { border-radius: 20px / 16px }");
        try expectCutAsClipped(scale, box, .{ .fit = .contain }, ".picture { border-radius: 50% }", ".clip { border-radius: 50% }");
    }
}

test "a warm frame of a playing video allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var decoding: testing.FailingAllocator = .init(testing.allocator, .{});
    const player = try Player.createMade(decoding.allocator(), testing.io, .{ .width = 20, .height = 10, .count = 200 });
    defer player.destroy();
    var runs: u32 = 0;
    var woken: u32 = 0;
    var window: DrawnWindow = try .init(failing.allocator(), testing.io, Screen, .{ .player = player, .box = &own_size, .runs = &runs, .woken = &woken }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    try testing.expect(try frameAt(&window, at(0)));
    player.play();
    // Every slot holds a picture once, and the lists of the frame have
    // their capacity.
    var now: i64 = 0;
    while (now < 40 * 2 * Player.slot_count) : (now += 40) {
        player.waitQueued(1);
        _ = try frameAt(&window, at(now));
    }
    player.waitQueued(Player.queue_len);
    const before = failing;
    const decoded = decoding;
    const shown = player.stats.shown;
    for (0..20) |_| {
        now += 40;
        try testing.expect(try frameAt(&window, at(now)));
        player.waitQueued(Player.queue_len);
    }
    try testing.expectEqual(shown + 20, player.stats.shown);
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.deallocations, failing.deallocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    try testing.expectEqual(decoded.allocations, decoding.allocations);
    try testing.expectEqual(decoded.deallocations, decoding.deallocations);
    try testing.expectEqual(1, runs);
}

test "a playing video keeps the screen awake, and a paused or ended one lets it go, with nothing for the program to call" {
    const gpa = testing.allocator;
    const io = testing.io;
    const player = try Player.createMade(gpa, io, .{ .width = 20, .height = 10, .count = 3 });
    defer player.destroy();
    var runs: u32 = 0;
    var woken: u32 = 0;
    var queue: Wake = .init(notify);
    var window: DrawnWindow = try .init(gpa, io, Screen, .{ .player = player, .box = &own_size, .runs = &runs, .woken = &woken }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff), .wake = &queue });
    defer window.deinit();
    const shell = &window.core.shell;
    var tokens: [Wake.capacity]Wake.Token = undefined;

    try testing.expect(try frameAt(&window, at(0)));
    player.waitQueued(1);
    _ = try frameAt(&window, at(10));
    try testing.expectEqual(null, shell.asked.awake);
    try testing.expectEqual(0, shell.awake_holds);

    player.play();
    _ = try frameAt(&window, at(20));
    try testing.expectEqual(true, shell.asked.awake);
    try testing.expectEqual(1, shell.awake_holds);
    shell.asked = .{};
    player.waitQueued(1);
    _ = try frameAt(&window, at(60));
    try testing.expect(shell.asked.isEmpty());

    player.pause();
    _ = try frameAt(&window, at(80));
    try testing.expectEqual(false, shell.asked.awake);
    try testing.expectEqual(0, shell.awake_holds);
    shell.asked = .{};

    windowing.holdAwakeOf(&window.core);
    shell.asked = .{};
    player.play();
    var now: i64 = 100;
    while (player.state != .ended and now < 1000) : (now += 20) {
        player.waitQueued(1);
        _ = try frameAt(&window, at(now));
        try window.wake(queue.drain(io, &tokens));
    }
    try testing.expectEqual(.ended, player.state);
    try testing.expectEqual(1, shell.awake_holds);
    try testing.expect(shell.asked.isEmpty());

    _ = try frameAt(&window, at(now));
    try testing.expect(!shell.has_video_hold);
    windowing.releaseAwakeOf(&window.core);
    try testing.expectEqual(false, shell.asked.awake);
    try testing.expectEqual(0, shell.awake_holds);
}

const frost = [_]style.Filter{.{ .blur = 4 }};
const kept_colors = [_]style.Filter{.{ .opacity = 1 }};
const whole: style.ClipPath = .{ .shape = .{ .inset = .{} } };

/// A video inside an element whose look makes an effect group.
const Grouped = struct {
    pub const Props = struct {
        player: *Player,
        around: *const style.Box,
    };

    pub fn render(_: *Grouped, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
        defer ui.close(page);
        const around = ui.open(props.around.*);
        defer ui.close(around);
        ui.video(props.player, .{}, .{});
    }
};

/// Expects the pixel at 25, 25, inside the video of `Grouped`, to show
/// the left half of picture `index`, within a step in each channel, as a
/// group's texture rounds a color it composites.
fn expectLeftOf(renderer: *const software.Renderer, index: u32) !void {
    const got = pixelAt(renderer, 25, 25);
    for (got, left(index)) |a, b| {
        if (@max(a, b) - @min(a, b) <= 1) continue;
        std.debug.print("the video shows {any} where picture {d} is {any}\n", .{ got, index, left(index) });
        return error.TestUnexpectedResult;
    }
}

test "a video inside an effect group shows each new picture as it comes" {
    const gpa = testing.allocator;
    const looks = [_]style.Box{
        .{ .backdrop_filter = &frost },
        .{ .filter = &kept_colors },
        .{ .clip_path = &whole },
    };
    for (&looks) |*look| {
        const player = try Player.createMade(gpa, testing.io, .{ .width = 20, .height = 10, .count = 50 });
        defer player.destroy();
        var window: DrawnWindow = try .init(gpa, testing.io, Grouped, .{ .player = player, .around = look }, .{ .size = .{ .w = 100, .h = 60 }, .background = .rgb(0xffffff) });
        defer window.deinit();
        try testing.expect(try frameAt(&window, at(0)));
        player.waitQueued(1);
        try testing.expect(try frameAt(&window, at(10)));
        try expectLeftOf(&window.renderer, 0);
        // The clock starts at the frame after the play.
        player.play();
        try testing.expect(!try frameAt(&window, at(10)));
        for (1..4) |turn| {
            const index: u32 = @intCast(turn);
            player.waitQueued(1);
            try testing.expect(try frameAt(&window, at(10 + 40 * @as(i64, index))));
            try expectLeftOf(&window.renderer, index);
        }
    }
}

test "a rule of the sheet that matches a video keeps the size the body gave it" {
    const gpa = testing.allocator;
    const cases = [_]struct { box: style.Box = .{}, sheet: []const u8, size: geometry.Size }{
        .{ .box = .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 50 } }, .sheet = ".picture { color: red }", .size = .{ .w = 60, .h = 50 } },
        .{ .box = .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 50 } }, .sheet = ".picture { width: 30px }", .size = .{ .w = 30, .h = 50 } },
        // A side left to the video follows the other by its ratio.
        .{ .sheet = ".picture { color: red }", .size = .{ .w = 40, .h = 20 } },
        .{ .sheet = ".picture { width: 30px }", .size = .{ .w = 30, .h = 15 } },
    };
    for (cases) |case| {
        const player = try Player.createMade(gpa, testing.io, .{ .width = 40, .height = 20, .count = 1 });
        defer player.destroy();
        var window: DrawnWindow = try .init(gpa, testing.io, Cornered, .{ .player = player, .look = &case.box, .clip = null, .fit = &.{} }, .{ .size = .{ .w = 100, .h = 100 }, .sheet = case.sheet });
        defer window.deinit();
        try window.frame();
        const rects = window.core.views.items(.tape)[0].nodes.items(.rect);
        const shown = rects[rects.len - 1];
        try testing.expectEqual(case.size, geometry.Size{ .w = shown.w, .h = shown.h });
    }
}
