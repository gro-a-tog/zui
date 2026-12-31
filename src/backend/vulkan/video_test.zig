//! A video drawn by this renderer and by `zui.software.Renderer`, compared
//! pixel by pixel, and what the renderer copies for it. The players play
//! made-up pictures, as NV12 here and as RGBA there, so a comparison also
//! holds the YUV matrix to the colors the pictures were made of. Only a
//! build with `-Dvideo` has the shaders, so only it runs these.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Player = zui.video.Player;
const build_options = @import("build_options");
const Context = @import("Context.zig");
const Planner = @import("Effects.zig");
const Renderer = @import("Renderer.zig");
const test_context = @import("test_context.zig");
const Mat4 = zui.space.Mat4;

/// The most a channel may differ between the two renderers: a step for the
/// blend, as `software_test.zig` allows a flat record, and two for a color
/// that went through luma and back in eight bits.
const tolerance = 3;

const paper: zui.geometry.Color = .rgb(0x1e293b);

/// Three boxes that show one player each: at its own size, covering a box
/// whose radii overlap, and half opaque.
const Wall = struct {
    pub const Props = struct { players: *const [3]*Player };

    pub fn render(_: *Wall, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 10, .padding = .all(10) });
        defer ui.close(page);
        ui.video(props.players[0], .{}, .{});
        ui.video(props.players[1], .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 50 }, .radius = .{ .top_left = 50, .bottom_left = 50 } }, .{ .fit = .cover });
        ui.video(props.players[2], .{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 80 }, .opacity = 0.5 }, .{});
    }
};

fn at(milliseconds: i64) Io.Timestamp {
    return .fromNanoseconds(milliseconds * std.time.ns_per_ms);
}

/// Whether a pixel within `reach` of this one has its red and blue and
/// another green, as the two colors of a made-up picture have. NV12 blends
/// the two over two pixels of the picture, which are `reach` pixels of the
/// target, two at a scale of 1.
fn isAtSeam(pixels: []const u8, width: usize, height: usize, x: usize, y: usize, reach: isize) bool {
    const here = pixels[(y * width + x) * 4 ..][0..4];
    for ([_][2]isize{ .{ -reach, 0 }, .{ reach, 0 }, .{ 0, -reach }, .{ 0, reach } }) |step| {
        const beside_x = @as(isize, @intCast(x)) + step[0];
        const beside_y = @as(isize, @intCast(y)) + step[1];
        if (beside_x < 0 or beside_y < 0 or beside_x >= width or beside_y >= height) continue;
        const there = pixels[(@as(usize, @intCast(beside_y)) * width + @as(usize, @intCast(beside_x))) * 4 ..][0..4];
        const red = @max(here[0], there[0]) - @min(here[0], there[0]);
        const green = @max(here[1], there[1]) - @min(here[1], there[1]);
        const blue = @max(here[2], there[2]) - @min(here[2], there[2]);
        if (red <= tolerance and blue <= tolerance and green > 50) return true;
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
    for (shown.players) |player| try testing.expectEqual(.planes, player.showing().?.format);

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
        if (isAtSeam(software_pixels, width, height, x, y, 2)) {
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

test "a steady frame of a playing video asks the renderer's allocator for nothing, flat or in a plane" {
    try expectNoAllocation(Wall, .{ .w = 240, .h = 100 });
    try expectNoAllocation(Tilted, .{ .w = 300, .h = 110 });
}

/// Draws `View` with playing videos until its lists are as long as they get,
/// and fails when a frame after that allocates.
fn expectNoAllocation(comptime View: type, size: zui.geometry.Size) !void {
    const io = testing.io;
    var failing: testing.FailingAllocator = .init(gpa, .{});
    var shown: Players = try .init();
    defer shown.deinit();
    var window: zui.testing.Window = try .init(gpa, io, View, .{ .players = &shown.players }, .{ .size = size, .background = paper });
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
        const before = failing.allocated_bytes;
        for (0..12) |_| {
            now += 40;
            try window.runTimers(at(now));
            try window.runFrameTimers();
            drawn.damageAll();
            try renderer.draw(drawn);
            shown.wait();
        }
        try renderer.waitIdle();
        if (round == 1) try testing.expectEqual(before, failing.allocated_bytes);
    }
    try testing.expect(renderer.video.stats.uploads >= 24);
}

/// Two boxes that show one player each at its own size, side by side.
const Pair = struct {
    pub const Props = struct { players: *const [2]?*Player };
    /// How far apart the two halves may be in any channel.
    const most_apart: u8 = 1;

    pub fn render(_: *Pair, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row });
        defer ui.close(page);
        for (props.players) |shown| if (shown) |player| ui.video(player, .{}, .{});
    }
};

/// The players of `Pair`, each in a plane tilted in a half of the window of
/// its own, over a box of another shape with round corners.
const TiltedPair = struct {
    pub const Props = Pair.Props;
    /// The rasterizer rounds where each plane's corners stand to a part of a
    /// pixel, which moves the picture of one half by as much.
    const most_apart: u8 = 2;

    pub fn render(_: *TiltedPair, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row });
        defer ui.close(page);
        for (props.players) |shown| if (shown) |player| {
            const half = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 500 });
            defer ui.close(half);
            ui.video(player, .{
                .width = .{ .percent = 0.8 },
                .height = .{ .percent = 0.86 },
                .radius = .all(20),
                .transform = Mat4.rotationY(0.4).times(.rotationX(0.2)),
            }, .{ .fit = .cover });
        };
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
    try expectSameAsSoftware(Pair, "clip.mp4");
}

test "a WebM's VP9 decodes on the GPU where the device decodes VP9, and draws as the software decoder's" {
    try expectSameAsSoftware(Pair, "clip.webm");
}

test "HEVC decodes on the GPU where the device decodes HEVC, and draws as the software decoder's" {
    try expectSameAsSoftware(Pair, "hevc.mkv");
}

test "a picture the GPU decoded draws in a plane from the decoder's image, also one that shows a quarter turn on" {
    try expectSameAsSoftware(TiltedPair, "clip.mp4");
    try expectSameAsSoftware(TiltedPair, "phone.mp4");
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

/// Plays the sample `sub_path` twice side by side in `View`, decoded on the GPU and
/// on the processor, and compares the two halves of each frame.
fn expectSameAsSoftware(comptime View: type, sub_path: []const u8) !void {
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
    var window: zui.testing.Window = try .init(gpa, io, View, .{ .players = &players }, .{ .size = .{ .w = 640, .h = 180 }, .background = paper });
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
        try testing.expectEqual(.planes, in_memory.showing().?.format);
        try testing.expectEqual(in_memory.showing().?.time.nanoseconds, on_gpu.showing().?.time.nanoseconds);
        // The same numbers through the same shader.
        const apart = halvesApart(pixels, 640);
        errdefer std.debug.print("picture {d}: the halves are {d} apart\n", .{ step, apart });
        try testing.expect(apart <= View.most_apart);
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
    try testing.expect(halvesApart(pixels, 640) <= View.most_apart);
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

/// Waits until the GPU has finished what `renderer` drew.
const Finish = struct {
    renderer: *Renderer,
    is_over: Io.Event = .unset,

    fn run(finish: *Finish) anyerror!void {
        defer finish.is_over.set(finish.renderer.io);
        try finish.renderer.waitIdle();
    }
};

test "two renderers that draw one picture of the GPU's decoder both finish when the later one submits first" {
    const io = testing.io;
    var first: Renderer = try .init(gpa, io, try test_context.get(), .headless, .{ 640, 180 });
    defer first.deinit();
    if (first.device.decoding == null) return error.SkipZigTest;
    var second: Renderer = try .init(gpa, io, try test_context.get(), .headless, .{ 640, 180 });
    defer second.deinit();

    const samples = try Io.Dir.cwd().openDir(io, "examples/video", .{});
    defer samples.close(io);
    const player = try Player.openPath(gpa, io, samples, "clip.mkv", .{});
    defer player.destroy();
    var window: zui.testing.Window = try .init(gpa, io, Pair, .{ .players = &.{ player, null } }, .{ .size = .{ .w = 640, .h = 180 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    try first.draw(drawn);
    player.waitQueued(1);
    try window.runTimers(at(40));
    try window.runFrameTimers();
    try testing.expectEqual(.gpu, player.showing().?.format);

    // The first has recorded its frame of the picture and not submitted it.
    var gate: Renderer.Gate = .{};
    try first.waitIdle();
    first.submit_gate = &gate;
    drawn.damageAll();
    try first.draw(drawn);
    gate.is_reached.waitUncancelable(io);
    try second.draw(drawn);
    var finish: Finish = .{ .renderer = &second };
    var finishing = try io.concurrent(Finish.run, .{&finish});
    finish.is_over.waitTimeout(io, .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } }) catch |err| switch (err) {
        // Both frames go through one queue, which would wait for good.
        error.Timeout => @panic("the frame that was submitted waits for one that was not"),
        else => |e| return e,
    };
    try finishing.await(io);
    gate.is_open.set(io);
    try first.waitIdle();
    first.submit_gate = null;

    const pixels = [2][]u8{ try first.readPixels(gpa), try second.readPixels(gpa) };
    defer for (pixels) |read| gpa.free(read);
    try testing.expectEqualSlices(u8, pixels[0], pixels[1]);
}

test "a renderer that draws nothing more gives the pictures of the GPU's decoder back" {
    const io = testing.io;
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, .{ 640, 180 });
    defer renderer.deinit();
    if (renderer.device.decoding == null) return error.SkipZigTest;
    const samples = try Io.Dir.cwd().openDir(io, "examples/video", .{});
    defer samples.close(io);
    const player = try Player.openPath(gpa, io, samples, "clip.mkv", .{});
    defer player.destroy();
    var window: zui.testing.Window = try .init(gpa, io, Pair, .{ .players = &.{ player, null } }, .{ .size = .{ .w = 640, .h = 180 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    // The decoder starts for the renderer with its first draw.
    try renderer.draw(drawn);
    for (1..4) |turn| {
        player.waitQueued(1);
        try window.runTimers(at(@intCast(40 * turn)));
        try window.runFrameTimers();
        drawn.damageAll();
        try renderer.draw(drawn);
    }
    try testing.expectEqual(.gpu, player.showing().?.format);
    try testing.expect(player.held != 0);
    try renderer.waitIdle();
    renderer.releaseVideos();
    try testing.expectEqual(0, player.held);
    // The next frame takes the picture again.
    drawn.damageAll();
    try renderer.draw(drawn);
    try testing.expectEqual(1, player.held);
}

test "a picture the GPU decoded draws in the frame that holds it after its player of bytes is destroyed and the bytes are gone" {
    const io = testing.io;
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, .{ 640, 180 });
    defer renderer.deinit();
    if (renderer.device.decoding == null) return error.SkipZigTest;

    const samples = try Io.Dir.cwd().openDir(io, "examples/video", .{});
    defer samples.close(io);
    const bytes = try samples.readFileAlloc(io, "clip.mp4", gpa, .unlimited);
    defer gpa.free(bytes);
    const player = try Player.openBytes(gpa, io, bytes, .{});
    var players: [2]?*Player = .{ player, null };
    var window: zui.testing.Window = try .init(gpa, io, Pair, .{ .players = &players }, .{ .size = .{ .w = 640, .h = 180 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    try renderer.draw(drawn);
    // Picture 7, whose ones patch is luma 160, which no other picture and
    // no background has.
    player.seek(.fromMilliseconds(280));
    player.waitQueued(1);
    try window.runTimers(at(40));
    try window.runFrameTimers();
    drawn.damageAll();
    try renderer.draw(drawn);
    try testing.expectEqual(.gpu, player.showing().?.format);
    try testing.expectEqual(280 * std.time.ns_per_ms, player.showing().?.time.nanoseconds);

    // The frame just handed to the worker holds picture 7. A seek gives the
    // decoder work, which `destroy` ends with the decoder.
    player.seek(.fromMilliseconds(3960));
    player.destroy();
    players[0] = null;
    @memset(bytes, 0xaa);
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);
    Renderer.unpremultiply(pixels);
    // The patches of picture 7 at the video's own size: the ones at luma
    // 160 and the tens at luma 20, each gray.
    for ([_]struct { y: usize, luma: f32 }{ .{ .y = 45, .luma = 160 }, .{ .y = 135, .luma = 20 } }) |patch| {
        const texel = pixels[(patch.y * 640 + 40) * 4 ..][0..4];
        errdefer std.debug.print("the patch at 40,{d} is {any}\n", .{ patch.y, texel.* });
        try testing.expect(texel[0] == texel[1] and texel[1] == texel[2]);
        try testing.expectApproxEqAbs((patch.luma - 16) * 255 / 219, @as(f32, @floatFromInt(texel[0])), 3);
    }

    // Frames with no video give the picture back, and the last frees the
    // player, which the testing allocator checks.
    window.invalidate();
    try window.frame();
    for (0..3) |_| {
        drawn.damageAll();
        try renderer.draw(drawn);
    }
    try renderer.waitIdle();
}

/// What a file of `examples/video/compat.sh` is expected to give the
/// renderer.
const Expected = struct {
    format: Player.Format = .planes,
    /// The bits of a sample of its planes.
    depth: u8 = 8,
    /// The size its picture shows at.
    size: [2]u32 = .{ 160, 120 },
    decodes_on_gpu: bool = false,
};

/// Draws the first picture of `name`, a file of `examples/video/compat.sh`,
/// in a window of its size, and expects what its pictures hold: the eight
/// bars of the right half at full strength, white, yellow, cyan, green,
/// magenta, red, blue and black, and a gray in the left half. A wrong
/// matrix, range or depth, a plane read as another, and planes that were
/// copied askew each move a bar by more than the tolerance.
fn expectBars(name: []const u8, expected: Expected) !void {
    const io = testing.io;
    const width, const height = expected.size;
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, expected.size);
    defer renderer.deinit();
    if (expected.decodes_on_gpu) {
        const decoding = renderer.device.decoding orelse return error.SkipZigTest;
        if (!decoding.has("VK_KHR_video_decode_h265")) return error.SkipZigTest;
    }
    const files = try Io.Dir.cwd().openDir(io, "examples/video/compat", .{});
    defer files.close(io);
    const player = try Player.openPath(gpa, io, files, name, .{ .decodes_on_gpu = expected.decodes_on_gpu });
    defer player.destroy();
    try testing.expectEqual(expected.size, player.size());

    const players: [2]?*Player = .{ player, null };
    var window: zui.testing.Window = try .init(gpa, io, Pair, .{ .players = &players }, .{
        .size = .{ .w = @floatFromInt(width), .h = @floatFromInt(height) },
        .background = paper,
    });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    try renderer.draw(drawn);
    player.waitQueued(1);
    try window.runTimers(at(40));
    try window.runFrameTimers();
    drawn.damageAll();
    try renderer.draw(drawn);
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);
    Renderer.unpremultiply(pixels);
    try renderer.waitIdle();

    const picture = player.showing().?;
    // A device that does not decode the file's depth decodes it in
    // memory, which another test draws.
    if (expected.decodes_on_gpu and picture.format != .gpu) return error.SkipZigTest;
    try testing.expectEqual(expected.format, picture.format);
    if (picture.format != .rgba) try testing.expectEqual(expected.depth, picture.color.depth);

    const bars = [_][3]u8{ .{ 255, 255, 255 }, .{ 255, 255, 0 }, .{ 0, 255, 255 }, .{ 0, 255, 0 }, .{ 255, 0, 255 }, .{ 255, 0, 0 }, .{ 0, 0, 255 }, .{ 0, 0, 0 } };
    // The left half is half the stored width, and the bars share the
    // rest.
    const half: f32 = @as(f32, @floatFromInt(width)) / 2;
    for (bars, 0..) |bar, index| {
        const x: usize = @intFromFloat(half + (@as(f32, @floatFromInt(index)) + 0.5) * half / 8);
        const pixel = pixels[(height / 2 * width + x) * 4 ..][0..4];
        errdefer std.debug.print("{s}: bar {d} is {any}, not {any}\n", .{ name, index, pixel[0..3].*, bar });
        for (bar, pixel[0..3]) |wanted, got| try testing.expect(@max(wanted, got) - @min(wanted, got) <= 8);
    }
    // The first picture says zero twice: luma 20, which is a gray of 5
    // of 255 in the narrow range.
    const patch = pixels[(height / 4 * width + width / 4) * 4 ..][0..4];
    for (patch[0..3]) |channel| try testing.expect(channel >= 2 and channel <= 8);
}

test "a file of 8 bits draws from planes of a byte a sample, whatever its color differences are halved by" {
    try expectBars("h264.mov", .{});
    try expectBars("h264-422.mp4", .{});
    try expectBars("h264-444.mp4", .{});
    try expectBars("mjpeg.mov", .{});
    try expectBars("matrix-709.mp4", .{});
    try expectBars("matrix-2020.mp4", .{});
    try expectBars("range-full.mp4", .{});
}

test "a file deeper than 8 bits draws from planes of two bytes a sample" {
    try expectBars("h264-10.mp4", .{ .depth = 10 });
    try expectBars("hevc-10.mkv", .{ .depth = 10 });
    try expectBars("vp9-12.webm", .{ .depth = 12 });
    try expectBars("h264-422-10.mkv", .{ .depth = 10 });
    try expectBars("h264-444-10.mkv", .{ .depth = 10 });
    try expectBars("hdr10.mkv", .{ .depth = 10 });
}

test "a file of red, green and blue draws from one texture of them" {
    try expectBars("h264-rgb.mkv", .{ .format = .rgba });
    // A GIF's palette has none of the bars' colors at full strength.
    try expectAsSoftware(Pair, "anim.gif", .{ 160, 120 }, .rgba);
}

/// The first of the players over its whole window.
const Whole = struct {
    pub const Props = Pair.Props;

    pub fn render(_: *Whole, ui: *zui.Ui, props: Props) !void {
        ui.video(props.players[0].?, .{ .width = .fill, .height = .fill }, .{ .fit = .fill });
    }
};

test "a clear texel of a file lends no color to the one beside it" {
    const io = testing.io;
    // A GIF of a red pixel beside a clear one, over a gray window.
    const bytes = "GIF89a\x02\x00\x01\x00\x80\x00\x00" ++ "\xff\x00\x00\x00\x00\xff" ++
        "\x21\xf9\x04\x01\x0a\x00\x01\x00" ++
        "\x2c\x00\x00\x00\x00\x02\x00\x01\x00\x00\x02\x02\x44\x0a\x00" ++ "\x3b";
    const player = try Player.openBytes(gpa, io, bytes, .{ .decodes_on_gpu = false });
    defer player.destroy();
    const players: [2]?*Player = .{ player, null };
    var window: zui.testing.Window = try .init(gpa, io, Whole, .{ .players = &players }, .{ .size = .{ .w = 32, .h = 8 }, .background = .rgb(0x808080) });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, drawn.pixelSize());
    defer renderer.deinit();
    try renderer.draw(drawn);
    player.waitQueued(1);
    try window.runTimers(at(40));
    try window.runFrameTimers();
    drawn.damageAll();
    try renderer.draw(drawn);
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);
    Renderer.unpremultiply(pixels);
    try renderer.waitIdle();
    // From red at the left to the window's gray at the right, each channel
    // moves one way.
    for (0..32) |x| {
        const pixel = pixels[(4 * 32 + x) * 4 ..][0..4];
        try testing.expectEqual(pixel[1], pixel[2]);
        try testing.expect(pixel[0] >= 0x80 and pixel[1] <= 0x80);
        try testing.expectApproxEqAbs(@as(f32, 0xff - @as(f32, @floatFromInt(pixel[0]))), @as(f32, @floatFromInt(pixel[1])) * 0x7f / 0x80, 2);
    }
    try testing.expectEqual([4]u8{ 0xff, 0, 0, 0xff }, pixels[4 * 32 * 4 ..][0..4].*);
    try testing.expectEqual([4]u8{ 0x80, 0x80, 0x80, 0xff }, pixels[(4 * 32 + 31) * 4 ..][0..4].*);
}

test "a picture of an odd size draws, with each plane copied from where a texel starts" {
    // The file's pictures were scaled to their size, which moved the
    // edges of the bars.
    try expectAsSoftware(Pair, "size-161x121.webm", .{ 161, 121 }, .planes);
}

test "a file whose texels are not square draws as wide as it shows" {
    try expectBars("sar-container.mkv", .{ .size = .{ 320, 120 } });
    try expectAsSoftware(Pair, "sar-dvd-wide.mp4", .{ 213, 120 }, .planes);
}

test "HEVC of 10 bits decodes on the GPU where the device decodes it, and draws from the decoder's image of two bytes a sample" {
    // The device this was written on decodes no HEVC under 144 rows.
    try expectBars("hevc-10-wide.mkv", .{ .format = .gpu, .depth = 10, .size = .{ 320, 180 }, .decodes_on_gpu = true });
}

test "a file's picture draws on the GPU as the software renderer draws it, at the edges of its colors too" {
    // The software renderer draws the RGBA that FFmpeg's scaler made of
    // the file's planes, and this renderer's shader turns the planes
    // itself. Both spread the color differences from where the file has
    // them, so they agree at every pixel, and a shader that reads them
    // from the middle of their texels differs at each edge between two
    // bars.
    for ([_][]const u8{ "h264.mov", "h264-10.mp4", "mjpeg.mov" }) |name| {
        try expectAsSoftware(Pair, name, .{ 160, 120 }, .planes);
    }
}

test "a picture of 8 bits, one of 10 and one of red, green and blue draw in a plane as the software renderer draws them" {
    for ([_][]const u8{ "h264.mov", "h264-10.mp4", "turn-270.mp4" }, [_][2]u32{ .{ 160, 120 }, .{ 160, 120 }, .{ 120, 160 } }) |name, size| {
        try expectAsSoftware(TiltedPair, name, size, .planes);
    }
    try expectAsSoftware(TiltedPair, "h264-rgb.mkv", .{ 160, 120 }, .rgba);
}

test "a renderer that takes a window over copies nothing of the picture decoded for the renderer before it" {
    const io = testing.io;
    const files = try Io.Dir.cwd().openDir(io, "examples/video/compat", .{});
    defer files.close(io);
    const player = try Player.openPath(gpa, io, files, "h264.mov", .{ .decodes_on_gpu = false });
    defer player.destroy();
    const players: [2]?*Player = .{ player, null };
    var window: zui.testing.Window = try .init(gpa, io, Pair, .{ .players = &players }, .{ .size = .{ .w = 160, .h = 120 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    {
        // A window's first frames are the software renderer's.
        var software: zui.software.Renderer = try .init(gpa, io, .headless, drawn.pixelSize());
        defer software.deinit();
        try software.draw(drawn);
        player.waitQueued(1);
        try window.runTimers(at(40));
        try window.runFrameTimers();
        drawn.damageAll();
        try software.draw(drawn);
    }
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, drawn.pixelSize());
    defer renderer.deinit();
    drawn.damageAll();
    try renderer.draw(drawn);
    // The picture that shows is the software renderer's, four bytes a
    // texel, until the player has decoded one for this renderer.
    try testing.expectEqual(.rgba, player.showing().?.format);
    try testing.expectEqual(0, renderer.video.stats.uploads);
    try testing.expectEqual(0, renderer.video.stats.upload_bytes);

    player.waitQueued(1);
    try window.runTimers(at(80));
    try window.runFrameTimers();
    drawn.damageAll();
    try renderer.draw(drawn);
    try testing.expectEqual(.planes, player.showing().?.format);
    try testing.expectEqual(1, renderer.video.stats.uploads);
    // Twelve bits a texel.
    try testing.expectEqual(160 * 120 * 3 / 2, renderer.video.stats.upload_bytes);
    try renderer.waitIdle();
}

/// Whether the pixels within two of this one have its color.
fn isFlat(pixels: []const u8, size: [2]u32, x: usize, y: usize) bool {
    const here = pixels[(y * size[0] + x) * 4 ..][0..4];
    for (y -| 2..@min(y + 3, size[1])) |row| for (x -| 2..@min(x + 3, size[0])) |column| {
        const there = pixels[(row * size[0] + column) * 4 ..][0..4];
        for (here, there) |a, b| if (@max(a, b) - @min(a, b) > tolerance) return false;
    };
    return true;
}

/// Draws in `View` the first picture of `name`, a file of
/// `examples/video/compat.sh`, in a window of `size` with this renderer, which is given the picture in
/// `format`, and with the software renderer, and expects the same pixels
/// of both.
fn expectAsSoftware(comptime View: type, name: []const u8, size: [2]u32, format: Player.Format) !void {
    const io = testing.io;
    const files = try Io.Dir.cwd().openDir(io, "examples/video/compat", .{});
    defer files.close(io);
    var pictures: [2][]u8 = undefined;
    var made: usize = 0;
    defer for (pictures[0..made]) |pixels| gpa.free(pixels);
    for (0..2) |renderer_index| {
        const player = try Player.openPath(gpa, io, files, name, .{ .decodes_on_gpu = false });
        defer player.destroy();
        try testing.expectEqual(size, player.size());
        const players: [2]?*Player = .{ player, null };
        var window: zui.testing.Window = try .init(gpa, io, View, .{ .players = &players }, .{
            .size = .{ .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) },
            .background = paper,
        });
        defer window.deinit();
        try window.frame();
        const drawn = &window.core.scene;
        if (renderer_index == 0) {
            var vulkan: Renderer = try .init(gpa, io, try test_context.get(), .headless, drawn.pixelSize());
            defer vulkan.deinit();
            try vulkan.draw(drawn);
            player.waitQueued(1);
            try window.runTimers(at(40));
            try window.runFrameTimers();
            drawn.damageAll();
            try vulkan.draw(drawn);
            pictures[0] = try vulkan.readPixels(gpa);
            made = 1;
            Renderer.unpremultiply(pictures[0]);
            try vulkan.waitIdle();
            try testing.expectEqual(format, player.showing().?.format);
        } else {
            var software: zui.software.Renderer = try .init(gpa, io, .headless, drawn.pixelSize());
            defer software.deinit();
            try software.draw(drawn);
            player.waitQueued(1);
            try window.runTimers(at(40));
            try window.runFrameTimers();
            drawn.damageAll();
            try software.draw(drawn);
            pictures[1] = try gpa.dupe(u8, software.pixels());
            made = 2;
            try testing.expectEqual(.rgba, player.showing().?.format);
        }
    }
    try savePictures(name, 1, 40, size, pictures);
    var largest: u8 = 0;
    var largest_at_edge: u8 = 0;
    var flat: usize = 0;
    for (0..size[1]) |y| for (0..size[0]) |x| {
        const a = pictures[0][(y * size[0] + x) * 4 ..][0..4];
        const b = pictures[1][(y * size[0] + x) * 4 ..][0..4];
        const is_flat = View == Pair or isFlat(pictures[1], size, x, y);
        flat += @intFromBool(is_flat);
        const worst = if (is_flat) &largest else &largest_at_edge;
        for (a, b) |got, expected| worst.* = @max(worst.*, @max(got, expected) - @min(got, expected));
    };
    errdefer std.debug.print("{s}: the two renderers are {d} apart at most, and {d} at the edges of colors\n", .{ name, largest, largest_at_edge });
    try testing.expect(flat > size[0] * size[1] / 2);
    try testing.expect(largest <= 6);
    // Between two texels the shader mixes what the file holds, and the software
    // renderer the colors that FFmpeg made of it, which are cut to 0 and 255.
    try testing.expect(largest_at_edge <= 48);
}

const frost = [_]zui.style.Filter{.{ .blur = 4 }};
const faint = [_]zui.style.Filter{.{ .opacity = 0.7 }};
const circle: zui.style.ClipPath = .{ .shape = .{ .circle = .{} } };
const mist: zui.geometry.Color = .rgba(0xffffff4d);

/// How `expectViewAsSoftware` compares a view.
const Comparison = struct {
    /// Where the left and the right half of its first video show, in logical
    /// pixels.
    spots: [2][2]f32 = .{ .{ 26, 26 }, .{ 86, 26 } },
    /// How far the seam of a picture reaches, in logical pixels: two pixels
    /// of the picture, as large as the view draws them.
    reach: f32 = 2,
    /// How many pixels may differ by more than `tolerance`. A plane's picture
    /// fades where it ends, and `isAtSeam` does not know the few pixels of a
    /// seam that fade there.
    strays: usize = 0,
};

/// The players of `Players`, each inside an element that makes an effect
/// group: a backdrop filter, as the glass around a chat client's timeline
/// is, a filter, and a clip path.
const Grouped = struct {
    pub const Props = struct { players: *const [3]*Player };
    const comparison: Comparison = .{};

    pub fn render(_: *Grouped, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 10, .padding = .all(10) });
        defer ui.close(page);
        const looks = [3]zui.style.Box{
            .{ .padding = .all(6), .radius = .all(8), .background = mist, .backdrop_filter = &frost },
            .{ .padding = .all(6), .background = mist, .filter = &faint },
            .{ .padding = .all(6), .background = mist, .clip_path = &circle },
        };
        for (props.players, &looks) |player, *look| {
            const around = ui.open(look.*);
            defer ui.close(around);
            ui.video(player, .{}, .{});
        }
    }
};

/// The players of `Players`, each cut by a rounded clip around it: with no
/// effect group, with a group around the clip, and with one inside it.
const Rounded = struct {
    pub const Props = struct { players: *const [3]*Player };
    const comparison: Comparison = .{};

    pub fn render(_: *Rounded, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 10, .padding = .all(10) });
        defer ui.close(page);
        const card: zui.style.Box = .{ .clip = true, .radius = .all(16) };
        const group: zui.style.Box = .{ .padding = .all(6), .background = mist, .filter = &faint };
        const plain = ui.open(card);
        ui.video(props.players[0], .{}, .{});
        ui.close(plain);
        for (props.players[1..], [2][2]zui.style.Box{ .{ group, card }, .{ card, group } }) |player, looks| {
            const outer = ui.open(looks[0]);
            defer ui.close(outer);
            const inner = ui.open(looks[1]);
            defer ui.close(inner);
            ui.video(player, .{}, .{});
        }
    }
};

/// The players of `Players`, the first two in boxes whose round corners cut
/// a picture that ends inside them, by itself and in an effect group, and
/// the third in one that a rounded clip cuts too.
const Letterboxed = struct {
    pub const Props = struct { players: *const [3]*Player };
    const comparison: Comparison = .{};

    pub fn render(_: *Letterboxed, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 10, .padding = .all(10) });
        defer ui.close(page);
        const box: zui.style.Box = .{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 64 }, .radius = .all(26), .background = mist };
        ui.video(props.players[0], box, .{ .fit = .contain });
        var faint_box = box;
        faint_box.filter = &faint;
        ui.video(props.players[1], faint_box, .{ .fit = .contain, .position = .top_left });
        const clip = ui.open(.{ .clip = true, .radius = .all(24) });
        defer ui.close(clip);
        ui.video(props.players[2], .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 80 }, .radius = .{ .top_left = 0, .top_right = 30, .bottom_right = 12, .bottom_left = 30 } }, .{ .fit = .contain });
    }
};

/// The players of `Players`, each in a plane of its own: turned about its
/// vertical middle, tilted back and made larger with round corners, and
/// turned as a page is, half opaque with round corners. Each has a bar over
/// its foot.
const Tilted = struct {
    pub const Props = struct { players: *const [3]*Player };
    const comparison: Comparison = .{ .spots = .{ .{ 34, 30 }, .{ 76, 30 } }, .reach = 4, .strays = 24 };

    pub fn render(_: *Tilted, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 20, .padding = .all(10) });
        defer ui.close(page);
        const turns = [3]Mat4{ .rotationY(0.6), Mat4.rotationX(0.7).times(.scaling(.{ .x = 1.2, .y = 1.2, .z = 1 })), .rotationZ(0.35) };
        const boxes = [3]zui.style.Box{
            .{},
            .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .radius = .all(16) },
            .{ .width = .{ .fixed = 50 }, .height = .{ .fixed = 80 }, .radius = .all(9), .opacity = 0.5 },
        };
        for (props.players, turns, boxes) |player, turn, box| {
            const seen = ui.open(.{ .perspective = 300 });
            defer ui.close(seen);
            const card = ui.open(.{ .padding = .all(4), .radius = .all(6), .background = mist, .transform = turn });
            defer ui.close(card);
            ui.video(player, box, .{ .fit = .cover });
            ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 8 }, .margin = .{ .top = .{ .fixed = -12 } }, .radius = .all(4), .background = .rgb(0xf59e0b) }));
        }
    }
};

/// The players of `Players` in boxes whose round corners cut a picture that
/// ends inside them, each in a tilted plane, and the third behind the back of
/// its plane.
const TiltedLetterboxed = struct {
    pub const Props = struct { players: *const [3]*Player };
    const comparison: Comparison = .{ .spots = .{ .{ 40, 42 }, .{ 70, 42 } }, .strays = 16 };

    pub fn render(_: *TiltedLetterboxed, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 20, .padding = .all(10), .perspective = 400 });
        defer ui.close(page);
        const turns = [3]Mat4{ .rotationY(0.6), .rotationX(-0.6), .rotationY(2.6) };
        const box: zui.style.Box = .{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 64 }, .radius = .all(26), .background = mist };
        for (props.players, turns, [3]zui.video.Look{ .{ .fit = .contain }, .{ .fit = .contain, .position = .top_left }, .{ .fit = .contain } }) |player, turn, look| {
            const card = ui.open(.{ .transform = turn });
            defer ui.close(card);
            ui.video(player, box, look);
        }
    }
};

/// The players of `Players` on black backgrounds of their own in tilted
/// planes: one that covers its background, one that shows half of it through,
/// and one that ends inside it.
const TiltedOnBlack = struct {
    pub const Props = struct { players: *const [3]*Player };
    const comparison: Comparison = .{ .spots = .{ .{ 40, 42 }, .{ 70, 42 } }, .reach = 4, .strays = 24 };

    pub fn render(_: *TiltedOnBlack, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 20, .padding = .all(10), .perspective = 400 });
        defer ui.close(page);
        const turns = [3]Mat4{ .rotationY(0.6), .rotationX(-0.6), .rotationZ(0.3) };
        const sizes = [3][2]f32{ .{ 80, 60 }, .{ 80, 60 }, .{ 60, 80 } };
        const looks = [3]zui.video.Look{ .{ .fit = .cover }, .{ .fit = .cover }, .{ .fit = .contain } };
        for (props.players, turns, sizes, looks, 0..) |player, turn, box, look, index| {
            const card = ui.open(.{ .transform = turn });
            defer ui.close(card);
            ui.video(player, .{ .width = .{ .fixed = box[0] }, .height = .{ .fixed = box[1] }, .background = .rgb(0x000000), .opacity = if (index == 1) 0.5 else 1 }, look);
        }
    }
};

/// Two of the players of `Players` in planes that pass through each other,
/// so that each is split, and the third in a plane that shows its back.
const Crossed = struct {
    pub const Props = struct { players: *const [3]*Player };
    const comparison: Comparison = .{ .spots = .{ .{ 62, 50 }, .{ 122, 50 } }, .reach = 4, .strays = 24 };

    pub fn render(_: *Crossed, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .direction = .row, .gap = 30, .padding = .all(10), .perspective = 500 });
        defer ui.close(page);
        const box: zui.style.Box = .{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .radius = .all(70) };
        {
            const stage = ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .transform_style = .preserve_3d, .transform = .rotationX(-0.3) });
            defer ui.close(stage);
            for (props.players[0..2], [2]Mat4{ .rotationY(0.7), Mat4.translation(.{ .x = 0, .y = -80, .z = 0 }).times(.rotationY(-0.7)) }) |player, turn| {
                var turned = box;
                turned.transform = turn;
                ui.video(player, turned, .{ .fit = .fill });
            }
        }
        ui.video(props.players[2], .{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 80 }, .transform = .rotationY(2.5) }, .{});
    }
};

/// The players of `Players` where planes meet rounded clips and effect
/// groups: a clip in a plane that another one cuts, a group in a plane, and
/// a plane in a group.
const Nested = struct {
    pub const Props = struct { players: *const [3]*Player };
    const comparison: Comparison = .{ .spots = .{ .{ 30, 30 }, .{ 70, 30 } }, .strays = 16 };

    pub fn render(_: *Nested, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 16, .padding = .all(10), .perspective = 400 });
        defer ui.close(page);
        const group: zui.style.Box = .{ .padding = .all(6), .background = mist, .filter = &faint };
        const plane: zui.style.Box = .{ .transform = .rotationY(0.6) };
        const clip: zui.style.Box = .{ .clip = true, .radius = .all(16) };
        var clipped = clip;
        clipped.transform = .rotationX(-0.5);
        for (props.players, [3][2]zui.style.Box{ .{ clip, clipped }, .{ plane, group }, .{ group, plane } }) |player, looks| {
            const outer = ui.open(looks[0]);
            defer ui.close(outer);
            const inner = ui.open(looks[1]);
            defer ui.close(inner);
            ui.video(player, .{}, .{});
        }
    }
};

/// The players of `Players` in planes that something outside cuts or fades:
/// two larger than the rounded clip around their plane, the second of them in
/// a group, and one in a view that fades inside more groups than the renderer
/// gives textures.
const Surrounded = struct {
    pub const Props = struct { players: *const [3]*Player };
    const comparison: Comparison = .{ .spots = .{ .{ 30, 40 }, .{ 70, 40 } }, .strays = 16 };
    const larger: Mat4 = Mat4.rotationX(-0.5).times(.scaling(.{ .x = 1.4, .y = 1.6, .z = 1 }));

    const Tilted = struct {
        pub const Props = struct { player: *Player };

        pub fn render(_: *@This(), ui: *zui.Ui, props: @This().Props) !void {
            const seen = ui.open(.{ .perspective = 400 });
            defer ui.close(seen);
            ui.video(props.player, .{ .transform = .rotationY(0.6) }, .{});
        }
    };

    pub fn render(_: *Surrounded, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 16, .padding = .all(10) });
        defer ui.close(page);
        for (props.players[0..2], [2]zui.style.Box{ .{}, .{ .padding = .all(4), .background = mist, .filter = &faint } }) |player, group| {
            const outer = ui.open(group);
            defer ui.close(outer);
            const clip = ui.open(.{ .clip = true, .radius = .all(18), .perspective = 400 });
            defer ui.close(clip);
            ui.video(player, .{ .transform = larger }, .{});
        }
        sink(ui, props.players[2], Planner.max_depth);
    }

    fn sink(ui: *zui.Ui, player: *Player, left: u32) void {
        const box = ui.open(if (left == 0) .{ .opacity = 0.5 } else .{ .id = .index(left), .filter = &.{.{ .brightness = 1 }} });
        defer ui.close(box);
        if (left != 0) return sink(ui, player, left - 1);
        _ = ui.mount(Surrounded.Tilted, .{ .player = player }, .{});
    }
};

/// Saves the two pictures of `size` that `expectViewAsSoftware` compares, this
/// renderer's and the software renderer's, under `images_dir`.
fn savePictures(name: []const u8, scale: f32, now: i64, size: [2]u32, pictures: [2][]const u8) !void {
    const cwd = Io.Dir.cwd();
    try cwd.createDirPath(testing.io, build_options.images_dir);
    for ([_][]const u8{ "vulkan", "software" }, pictures) |kind, pixels| {
        var buffer: [Io.Dir.max_path_bytes]u8 = undefined;
        const path = try std.mem.print(&buffer, "{s}/{s}-{d}x-{d}.{s}.png", .{ build_options.images_dir, name, scale, now, kind });
        try zui.image.writePngFile(gpa, testing.io, cwd, path, size[0], size[1], pixels);
    }
}

/// Draws `View` at `scale` with this renderer and with the software
/// one, each frame from `frames` milliseconds on its window's clock, and
/// expects after each that the two are the same but at the seams of the
/// pictures, and that the first video shows the two colors of the picture
/// its player shows.
fn expectViewAsSoftware(comptime View: type, scale: f32, frames: []const i64) !void {
    const io = testing.io;
    const comparison: Comparison = View.comparison;
    const size: zui.geometry.Size = .{ .w = 300, .h = 110 };
    var shown: Players = try .init();
    defer shown.deinit();
    var window: zui.testing.Window = try .init(gpa, io, View, .{ .players = &shown.players }, .{ .size = size, .scale = scale, .has_damage = true, .background = paper });
    defer window.deinit();
    try window.frame();
    var vulkan: Renderer = try .init(gpa, io, try test_context.get(), .headless, window.core.scene.pixelSize());
    defer vulkan.deinit();

    var reference: Players = try .init();
    defer reference.deinit();
    var mirror: zui.testing.Window = try .init(gpa, io, View, .{ .players = &reference.players }, .{ .size = size, .scale = scale, .has_damage = true, .background = paper });
    defer mirror.deinit();
    try mirror.frame();
    var software: zui.software.Renderer = try .init(gpa, io, .headless, mirror.core.scene.pixelSize());
    defer software.deinit();

    // The first draw starts the decoding, and the frames after show a
    // picture each. Only the damage that the videos' steps make draws.
    try vulkan.draw(&window.core.scene);
    try software.draw(&mirror.core.scene);
    for (frames) |now| {
        shown.wait();
        reference.wait();
        try window.runTimers(at(now));
        try window.runFrameTimers();
        try vulkan.draw(&window.core.scene);
        try mirror.runTimers(at(now));
        try mirror.runFrameTimers();
        try software.draw(&mirror.core.scene);
        if (now == frames[0]) for (shown.players, reference.players) |player, mirrored| {
            player.play();
            mirrored.play();
        };

        const vulkan_pixels = try vulkan.readPixels(gpa);
        defer gpa.free(vulkan_pixels);
        Renderer.unpremultiply(vulkan_pixels);
        const software_pixels = software.pixels();
        const width: usize = window.core.scene.pixelSize()[0];
        const height: usize = window.core.scene.pixelSize()[1];
        var largest: u8 = 0;
        var apart: usize = 0;
        var seam: usize = 0;
        for (0..height) |y| for (0..width) |x| {
            if (isAtSeam(software_pixels, width, height, x, y, @intFromFloat(comparison.reach * scale))) {
                seam += 1;
                continue;
            }
            const a = vulkan_pixels[(y * width + x) * 4 ..][0..4];
            const b = software_pixels[(y * width + x) * 4 ..][0..4];
            var difference: u8 = 0;
            for (a, b) |got, expected| difference = @max(difference, @max(got, expected) - @min(got, expected));
            largest = @max(largest, difference);
            if (difference > tolerance) apart += 1;
        };
        try savePictures(@typeName(View), scale, now, .{ @intCast(width), @intCast(height) }, .{ vulkan_pixels, software_pixels });
        errdefer std.debug.print("at scale {d} and {d} ms the largest difference is {d}, {d} pixels are more than {d} apart, and {d} pixels are at a seam\n", .{ scale, now, largest, apart, tolerance, seam });
        try testing.expect(seam < width * height / 20);
        try testing.expect(apart <= comparison.strays);

        const picture = shown.players[0].showing().?;
        const index: u32 = @intCast(@divFloor(picture.time.toMilliseconds(), 40));
        const colors = zui.video.Made.colorsOf(index);
        for (comparison.spots, colors) |spot, color| {
            const x: usize = @intFromFloat(spot[0] * scale);
            const y: usize = @intFromFloat(spot[1] * scale);
            const pixel = vulkan_pixels[(y * width + x) * 4 ..][0..4];
            errdefer std.debug.print("at scale {d} and {d} ms the video shows {any} where picture {d} is {any}\n", .{ scale, now, pixel.*, index, color });
            for (pixel, color) |got, expected| try testing.expect(@max(got, expected) - @min(got, expected) <= tolerance);
        }
    }
    try vulkan.waitIdle();
}

test "a video inside an effect group draws on the GPU as the software renderer draws it, at scales 1 and 2" {
    for ([_]f32{ 1, 2 }) |scale| try expectViewAsSoftware(Grouped, scale, &.{ 10, 50, 90, 130 });
}

/// How many threads of this process belong to an FFmpeg decoder, which
/// names each of its threads `av:<codec>:df<n>`, as `src/video/file_test.zig`
/// counts them.
fn decoderThreads(io: Io) !usize {
    var tasks = try Io.Dir.openDirAbsolute(io, "/proc/self/task", .{ .iterate = true });
    defer tasks.close(io);
    var count: usize = 0;
    var entries = tasks.iterate();
    while (try entries.next(io)) |entry| {
        var path: [64]u8 = undefined;
        var name: [32]u8 = undefined;
        const comm = tasks.readFile(io, try std.mem.print(&path, "{s}/comm", .{entry.name}), &name) catch |err| switch (err) {
            // The thread ended since the directory was read.
            error.FileNotFound => continue,
            else => |e| return e,
        };
        if (std.mem.startsWith(u8, comm, "av:")) count += 1;
    }
    return count;
}

test "a rounded clip cuts the video it holds on the GPU as the software renderer cuts it" {
    for ([_]f32{ 1, 2 }) |scale| try expectViewAsSoftware(Rounded, scale, &.{ 10, 50 });
}

test "the round corners of a box cut a video that ends inside it on the GPU as the software renderer cuts it" {
    for ([_]f32{ 1, 2 }) |scale| try expectViewAsSoftware(Letterboxed, scale, &.{ 10, 50, 90 });
}

/// The first player of `Players` in a card that `turn` turns, at rest at 0.
const Turning = struct {
    pub const Props = struct { player: *Player, turn: *const f32 };

    pub fn render(_: *Turning, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 400 });
        defer ui.close(page);
        const card = ui.open(.{ .padding = .all(6), .background = mist, .transform = if (props.turn.* == 0) .identity else .rotationY(props.turn.*) });
        defer ui.close(card);
        ui.video(props.player, .{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 60 }, .radius = .all(12) }, .{ .fit = .cover });
    }
};

test "a video shows in each frame while its element goes to a plane and back, and in the same pixels at both ends" {
    const io = testing.io;
    var shown: Players = try .init();
    defer shown.deinit();
    const player = shown.players[0];
    var turn: f32 = 0;
    var window: zui.testing.Window = try .init(gpa, io, Turning, .{ .player = player, .turn = &turn }, .{ .size = .{ .w = 140, .h = 100 }, .scale = 1.5, .has_damage = true, .background = paper });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    const width, const height = drawn.pixelSize();
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, .{ width, height });
    defer renderer.deinit();
    try renderer.draw(drawn);
    player.waitQueued(1);
    var flat: ?[]u8 = null;
    defer if (flat) |pixels| gpa.free(pixels);
    for ([_]f32{ 0, 0.00001, 0.3, 0.7, 0.3, 0.00001, 0 }, 0..) |angle, step| {
        turn = angle;
        window.invalidate();
        try window.runTimers(at(10 + 16 * @as(i64, @intCast(step))));
        try window.runFrameTimers();
        try window.frame();
        try renderer.draw(drawn);
        const pixels = try renderer.readPixels(gpa);
        defer gpa.free(pixels);
        Renderer.unpremultiply(pixels);
        errdefer std.debug.print("at an angle of {d} in step {d}\n", .{ angle, step });
        for ([2]usize{ width / 2 - 24, width / 2 + 24 }, zui.video.Made.colorsOf(0)) |x, color| {
            for (pixels[(height / 2 * width + x) * 4 ..][0..4], color) |got, expected| try testing.expect(@max(got, expected) - @min(got, expected) <= tolerance);
        }
        const first = flat orelse {
            flat = try gpa.dupe(u8, pixels);
            continue;
        };
        if (angle > 0.0001) continue;
        for (first, pixels) |a, b| try testing.expect(@max(a, b) - @min(a, b) <= 1);
    }
    try renderer.waitIdle();
}

test "the pipelines that draw a video come from the file that another context saved" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try Io.Dir.path.join(gpa, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    defer gpa.free(dir);
    var saved: usize = 0;
    for (0..2) |round| {
        var context: Context = try .initOptions(gpa, io, .{ .pipeline_cache_dir = dir });
        defer context.deinit();
        const player = try Player.createMade(gpa, io, .{ .width = 80, .height = 40, .count = 8 });
        defer player.destroy();
        var turn: f32 = 0;
        var window: zui.testing.Window = try .init(gpa, io, Turning, .{ .player = player, .turn = &turn }, .{ .size = .{ .w = 140, .h = 100 }, .background = paper });
        defer window.deinit();
        var renderer: Renderer = try .init(gpa, io, &context, .headless, .{ 140, 100 });
        defer renderer.deinit();
        try context.savePipelineCache(io);
        // The file holds the pipelines of a video at rest, and then those of
        // one in a plane.
        for ([_]f32{ 0, 0.5 }) |angle| {
            turn = angle;
            window.invalidate();
            try window.frame();
            const before = context.pipeline_cache.saved_len;
            try renderer.draw(&window.core.scene);
            if (round == 0) try testing.expect(context.pipeline_cache.saved_len > before);
        }
        try renderer.waitIdle();
        if (round == 1) try testing.expectEqual(saved, context.pipeline_cache.saved_len);
        saved = context.pipeline_cache.saved_len;
    }
}

test "a program that plays a video keeps its pipelines where one with other shaders starts and saves beside it" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try Io.Dir.path.join(gpa, &.{ ".zig-cache", "tmp", &tmp.sub_path });
    defer gpa.free(dir);
    var saved: usize = 0;
    for (0..2) |_| {
        var context: Context = try .initOptions(gpa, io, .{ .pipeline_cache_dir = dir });
        defer context.deinit();
        try testing.expectEqual(saved, context.pipeline_cache.saved_len);
        var other: Context = try .init(gpa, io);
        defer other.deinit();
        const cache: Renderer.PipelineCache = try .init(gpa, io, other.device, other.pipeline_cache.identity, 0, dir);
        other.pipeline_cache.deinit(gpa, other.device);
        other.pipeline_cache = cache;

        const player = try Player.createMade(gpa, io, .{ .width = 80, .height = 40, .count = 8 });
        defer player.destroy();
        var turn: f32 = 0;
        var window: zui.testing.Window = try .init(gpa, io, Turning, .{ .player = player, .turn = &turn }, .{ .size = .{ .w = 140, .h = 100 }, .background = paper });
        defer window.deinit();
        var renderer: Renderer = try .init(gpa, io, &context, .headless, .{ 140, 100 });
        defer renderer.deinit();
        try window.frame();
        try renderer.draw(&window.core.scene);
        try renderer.waitIdle();
        try context.savePipelineCache(io);
        if (saved != 0) try testing.expectEqual(saved, context.pipeline_cache.saved_len);
        saved = context.pipeline_cache.saved_len;

        var beside: Renderer = try .init(gpa, io, &other, .headless, .{ 8, 8 });
        defer beside.deinit();
        try other.savePipelineCache(io);
    }
}

test "a video in a plane draws on the GPU as the software renderer draws it, turned, tilted and made larger" {
    for ([_]f32{ 1, 2 }) |scale| try expectViewAsSoftware(Tilted, scale, &.{ 10, 50 });
}

test "the round corners of a box in a plane cut a video that ends inside it, seen from both sides" {
    for ([_]f32{ 1, 2 }) |scale| try expectViewAsSoftware(TiltedLetterboxed, scale, &.{ 10, 50 });
}

test "a video in a plane covers the background under it, or shows it where the picture ends or is not opaque" {
    for ([_]f32{ 1, 2 }) |scale| try expectViewAsSoftware(TiltedOnBlack, scale, &.{ 10, 50 });
}

test "videos in planes that pass through each other are split where they do" {
    for ([_]f32{ 1, 2 }) |scale| try expectViewAsSoftware(Crossed, scale, &.{ 10, 50 });
}

test "a video draws in a group in a plane, in a plane in a group, and inside rounded clips in and around a plane" {
    for ([_]f32{ 1, 2 }) |scale| try expectViewAsSoftware(Nested, scale, &.{ 10, 50 });
}

test "a rounded clip around a plane cuts the video in it, and the groups around it fade it, also one too deep for a texture" {
    for ([_]f32{ 1, 2 }) |scale| try expectViewAsSoftware(Surrounded, scale, &.{ 10, 50 });
}

test "a decoder on the GPU starts the threads that gpu_thread_count names, where a decoder in software starts one for each core" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const io = testing.io;
    var renderer: Renderer = try .init(gpa, io, try test_context.get(), .headless, .{ 640, 180 });
    defer renderer.deinit();
    if (renderer.device.decoding == null) return error.SkipZigTest;

    const samples = try Io.Dir.cwd().openDir(io, "examples/video", .{});
    defer samples.close(io);
    const on_gpu = try Player.openPath(gpa, io, samples, "clip.mp4", .{});
    const players: [2]?*Player = .{ on_gpu, null };
    var window: zui.testing.Window = try .init(gpa, io, Pair, .{ .players = &players }, .{ .size = .{ .w = 640, .h = 180 }, .background = paper });
    defer window.deinit();
    try window.frame();
    try renderer.draw(&window.core.scene);
    on_gpu.waitQueued(Player.queue_len);
    try testing.expectEqual(.vulkan, on_gpu.source.file.acceleration().?);
    // A decoder of one thread decodes on the thread that calls it, and
    // FFmpeg starts none of its own.
    const count = Player.File.gpu_thread_count;
    const on_gpu_threads = try decoderThreads(io);
    try renderer.waitIdle();
    on_gpu.destroy();

    const in_software = try Player.openPath(gpa, io, samples, "clip.mp4", .{ .decodes_on_gpu = false });
    defer in_software.destroy();
    in_software.begin(.{});
    in_software.waitQueued(1);
    const in_software_threads = try decoderThreads(io);
    errdefer std.debug.print("the decoder on the GPU had {d} threads, and the decoder in software {d}\n", .{ on_gpu_threads, in_software_threads });
    try testing.expectEqual(if (count == 1) 0 else count, on_gpu_threads);
    // FFmpeg starts one more than the cores, and two on one core.
    try testing.expect(in_software_threads >= 2);
}
