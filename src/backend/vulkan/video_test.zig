//! A video drawn by this renderer and by `zui.software.Renderer`, compared
//! pixel by pixel, and what the renderer copies for it. The players play
//! made-up pictures, as NV12 for this renderer and as RGBA for the software
//! one, so a comparison also holds the matrix that turns luma and color
//! differences into colors against the colors the pictures were made of.
//!
//! Only a build with `-Dvideo` has the shaders, so only it runs these.
//!
//! Modelled on `space_test.zig`, which draws a window's scene with both
//! renderers.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Player = zui.video.Player;
const Renderer = @import("Renderer.zig");
const test_context = @import("test_context.zig");

/// The most a channel may differ between the two renderers: a step for the
/// blend, as `software_test.zig` allows a flat record, and two for a color
/// that went through luma and back in eight bits.
const tolerance = 3;

const paper: zui.geometry.Color = .rgb(0x1e293b);

/// Three boxes that show one player each: at its own size, covering a
/// rounded box, and half opaque.
const Wall = struct {
    pub const Props = struct { players: *const [3]*Player };

    pub fn render(_: *Wall, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 10, .padding = .all(10) });
        defer ui.close(page);
        ui.video(props.players[0], .{}, .{});
        ui.video(props.players[1], .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .radius = .all(16) }, .{ .fit = .cover });
        ui.video(props.players[2], .{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 80 }, .opacity = 0.5 }, .{});
    }
};

fn at(milliseconds: i64) Io.Timestamp {
    return .fromNanoseconds(milliseconds * std.time.ns_per_ms);
}

/// Whether a pixel within two of this one has its red and blue and another
/// green, as the two colors of a made-up picture have.
fn isAtSeam(pixels: []const u8, width: usize, height: usize, x: usize, y: usize) bool {
    const here = pixels[(y * width + x) * 4 ..][0..4];
    const reach = 2;
    for ([_][2]isize{ .{ -reach, 0 }, .{ reach, 0 }, .{ 0, -reach }, .{ 0, reach } }) |step| {
        const beside_x = @as(isize, @intCast(x)) + step[0];
        const beside_y = @as(isize, @intCast(y)) + step[1];
        if (beside_x < 0 or beside_y < 0 or beside_x >= width or beside_y >= height) continue;
        const there = pixels[(@as(usize, @intCast(beside_y)) * width + @as(usize, @intCast(beside_x))) * 4 ..][0..4];
        const red = @max(here[0], there[0]) - @min(here[0], there[0]);
        const green = @max(here[1], there[1]) - @min(here[1], there[1]);
        const blue = @max(here[2], there[2]) - @min(here[2], there[2]);
        if (red <= tolerance and blue <= tolerance and green > 100) return true;
    }
    return false;
}

const Players = struct {
    players: [3]*Player,

    fn init() !Players {
        var players: [3]*Player = undefined;
        // The third is a phone's: stored on its side.
        const made = [3]zui.video.Made{
            .{ .width = 80, .height = 40, .count = 8 },
            .{ .width = 80, .height = 40, .count = 8 },
            .{ .width = 80, .height = 40, .count = 8, .turns = 1 },
        };
        for (&players, made, 0..) |*player, pictures, index| {
            errdefer for (players[0..index]) |before| before.destroy();
            player.* = try Player.createMade(gpa, testing.io, pictures);
        }
        return .{ .players = players };
    }

    fn deinit(players: *Players) void {
        for (players.players) |player| player.destroy();
    }

    /// Waits for each player's next picture.
    fn wait(players: *const Players) void {
        for (players.players) |player| player.waitQueued(1);
    }
};

test "a video draws on the GPU as the software renderer draws it" {
    const io = testing.io;
    const size: zui.geometry.Size = .{ .w = 240, .h = 100 };

    var shown: Players = try .init();
    defer shown.deinit();
    var window: zui.testing.Window = try .init(gpa, io, Wall, .{ .players = &shown.players }, .{ .size = size, .background = paper });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    var vulkan: Renderer = try .init(gpa, io, try test_context.get(), .headless, drawn.pixelSize());
    defer vulkan.deinit();
    // The first draw starts the decoding, and the frame after shows the
    // first picture.
    try vulkan.draw(drawn);
    shown.wait();
    try window.runTimers(at(10));
    try window.runFrameTimers();
    drawn.damageAll();
    try vulkan.draw(drawn);
    const vulkan_pixels = try vulkan.readPixels(gpa);
    defer gpa.free(vulkan_pixels);
    Renderer.unpremultiply(vulkan_pixels);
    for (shown.players) |player| try testing.expectEqual(.nv12, player.showing().?.format);

    var reference: Players = try .init();
    defer reference.deinit();
    var mirror: zui.testing.Window = try .init(gpa, io, Wall, .{ .players = &reference.players }, .{ .size = size, .background = paper });
    defer mirror.deinit();
    try mirror.frame();
    var software: zui.software.Renderer = try .init(gpa, io, .headless, mirror.core.scene.pixelSize());
    defer software.deinit();
    try software.draw(&mirror.core.scene);
    reference.wait();
    try mirror.runTimers(at(10));
    try mirror.runFrameTimers();
    mirror.core.scene.damageAll();
    try software.draw(&mirror.core.scene);
    const software_pixels = software.pixels();

    // NV12 keeps one color for each two by two luma, so where the picture's
    // two colors meet the GPU blends them over two pixels and the RGBA
    // picture does not. Those pixels are left out, and counted.
    var largest: u8 = 0;
    var apart: usize = 0;
    var seam: usize = 0;
    const width: usize = 240;
    const height: usize = 100;
    for (0..height) |y| for (0..width) |x| {
        if (isAtSeam(software_pixels, width, height, x, y)) {
            seam += 1;
            continue;
        }
        const a = vulkan_pixels[(y * width + x) * 4 ..][0..4];
        const b = software_pixels[(y * width + x) * 4 ..][0..4];
        for (a, b) |got, expected| {
            const difference = @max(got, expected) - @min(got, expected);
            largest = @max(largest, difference);
            if (difference > tolerance) apart += 1;
        }
    };
    errdefer std.debug.print("the largest difference is {d}, {d} channels are more than {d} apart, and {d} pixels are at a seam\n", .{ largest, apart, tolerance, seam });
    try testing.expect(seam < width * height / 20);
    try testing.expectEqual(0, apart);
    // The first video is at the page's padding, and shows its two colors.
    const left, const right = zui.video.Made.colorsOf(0);
    for ([_]struct { x: usize, y: usize, color: [4]u8 }{ .{ .x = 20, .y = 20, .color = left }, .{ .x = 80, .y = 20, .color = right } }) |spot| {
        const pixel = vulkan_pixels[(spot.y * 240 + spot.x) * 4 ..][0..4];
        for (pixel, spot.color) |got, expected| try testing.expect(@max(got, expected) - @min(got, expected) <= tolerance);
    }
}

test "a picture is copied to its texture once, however many frames draw it" {
    const io = testing.io;
    var shown: Players = try .init();
    defer shown.deinit();
    var window: zui.testing.Window = try .init(gpa, io, Wall, .{ .players = &shown.players }, .{ .size = .{ .w = 240, .h = 100 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, drawn.pixelSize());
    defer renderer.deinit();
    try renderer.draw(drawn);
    try testing.expectEqual(0, renderer.video.stats.uploads);

    shown.wait();
    try window.runTimers(at(10));
    try window.runFrameTimers();
    for (0..4) |_| {
        drawn.damageAll();
        try renderer.draw(drawn);
    }
    try testing.expectEqual(3, renderer.video.stats.uploads);
    // Twelve bits a texel.
    try testing.expectEqual(3 * 80 * 40 * 3 / 2, renderer.video.stats.upload_bytes);

    // One of them moves on, and one picture is copied.
    shown.players[1].play();
    shown.players[1].waitQueued(1);
    try window.runTimers(at(20));
    try window.runFrameTimers();
    shown.players[1].waitQueued(1);
    try window.runTimers(at(60));
    try window.runFrameTimers();
    try testing.expectEqual(1, shown.players[1].stats.shown - 1);
    drawn.damageAll();
    try renderer.draw(drawn);
    try renderer.draw(drawn);
    try testing.expectEqual(4, renderer.video.stats.uploads);
    try renderer.waitIdle();
}

test "a steady frame of a playing video asks the renderer's allocator for nothing" {
    const io = testing.io;
    var failing: testing.FailingAllocator = .init(gpa, .{});
    var shown: Players = try .init();
    defer shown.deinit();
    var window: zui.testing.Window = try .init(gpa, io, Wall, .{ .players = &shown.players }, .{ .size = .{ .w = 240, .h = 100 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    var renderer: Renderer = try .init(failing.allocator(), io, try test_context.get(), .headless, drawn.pixelSize());
    defer renderer.deinit();
    for (shown.players) |player| {
        player.setLooping(true);
        player.play();
    }
    var now: i64 = 0;
    for (0..2) |round| {
        const before = failing.allocations;
        for (0..12) |_| {
            now += 40;
            try window.runTimers(at(now));
            try window.runFrameTimers();
            drawn.damageAll();
            try renderer.draw(drawn);
            shown.wait();
        }
        try renderer.waitIdle();
        if (round == 1) try testing.expectEqual(before, failing.allocations);
    }
    try testing.expect(renderer.video.stats.uploads >= 24);
}

/// Two boxes that show one player each at its own size, side by side.
const Pair = struct {
    pub const Props = struct { players: *const [2]?*Player };

    pub fn render(_: *Pair, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row });
        defer ui.close(page);
        for (props.players) |shown| if (shown) |player| ui.video(player, .{}, .{});
    }
};

/// How far apart the two halves of `pixels`, a picture `width` across, are
/// at most in any channel.
fn halvesApart(pixels: []const u8, width: usize) u8 {
    var largest: u8 = 0;
    const half = width / 2;
    var row: usize = 0;
    while (row * width * 4 < pixels.len) : (row += 1) {
        const left = pixels[row * width * 4 ..][0 .. half * 4];
        const right = pixels[(row * width + half) * 4 ..][0 .. half * 4];
        for (left, right) |a, b| largest = @max(largest, @max(a, b) - @min(a, b));
    }
    return largest;
}

test "a picture the GPU decoded draws from the decoder's image as the software decoder's picture draws" {
    try expectSameAsSoftware("clip.mp4");
}

test "a WebM's VP9 decodes on the GPU where the device decodes VP9, and draws as the software decoder's" {
    try expectSameAsSoftware("clip.webm");
}

test "HEVC decodes on the GPU where the device decodes HEVC, and draws as the software decoder's" {
    try expectSameAsSoftware("hevc.mkv");
}

test "a decoder on the GPU submits its work under the renderer's lock on its queue" {
    const io = testing.io;
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, .{ 640, 180 });
    defer renderer.deinit();
    if (renderer.device.decoding == null) return error.SkipZigTest;

    const samples = try Io.Dir.cwd().openDir(io, "examples/video", .{});
    defer samples.close(io);
    const player = try Player.openPath(gpa, io, samples, "clip.mp4", .{});
    defer player.destroy();
    const players: [2]?*Player = .{ player, null };
    var window: zui.testing.Window = try .init(gpa, io, Pair, .{ .players = &players }, .{ .size = .{ .w = 640, .h = 180 }, .background = paper });
    defer window.deinit();
    try window.frame();
    try renderer.draw(&window.core.scene);
    // The queue is full, and the decoder sleeps.
    player.waitQueued(Player.queue_len);
    try testing.expectEqual(.vulkan, player.source.file.acceleration().?);
    const file = &player.source.file;
    const before = file.submissions();
    // FFmpeg was told of one family that computes and copies, which is
    // the renderer's, and submitted the layout of its images there.
    try testing.expect(before > 0);

    // A seek has the decoder decode again. While the renderer's lock is
    // held, as the renderer holds it to submit a frame, FFmpeg waits at
    // its first submission.
    const lock = &renderer.context.queue_lock;
    lock.lockUncancelable(io);
    player.seek(.fromMilliseconds(2500));
    io.sleep(.fromMilliseconds(200), .awake) catch {};
    // Written only under the lock, which is held here.
    const meanwhile = file.queue_lock.?.taken;
    lock.unlock(io);
    try testing.expectEqual(before, meanwhile);
    player.waitQueued(1);
    try testing.expect(file.submissions() > before);
    try renderer.waitIdle();
}

/// Plays the sample `sub_path` twice side by side, decoded on the GPU and
/// on the processor, and compares the two halves of each frame.
fn expectSameAsSoftware(sub_path: []const u8) !void {
    const io = testing.io;
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, .{ 640, 180 });
    defer renderer.deinit();
    const decoding = renderer.device.decoding orelse return error.SkipZigTest;
    if (std.mem.endsWith(u8, sub_path, ".webm") and !decoding.decodes_vp9) return error.SkipZigTest;
    if (std.mem.startsWith(u8, sub_path, "hevc") and !decoding.has("VK_KHR_video_decode_h265")) return error.SkipZigTest;

    const samples = try Io.Dir.cwd().openDir(io, "examples/video", .{});
    defer samples.close(io);
    const on_gpu = try Player.openPath(gpa, io, samples, sub_path, .{});
    defer on_gpu.destroy();
    const in_memory = try Player.openPath(gpa, io, samples, sub_path, .{ .decodes_on_gpu = false });
    defer in_memory.destroy();

    const players: [2]?*Player = .{ on_gpu, in_memory };
    var window: zui.testing.Window = try .init(gpa, io, Pair, .{ .players = &players }, .{ .size = .{ .w = 640, .h = 180 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    try renderer.draw(drawn);

    var now: i64 = 0;
    for (0..12) |step| {
        on_gpu.waitQueued(1);
        in_memory.waitQueued(1);
        now += 40;
        try window.runTimers(at(now));
        try window.runFrameTimers();
        drawn.damageAll();
        try renderer.draw(drawn);
        const pixels = try renderer.readPixels(gpa);
        defer gpa.free(pixels);
        Renderer.unpremultiply(pixels);
        try testing.expectEqual(.gpu, on_gpu.showing().?.format);
        try testing.expectEqual(.nv12, in_memory.showing().?.format);
        try testing.expectEqual(in_memory.showing().?.time.nanoseconds, on_gpu.showing().?.time.nanoseconds);
        // The same numbers through the same shader.
        const apart = halvesApart(pixels, 640);
        errdefer std.debug.print("picture {d}: the halves are {d} apart\n", .{ step, apart });
        try testing.expect(apart <= 1);
        // The top gray patch of the sample: luma 20 and 20 more for each
        // picture, which is no flat color the two halves could share by
        // drawing nothing.
        const patch = pixels[(40 * 640 + 40) * 4 ..][0..4];
        try testing.expect(patch[0] == patch[1] and patch[1] == patch[2]);
        if (step == 0) {
            // The poster, and then the pictures play.
            on_gpu.play();
            in_memory.play();
        }
    }
    try testing.expectEqual(.vulkan, on_gpu.source.file.acceleration().?);
    try testing.expectEqual(.software, in_memory.source.file.acceleration().?);
    // One of the two was copied into textures, and the other never.
    try testing.expectEqual(in_memory.stats.shown, renderer.video.stats.uploads);
    try testing.expect(renderer.video.stats.sampled >= on_gpu.stats.shown);
    try testing.expect(on_gpu.stats.shown >= 10);

    // A seek shows the picture at the place sought on both.
    on_gpu.pause();
    in_memory.pause();
    on_gpu.seek(.fromMilliseconds(2500));
    in_memory.seek(.fromMilliseconds(2500));
    now += 40;
    try window.runTimers(at(now));
    try window.runFrameTimers();
    on_gpu.waitQueued(1);
    in_memory.waitQueued(1);
    now += 40;
    try window.runTimers(at(now));
    try window.runFrameTimers();
    drawn.damageAll();
    try renderer.draw(drawn);
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);
    Renderer.unpremultiply(pixels);
    try testing.expectEqual(2480 * std.time.ns_per_ms, on_gpu.showing().?.time.nanoseconds);
    try testing.expectEqual(in_memory.showing().?.time.nanoseconds, on_gpu.showing().?.time.nanoseconds);
    try testing.expect(halvesApart(pixels, 640) <= 1);
    try renderer.waitIdle();
}

test "a player destroyed while a frame draws its picture from the GPU is freed once the frames are done" {
    const io = testing.io;
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, .{ 640, 180 });
    defer renderer.deinit();
    if (renderer.device.decoding == null) return error.SkipZigTest;

    const samples = try Io.Dir.cwd().openDir(io, "examples/video", .{});
    defer samples.close(io);
    const player = try Player.openPath(gpa, io, samples, "clip.mkv", .{});
    var players: [2]?*Player = .{ player, null };
    var window: zui.testing.Window = try .init(gpa, io, Pair, .{ .players = &players }, .{ .size = .{ .w = 640, .h = 180 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    try renderer.draw(drawn);
    player.waitQueued(1);
    try window.runTimers(at(40));
    try window.runFrameTimers();
    drawn.damageAll();
    try renderer.draw(drawn);
    try testing.expectEqual(.gpu, player.showing().?.format);

    // The frame that drew it may not be done, and holds the picture.
    player.destroy();
    players[0] = null;
    window.invalidate();
    try window.frame();
    for (0..3) |_| {
        drawn.damageAll();
        try renderer.draw(drawn);
    }
    try renderer.waitIdle();
    // The testing allocator fails the test for a player that was not
    // freed.
}
