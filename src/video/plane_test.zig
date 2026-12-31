//! Tests of a video in a plane, which an element with a transform draws
//! through: the software renderer's pixels beside those of a still picture of
//! the same texels, and the frames, the damage and the bodies that a new
//! picture there costs.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const gpa = testing.allocator;
const image = @import("../image.zig");
const scene = @import("../scene.zig");
const software = @import("../software/root.zig");
const space = @import("../space.zig");
const style = @import("../style.zig");
const TestBackend = @import("../testing.zig").Backend;
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const video = @import("../video.zig");
const WindowOf = @import("../Window.zig").Window;
const Mat4 = space.Mat4;
const Player = video.Player;

const paper = [4]u8{ 0xff, 0xff, 0xff, 0xff };

/// A window that the software renderer draws, which draws only the damage.
const DrawnWindow = WindowOf(struct {
    pub const Platform = TestBackend.Platform;
    pub const Renderer = software.Renderer;
    pub const Text = TestBackend.Text;
});

fn at(milliseconds: i64) Io.Timestamp {
    return .fromNanoseconds(milliseconds * std.time.ns_per_ms);
}

/// What the platform does when it takes a frame at `now`. Returns whether the
/// window drew.
fn frameAt(window: anytype, now: Io.Timestamp) !bool {
    try window.runTimers(now);
    try window.runFrameTimers();
    if (!window.needsFrame()) return false;
    const undrawn = window.undrawn_frames;
    try window.frame();
    return window.undrawn_frames == undrawn;
}

/// The colors of the left and right half of made-up picture `index`.
fn left(index: u32) [4]u8 {
    return video.Made.colorsOf(index)[0];
}

fn right(index: u32) [4]u8 {
    return video.Made.colorsOf(index)[1];
}

fn pixelAt(window: *const DrawnWindow, x: usize, y: usize) [4]u8 {
    return window.renderer.pixels()[(y * window.renderer.size[0] + x) * 4 ..][0..4].*;
}

/// What a card shows.
const Shown = union(enum) { player: *Player, picture: image.Handle };

/// What a card shows, in a view of its own.
const Inner = struct {
    pub const Props = struct { shown: *const ?Shown, box: *const style.Box, fit: video.Look };

    pub fn render(_: *Inner, ui: *Ui, props: Props) !void {
        declare(ui, props.shown.* orelse return, props.box.*, props.fit);
    }

    fn declare(ui: *Ui, shown: Shown, box: style.Box, fit: video.Look) void {
        switch (shown) {
            .player => |player| ui.video(player, box, fit),
            .picture => |handle| _ = ui.image(.{ .handle = handle }, box, .{ .fit = fit.fit, .position = fit.position }),
        }
    }
};

/// A video or a picture in a card that a transform moves, seen through a
/// perspective, with a bar over the lower part of what it shows or a plane
/// that passes through it. `slot` puts what it shows in a view of its own.
const Card = struct {
    pub const Props = struct {
        shown: *const ?Shown,
        turn: *const Mat4,
        box: *const style.Box = &.{},
        fit: video.Look = .{},
        card: *const style.Box = &.{},
        has_bar: bool = false,
        is_crossed: bool = false,
        slot: ?*const style.Box = null,
        runs: *u32,
    };

    pub fn render(_: *Card, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 300, .transform_style = if (props.is_crossed) .preserve_3d else .flat });
        defer ui.close(page);
        if (props.is_crossed) ui.close(ui.open(.{ .width = .{ .fixed = 90 }, .height = .{ .fixed = 30 }, .margin = .{ .bottom = .{ .fixed = -30 } }, .background = .rgb(0x335577), .transform = .rotationY(-0.6) }));
        var look = props.card.*;
        look.transform = props.turn.*;
        const card = ui.open(look);
        defer ui.close(card);
        if (props.slot) |slot| {
            _ = ui.mount(Inner, .{ .shown = props.shown, .box = props.box, .fit = props.fit }, slot.*);
        } else Inner.declare(ui, props.shown.* orelse return, props.box.*, props.fit);
        if (props.has_bar) ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 10 }, .margin = .{ .top = .{ .fixed = -10 } }, .background = .rgb(0x102030) }));
    }
};

/// The picture that `Made` makes first for `made`, turned upright, as the
/// window's images take it.
fn uprightPicture(made: video.Made) !image.Image {
    var source = made;
    var stored: Player.Picture = .{};
    defer stored.deinit(gpa);
    try testing.expect(try source.next(gpa, &stored, .rgba));
    const is_sideways = made.turns % 2 == 1;
    const width = if (is_sideways) made.height else made.width;
    const height = if (is_sideways) made.width else made.height;
    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    for (0..height) |y| for (0..width) |x| {
        const from: [2]usize = switch (made.turns) {
            0 => .{ x, y },
            1 => .{ y, made.height - 1 - x },
            2 => .{ made.width - 1 - x, made.height - 1 - y },
            3 => .{ made.width - 1 - y, x },
        };
        pixels[(y * width + x) * 4 ..][0..4].* = stored.bytes[(from[1] * made.width + from[0]) * 4 ..][0..4].*;
    };
    return .{ .width = width, .height = height, .pixels = pixels };
}

const Looks = struct {
    turn: Mat4,
    turns: u2 = 0,
    box: style.Box = .{},
    fit: video.Look = .{},
    card: style.Box = .{},
    is_crossed: bool = false,
    slot: ?style.Box = null,
    scale: f32 = 1,
};

/// Fails unless a video drawn as `looks` says has the pixels of a still
/// picture of its texels.
fn expectAsPicture(looks: Looks) !void {
    const made: video.Made = .{ .width = 80, .height = 40, .count = 4, .turns = looks.turns };
    const player = try Player.createMade(gpa, testing.io, made);
    defer player.destroy();
    var pixels: [2][]u8 = undefined;
    var drawn: usize = 0;
    defer for (pixels[0..drawn]) |kept| gpa.free(kept);
    for (&pixels, 0..) |*kept, index| {
        var shown: ?Shown = if (index == 0) .{ .player = player } else null;
        var runs: u32 = 0;
        var window: DrawnWindow = try .init(gpa, testing.io, Card, .{ .shown = &shown, .turn = &looks.turn, .box = &looks.box, .fit = looks.fit, .card = &looks.card, .is_crossed = looks.is_crossed, .slot = if (looks.slot) |*slot| slot else null, .runs = &runs }, .{
            .size = .{ .w = 140, .h = 120 },
            .scale = looks.scale,
            .background = .rgb(0xffffff),
        });
        defer window.deinit();
        if (index == 1) shown = .{ .picture = try window.addImage(try uprightPicture(made)) };
        window.invalidate();
        _ = try frameAt(&window, at(0));
        if (index == 0) player.waitQueued(1);
        _ = try frameAt(&window, at(10));
        kept.* = try gpa.dupe(u8, window.renderer.pixels());
        drawn += 1;
    }
    var covered: usize = 0;
    var i: usize = 0;
    while (i < pixels[0].len) : (i += 4) {
        const got = pixels[0][i..][0..4];
        const expected = pixels[1][i..][0..4];
        covered += @intFromBool(!std.mem.eql(u8, expected, &paper));
        for (got, expected) |a, b| if (@max(a, b) - @min(a, b) > 1) {
            const pixel = i / 4;
            const width: usize = @intFromFloat(140 * looks.scale);
            std.debug.print("pixel {d}, {d}: the video is {any} and the picture {any}\n", .{ pixel % width, pixel / width, got.*, expected.* });
            return error.TestExpectedEqual;
        };
    }
    if (looks.card.opacity == 0) return testing.expectEqual(0, covered);
    try testing.expect(covered > pixels[0].len / 4 / 20);
}

const tilt: Mat4 = Mat4.rotationY(0.7).times(.rotationX(0.3));

test "a video in a plane draws as a picture of its texels does there, whichever way its file turns it" {
    for ([_]f32{ 1, 2 }) |scale| for ([_]u2{ 0, 1, 2, 3 }) |turns| {
        try expectAsPicture(.{ .turn = tilt, .turns = turns, .scale = scale });
    };
    for ([_]Mat4{
        .translation(.{ .x = 7.5, .y = -4.25, .z = 0 }),
        .scaling(.{ .x = 1.3, .y = 0.7, .z = 1 }),
        .rotationZ(0.5),
        .rotationY(2.6),
    }) |turn| try expectAsPicture(.{ .turn = turn });
}

test "a video in a plane is cut to its box and its round corners as a picture is" {
    const box: style.Box = .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .radius = .{ .top_left = 24, .top_right = 6, .bottom_right = 30, .bottom_left = 0 } };
    for ([_]video.Look{ .{ .fit = .cover }, .{ .fit = .contain }, .{ .fit = .cover, .position = .{ .x = .{ .percent = 0.3 }, .y = .{ .percent = 0.3 } } } }) |fit| {
        try expectAsPicture(.{ .turn = tilt, .box = box, .fit = fit });
        try expectAsPicture(.{ .turn = tilt, .box = box, .fit = fit, .turns = 1, .scale = 2 });
    }
}

test "a plane that passes through a video's splits it where it splits a picture" {
    for ([_]f32{ 1, 2 }) |scale| {
        try expectAsPicture(.{ .turn = tilt, .is_crossed = true, .scale = scale });
        try expectAsPicture(.{ .turn = tilt, .is_crossed = true, .scale = scale, .box = .{ .radius = .all(20) }, .turns = 3 });
    }
}

test "a video in a plane fades with it, and a group and a rounded clip around it change it as they change a picture" {
    var faded: style.Box = .{ .opacity = 0.4 };
    try expectAsPicture(.{ .turn = tilt, .card = faded });
    try expectAsPicture(.{ .turn = tilt, .card = faded, .slot = .{} });
    // A view in an element that shows nothing takes its opacity by itself.
    faded = .{ .opacity = 0 };
    try expectAsPicture(.{ .turn = tilt, .card = faded, .slot = .{} });
    faded = .{ .filter = &.{.{ .brightness = 0.5 }} };
    try expectAsPicture(.{ .turn = tilt, .card = faded });
    try expectAsPicture(.{ .turn = tilt, .box = .{ .opacity = 0.6, .width = .{ .fixed = 80 }, .height = .{ .fixed = 40 } }, .card = .{ .clip = true, .radius = .all(14) } });
}

test "an element that goes to a plane and back shows its video in every frame, in the same pixels at both ends" {
    for ([_]f32{ 1, 1.5, 2 }) |scale| for ([_]style.Box{ .{}, .{ .width = .{ .fixed = 61 }, .height = .{ .fixed = 47 }, .radius = .all(13) } }) |box| {
        const player = try Player.createMade(gpa, testing.io, .{ .width = 80, .height = 40, .count = 4 });
        defer player.destroy();
        const shown: ?Shown = .{ .player = player };
        var turn: Mat4 = .identity;
        var runs: u32 = 0;
        var window: DrawnWindow = try .init(gpa, testing.io, Card, .{ .shown = &shown, .turn = &turn, .box = &box, .fit = .{ .fit = .cover }, .runs = &runs }, .{ .size = .{ .w = 140, .h = 120 }, .scale = scale, .background = .rgb(0xffffff) });
        defer window.deinit();
        try testing.expect(try frameAt(&window, at(0)));
        player.waitQueued(1);
        try testing.expect(try frameAt(&window, at(10)));
        const flat = try gpa.dupe(u8, window.renderer.pixels());
        defer gpa.free(flat);
        for ([_]f32{ 0.00001, 0.4, 0.8, 0.4, 0.00001, 0 }, 1..) |angle, step| {
            turn = if (angle == 0) .identity else .rotationY(angle);
            window.invalidate();
            try testing.expect(try frameAt(&window, at(10 + 16 * @as(i64, @intCast(step)))));
            const middle: usize = @intFromFloat(70 * scale);
            const row: usize = @intFromFloat(60 * scale);
            const aside: usize = @intFromFloat(12 * scale);
            try testing.expectEqual(left(0), pixelAt(&window, middle - aside, row));
            try testing.expectEqual(right(0), pixelAt(&window, middle + aside, row));
            if (angle > 0.0001) continue;
            for (flat, window.renderer.pixels()) |a, b| try testing.expect(@max(a, b) - @min(a, b) <= 1);
        }
    };
}

test "a playing video in a plane shows each new picture with no body run, under what is painted over it, and a paused one asks for no frame" {
    const player = try Player.createMade(gpa, testing.io, .{ .width = 80, .height = 40, .count = 10 });
    defer player.destroy();
    var shown: ?Shown = .{ .player = player };
    const turn: Mat4 = .rotationY(0.5);
    var runs: u32 = 0;
    var window: DrawnWindow = try .init(gpa, testing.io, Card, .{ .shown = &shown, .turn = &turn, .has_bar = true, .runs = &runs }, .{ .size = .{ .w = 140, .h = 120 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    try testing.expect(try frameAt(&window, at(0)));
    try testing.expectEqual(paper, pixelAt(&window, 50, 60));
    player.waitQueued(1);
    try testing.expect(try frameAt(&window, at(10)));
    try testing.expectEqual(left(0), pixelAt(&window, 50, 60));
    try testing.expect(!try frameAt(&window, at(500)));
    try testing.expectEqual(@as(?Io.Timestamp, null), window.nextDeadline());

    player.play();
    try testing.expect(!try frameAt(&window, at(1000)));
    for (1..6) |index| {
        player.waitQueued(1);
        const now = at(1000 + 40 * @as(i64, @intCast(index)));
        try testing.expectEqual(@as(?Io.Timestamp, now), window.nextDeadline());
        try testing.expect(try frameAt(&window, now));
        try testing.expectEqual(left(@intCast(index)), pixelAt(&window, 50, 60));
        try testing.expectEqual(right(@intCast(index)), pixelAt(&window, 90, 60));
        try testing.expectEqual([4]u8{ 0x10, 0x20, 0x30, 0xff }, pixelAt(&window, 50, 74));
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try testing.expectEqual(0, window.core.stats.layouts);
        try testing.expectEqual(0, window.core.stats.segments_painted);
    }
    try testing.expectEqual(1, runs);
    player.pause();
    player.waitQueued(Player.queue_len);
    try testing.expect(!try frameAt(&window, at(5000)));
    try testing.expectEqual(@as(?Io.Timestamp, null), window.nextDeadline());
    try testing.expectEqual(left(5), pixelAt(&window, 50, 60));
}

test "a player that is gone draws nothing in a plane" {
    const player = try Player.createMade(gpa, testing.io, .{ .width = 80, .height = 40, .count = 4 });
    var is_gone = false;
    defer if (!is_gone) player.destroy();
    var shown: ?Shown = .{ .player = player };
    const turn: Mat4 = .rotationY(0.5);
    var runs: u32 = 0;
    var window: DrawnWindow = try .init(gpa, testing.io, Card, .{ .shown = &shown, .turn = &turn, .runs = &runs }, .{ .size = .{ .w = 140, .h = 120 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    _ = try frameAt(&window, at(0));
    player.waitQueued(1);
    _ = try frameAt(&window, at(10));
    try testing.expectEqual(left(0), pixelAt(&window, 50, 60));
    player.destroy();
    is_gone = true;
    window.core.scene.damageAll();
    try window.renderer.draw(&window.core.scene);
    try testing.expectEqual(paper, pixelAt(&window, 50, 60));
}

/// A video in a view of its own.
const Mounted = struct {
    pub const Props = struct { player: *Player };

    pub fn render(_: *Mounted, ui: *Ui, props: Props) !void {
        ui.video(props.player, .{}, .{});
    }
};

/// Two cards in one 3D context, the first with a video.
const Pair = struct {
    pub const Props = struct { player: *Player, is_away: *const bool = &false, is_mounted: bool = false };

    pub fn render(_: *Pair, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .align_cross = .center, .gap = 20, .padding = .all(10), .transform_style = .preserve_3d, .transform = .rotationX(0.2) });
        defer ui.close(page);
        const card = ui.open(.{ .transform = .rotationY(if (props.is_away.*) 2.6 else 0.5), .backface_visibility = .hidden });
        if (props.is_mounted) _ = ui.mount(Mounted, .{ .player = props.player }, .{}) else ui.video(props.player, .{}, .{});
        ui.close(card);
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 90 }, .background = .rgb(0x335577), .transform = .rotationY(-0.5) }));
    }
};

test "a new picture damages the box of its plane and nothing of another plane, and none while the plane hides its back" {
    for ([_]bool{ false, true }) |is_mounted| {
        const player = try Player.createMade(gpa, testing.io, .{ .width = 80, .height = 40, .count = 10 });
        defer player.destroy();
        var is_away = true;
        var window: TestWindow = try .init(gpa, testing.io, Pair, .{ .player = player, .is_away = &is_away, .is_mounted = is_mounted }, .{ .size = .{ .w = 200, .h = 120 }, .has_damage = true });
        defer window.deinit();
        try window.frame();
        const drawn = &window.core.scene;
        player.begin(.{ .format = .rgba });
        player.waitQueued(1);
        drawn.damage.clear();
        try window.runTimers(at(40));
        try window.runFrameTimers();
        try testing.expectEqual(0, drawn.damage.rects().len);

        is_away = false;
        window.invalidate();
        try window.frame();
        drawn.damage.clear();
        try window.runTimers(at(80));
        try window.runFrameTimers();
        // The card is 80 by 40 about (50, 60). Its turn makes it 40 cos 0.5 =
        // 35.1 wide on each side, and puts its ends 40 sin 0.5 = 19.2 nearer
        // and farther, which the page's tilt moves by 19.2 sin 0.2 = 3.8 down
        // and up past the 20 cos 0.2 = 19.6 of its half height. The box has a
        // pixel more on each side, and then whole pixels.
        try testing.expectEqualSlices(scene.PixelRect, &.{.{ .x = 13, .y = 35, .w = 74, .h = 50 }}, drawn.damage.rects());
    }
}

/// A video in a plane beside another plane of its context, inside what each
/// case puts around it.
const Around = struct {
    pub const Props = struct {
        player: *Player,
        card: style.Box = .{},
        inner: style.Box = .{},
        is_mounted: bool = false,
    };

    pub fn render(_: *Around, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .align_cross = .center, .gap = 20, .padding = .all(24), .transform_style = .preserve_3d, .transform = .rotationX(0.2) });
        defer ui.close(page);
        var look = props.card;
        look.transform = .rotationY(0.5);
        const card = ui.open(look);
        const inner = ui.open(props.inner);
        if (props.is_mounted) _ = ui.mount(Mounted, .{ .player = props.player }, .{}) else ui.video(props.player, .{}, .{});
        ui.close(inner);
        ui.close(card);
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 90 }, .background = .rgb(0x335577), .transform = .rotationY(-0.5) }));
    }
};

test "a frame that redraws only what a new picture damaged is the frame drawn whole, whatever is around the video in its plane" {
    const blur: style.Box = .{ .filter = &.{.{ .blur = 6 }} };
    const flattened: style.Box = .{ .transform = .rotationZ(0.6) };
    const scrolled: style.Box = .{ .clip = true, .radius = .all(14), .width = .{ .fixed = 60 }, .height = .{ .fixed = 30 } };
    for ([_][2]style.Box{ .{ .{}, .{} }, .{ .{}, blur }, .{ blur, .{} }, .{ .{}, flattened }, .{ blur, flattened }, .{ scrolled, blur }, .{ .{}, scrolled } }) |looks| for ([_]bool{ false, true }) |is_mounted| {
        const player = try Player.createMade(gpa, testing.io, .{ .width = 80, .height = 40, .count = 10 });
        defer player.destroy();
        var window: DrawnWindow = try .init(gpa, testing.io, Around, .{ .player = player, .card = looks[0], .inner = looks[1], .is_mounted = is_mounted }, .{ .size = .{ .w = 240, .h = 140 }, .background = .rgb(0xffffff) });
        defer window.deinit();
        try testing.expect(try frameAt(&window, at(0)));
        player.waitQueued(1);
        try testing.expect(try frameAt(&window, at(10)));
        player.play();
        _ = try frameAt(&window, at(1000));
        for (1..4) |index| {
            player.waitQueued(1);
            try testing.expect(try frameAt(&window, at(1000 + 40 * @as(i64, @intCast(index)))));
            const partial = try gpa.dupe(u8, window.renderer.pixels());
            defer gpa.free(partial);
            window.core.scene.damageAll();
            try window.renderer.draw(&window.core.scene);
            try testing.expectEqualSlices(u8, window.renderer.pixels(), partial);
        }
    };
}

test "a background that a video in a plane covers shows no line around its picture, and shows until the picture is there" {
    const black: style.Box = .{ .background = .rgb(0x000000) };
    var rounded = black;
    rounded.radius = .all(12);
    for ([_]Mat4{ tilt, .rotationZ(0.3) }) |turn| for ([_]f32{ 1, 2 }) |scale| for ([_]style.Box{ black, rounded }) |box| {
        var pixels: [2][]u8 = undefined;
        var drawn: usize = 0;
        defer for (pixels[0..drawn]) |kept| gpa.free(kept);
        for (&pixels, 0..) |*kept, index| {
            const player = try Player.createMade(gpa, testing.io, .{ .width = 80, .height = 40, .count = 4 });
            defer player.destroy();
            const shown: ?Shown = .{ .player = player };
            var runs: u32 = 0;
            var look = box;
            if (index == 1) look.background = .transparent;
            var window: DrawnWindow = try .init(gpa, testing.io, Card, .{ .shown = &shown, .turn = &turn, .box = &look, .runs = &runs }, .{ .size = .{ .w = 140, .h = 120 }, .scale = scale, .background = .rgb(0xffffff) });
            defer window.deinit();
            _ = try frameAt(&window, at(0));
            const middle: usize = @intFromFloat(60 * scale);
            const expected: [4]u8 = if (index == 0) .{ 0, 0, 0, 0xff } else paper;
            try testing.expectEqual(expected, pixelAt(&window, middle, middle));
            player.waitQueued(1);
            _ = try frameAt(&window, at(10));
            kept.* = try gpa.dupe(u8, window.renderer.pixels());
            drawn += 1;
        }
        try testing.expectEqualSlices(u8, pixels[1], pixels[0]);
    };
}

test "a background shows beside a video that does not cover it, and through one that is not opaque" {
    const player = try Player.createMade(gpa, testing.io, .{ .width = 80, .height = 40, .count = 4 });
    defer player.destroy();
    const shown: ?Shown = .{ .player = player };
    const turn: Mat4 = .rotationZ(0.3);
    var box: style.Box = .{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 }, .background = .rgb(0x000000) };
    var card: style.Box = .{};
    var runs: u32 = 0;
    var window: DrawnWindow = try .init(gpa, testing.io, Card, .{ .shown = &shown, .turn = &turn, .box = &box, .card = &card, .runs = &runs }, .{ .size = .{ .w = 140, .h = 120 }, .background = .rgb(0xffffff) });
    defer window.deinit();
    _ = try frameAt(&window, at(0));
    player.waitQueued(1);
    _ = try frameAt(&window, at(10));
    try testing.expectEqual(left(0), pixelAt(&window, 58, 56));
    try testing.expectEqual([4]u8{ 0, 0, 0, 0xff }, pixelAt(&window, 70, 90));

    // The card's own color is under a video that shows half of it.
    box = .{ .opacity = 0.5 };
    card = .{ .background = .rgb(0x000000) };
    window.invalidate();
    _ = try frameAt(&window, at(20));
    const color = left(0);
    const got = pixelAt(&window, 58, 56);
    for (color[0..3], got[0..3]) |full, half| try testing.expect(@abs(@as(i32, full) - 2 * @as(i32, half)) <= 2);
}
