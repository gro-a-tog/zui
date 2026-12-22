//! Tests of a video whose GPU has no room for what its picture needs: the
//! renderer holds the frame, and a try once the wait is over shows the
//! picture the player shows then, as a renderer with room draws it. A GPU
//! decoder that runs out of memory partway through a file decodes on in
//! software. The refusals are injected, never caused by filling the GPU's
//! memory.
//!
//! Only a build with `-Dvideo` has the shaders, so only it runs these.
//!
//! Modelled on `video_test.zig`, which draws made-up pictures and a file.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Player = zui.video.Player;
const Renderer = @import("Renderer.zig");
const test_context = @import("test_context.zig");

const paper: zui.geometry.Color = .rgb(0x1e293b);

/// One box that shows one player at its own size.
const One = struct {
    pub const Props = struct { player: *Player };

    pub fn render(_: *One, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10) });
        defer ui.close(page);
        ui.video(props.player, .{}, .{});
    }
};

fn at(milliseconds: i64) Io.Timestamp {
    return .fromNanoseconds(milliseconds * std.time.ns_per_ms);
}

/// A window that shows one player, and a renderer that draws it.
const Stage = struct {
    player: *Player,
    window: zui.testing.Window,
    renderer: Renderer,
    now: i64 = 0,

    fn init(stage: *Stage, player: *Player, size: zui.geometry.Size) !void {
        stage.player = player;
        stage.now = 0;
        stage.window = try .init(gpa, testing.io, One, .{ .player = player }, .{ .size = size, .background = paper });
        errdefer stage.window.deinit();
        try stage.window.frame();
        stage.renderer = try .init(gpa, testing.io, try test_context.get(), .headless, stage.window.core.scene.pixelSize());
        stage.renderer.first_retry = .fromSeconds(3600);
    }

    fn deinit(stage: *Stage) void {
        stage.renderer.deinit();
        stage.window.deinit();
    }

    /// Waits for the player's next picture, moves the window's clock on,
    /// and draws the frame.
    fn step(stage: *Stage) !void {
        stage.player.waitQueued(1);
        stage.now += 40;
        try stage.window.runTimers(at(stage.now));
        try stage.window.runFrameTimers();
        stage.window.core.scene.damageAll();
        try stage.renderer.draw(&stage.window.core.scene);
    }

    /// What a renderer that always had room draws of the window now.
    fn reference(stage: *Stage) ![]u8 {
        const drawn = &stage.window.core.scene;
        var renderer: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, drawn.pixelSize());
        defer renderer.deinit();
        drawn.damageAll();
        try renderer.draw(drawn);
        return renderer.readPixels(gpa);
    }
};

/// Fails, naming what it found, unless the renderer holds frames after
/// `tries` tries, where zero is holding none.
fn expectTries(renderer: *const Renderer, when: []const u8, tries: u32) !void {
    if (renderer.held.tries == tries) return;
    std.debug.print("{s}: the renderer holds its frames after {d} tries, where {d} were expected\n", .{ when, renderer.held.tries, tries });
    return error.TestUnexpectedResult;
}

/// Draws a video's first picture with the GPU refusing what `which` counts,
/// and fails unless the frame is held with the picture before it, and a
/// try once the wait is over shows the player's picture then.
fn expectHeldVideo(comptime which: enum { buffer, image }) !void {
    // The renderer warns of the GPU's lack of room, which is what the test
    // asks for.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    const player = try Player.createMade(gpa, testing.io, .{ .width = 80, .height = 40, .count = 8 });
    defer player.destroy();
    var stage: Stage = undefined;
    try stage.init(player, .{ .w = 120, .h = 80 });
    defer stage.deinit();
    var failures: std.atomic.Value(u32) = .init(0);
    switch (which) {
        .buffer => stage.renderer.buffer_failures = &failures,
        .image => stage.renderer.image_failures = &failures,
    }
    const renderer = &stage.renderer;

    // The first draw starts the decoding.
    try renderer.draw(&stage.window.core.scene);
    const before = try renderer.readPixels(gpa);
    defer gpa.free(before);

    failures.store(1, .release);
    try stage.step();
    try expectTries(renderer, "after the first picture was refused", 1);
    try testing.expectEqual(0, renderer.video.stats.uploads);
    {
        const pixels = try renderer.readPixels(gpa);
        defer gpa.free(pixels);
        try testing.expectEqualSlices(u8, before, pixels);
    }

    // The player moves on while the wait runs.
    const refused = player.showing().?.stamp;
    player.play();
    for (0..3) |_| try stage.step();
    try expectTries(renderer, "while the wait runs", 1);
    try testing.expect(player.showing().?.stamp != refused);

    renderer.held.retry_at = .now(testing.io, .awake);
    try stage.step();
    try expectTries(renderer, "after a try with room", 0);
    try testing.expectEqual(1, renderer.video.stats.uploads);
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);
    const expected = try stage.reference();
    defer gpa.free(expected);
    try testing.expectEqualSlices(u8, expected, pixels);
    try testing.expect(!std.mem.eql(u8, before, pixels));
}

test "a video whose staging buffer the GPU has no room for holds the frame, and a try shows the picture the player shows then" {
    try expectHeldVideo(.buffer);
}

test "a video whose texture the GPU has no room for holds the frame, and a try shows the picture the player shows then" {
    try expectHeldVideo(.image);
}

test "a GPU decoder that runs out of memory partway through a file decodes on in software" {
    testing.log_level = .err;
    defer testing.log_level = .warn;
    const io = testing.io;
    var probe: Renderer = try .init(gpa, io, try test_context.get(), .headless, .{ 8, 8 });
    const has_decoding = probe.device.decoding != null;
    probe.deinit();
    if (!has_decoding) return error.SkipZigTest;

    const samples = try Io.Dir.cwd().openDir(io, "examples/video", .{});
    defer samples.close(io);
    var failures: std.atomic.Value(u32) = .init(0);
    const player = try Player.openPath(gpa, io, samples, "clip.mp4", .{ .decode_failures = &failures });
    defer player.destroy();
    var stage: Stage = undefined;
    try stage.init(player, .{ .w = 340, .h = 200 });
    defer stage.deinit();
    try stage.renderer.draw(&stage.window.core.scene);
    try stage.step();
    player.play();
    for (0..4) |_| try stage.step();
    try testing.expectEqual(.gpu, player.showing().?.format);
    try testing.expectEqual(.vulkan, player.source.file.acceleration().?);

    failures.store(1, .release);
    var last = player.showing().?.time;
    var moved: usize = 0;
    for (0..60) |_| {
        try stage.step();
        if (player.failed()) |err| {
            std.debug.print("the player stopped: {t}\n", .{err});
            return error.TestUnexpectedResult;
        }
        const shown = player.showing().?;
        if (shown.format == .planes and shown.time.nanoseconds > last.nanoseconds) moved += 1;
        last = shown.time;
        if (moved == 3) break;
    }
    try testing.expectEqual(0, failures.load(.acquire));
    try testing.expectEqual(.software, player.source.file.acceleration().?);
    try testing.expectEqual(3, moved);
}
