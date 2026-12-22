//! Tests of a window whose GPU has no room for a swapchain, a canvas or a
//! buffer: the window keeps its last frame, holds its draws, and a try once
//! the wait is over draws what a renderer that always had room draws. The
//! refusals are injected through the renderer's counts, never caused by
//! filling the GPU's memory.
//!
//! The tests of a window open one on the display that
//! `ZUI_TEST_WAYLAND_DISPLAY` names, as the Wayland platform's own tests
//! do, and are skipped without it.
//!
//! Modelled on `memory_test.zig`, whose stage draws a scene filled by hand.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Color = zui.geometry.Color;
const Rect = zui.geometry.Rect;
const scene = zui.scene;
const Platform = @import("wayland");
const Renderer = @import("Renderer.zig");
const test_context = @import("test_context.zig");

/// As `software_test.zig` allows between two renderers.
const tolerance = 1;

const everything: Rect = .{ .w = 4096, .h = 4096 };
const paper: Color = .rgb(0x1e293b);

/// A scene filled by hand: one segment of `records` that one item draws.
const Picture = struct {
    drawn: scene.Scene = .empty,

    fn init(records: []const scene.Record) !Picture {
        var picture: Picture = .{};
        errdefer picture.drawn.deinit(gpa);
        picture.drawn.background = paper;
        var segment: scene.Segment = .{};
        errdefer segment.records.deinit(gpa);
        try segment.records.appendSlice(gpa, records);
        try picture.drawn.segments.append(gpa, segment);
        try picture.drawn.placements.append(gpa, .{ .clip = everything });
        try picture.drawn.items.append(gpa, .{ .segment = 0, .first = 0, .len = @intCast(records.len), .placement = 0 });
        return picture;
    }

    fn deinit(picture: *Picture) void {
        picture.drawn.deinit(gpa);
    }

    /// Readies all of the scene for a draw at `size` device pixels.
    fn at(picture: *Picture, size: [2]u32) *const scene.Scene {
        picture.drawn.viewport = .{ .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) };
        picture.drawn.damageAll();
        return &picture.drawn;
    }
};

/// Quads that reach the corners of any size, so that a picture of the
/// wrong size differs.
fn corners() [5]scene.Record {
    return .{
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 40, .h = 30 }, .background = .rgb(0xef4444) }),
        .quad(.{ .rect = .{ .x = 30, .y = 20, .w = 3000, .h = 10 }, .background = .rgb(0x22c55e) }),
        .quad(.{ .rect = .{ .x = 50, .y = 40, .w = 10, .h = 3000 }, .background = .rgb(0x3b82f6) }),
        .quad(.{ .rect = .{ .x = 100, .y = 100, .w = 64, .h = 48 }, .background = .rgb(0xfacc15), .corner_radii = .all(12) }),
        .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 4096, .h = 4096 }, .background = .rgba(0xffffff20) }),
    };
}

/// What a headless renderer that always had room draws of `drawn`.
fn reference(drawn: *const scene.Scene, size: [2]u32) ![]u8 {
    var renderer: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, size);
    defer renderer.deinit();
    try renderer.draw(drawn);
    return renderer.readPixels(gpa);
}

/// Fails, naming `when` and the first pixel apart, unless `found` is
/// `expected` within `tolerance`.
fn expectPicture(when: []const u8, expected: []const u8, found: []const u8) !void {
    if (expected.len != found.len) {
        std.debug.print("{s}: the picture holds {d} bytes, where {d} were expected\n", .{ when, found.len, expected.len });
        return error.TestUnexpectedResult;
    }
    for (expected, found, 0..) |want, got, index| {
        if (@max(want, got) - @min(want, got) <= tolerance) continue;
        std.debug.print("{s}: byte {d} of pixel {d} is {d}, where {d} was expected\n", .{ when, index % 4, index / 4, got, want });
        return error.TestUnexpectedResult;
    }
}

/// Fails, naming what it found, unless the renderer holds frames after
/// `tries` tries, where zero is holding none.
fn expectTries(renderer: *const Renderer, when: []const u8, tries: u32) !void {
    if (renderer.held.tries == tries) return;
    std.debug.print("{s}: the renderer holds its frames after {d} tries, where {d} were expected\n", .{ when, renderer.held.tries, tries });
    return error.TestUnexpectedResult;
}

/// Ends the wait for the next try, as time passing would.
fn endWait(renderer: *Renderer) void {
    renderer.held.retry_at = .now(testing.io, .awake);
}

test "a GPU with no room for a larger buffer holds the frame, and a try draws what a renderer with room draws" {
    // The renderer warns of the GPU's lack of room, which is what the test
    // asks for.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    const size: [2]u32 = .{ 96, 64 };
    var renderer: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, size);
    defer renderer.deinit();
    renderer.first_retry = .fromSeconds(3600);
    var failures: std.atomic.Value(u32) = .init(0);
    renderer.buffer_failures = &failures;

    var first: Picture = try .init(&corners());
    defer first.deinit();
    try renderer.draw(first.at(size));
    const shown = try renderer.readPixels(gpa);
    defer gpa.free(shown);

    // More records than the frame's buffer of records holds, and more
    // texels than its staging buffer holds.
    var records: [3000]scene.Record = undefined;
    for (&records, 0..) |*record, index| record.* = .quad(.{
        .rect = .{ .x = @floatFromInt(index % 96), .y = @floatFromInt(index / 96), .w = 1, .h = 1 },
        .background = .rgb(@intCast(0x102030 + index)),
    });
    var many: Picture = try .init(&records);
    defer many.deinit();
    const texels = try gpa.alloc(u8, 256 * 300);
    defer gpa.free(texels);
    @memset(texels, 0x80);
    try many.drawn.uploads.append(gpa, .{ .format = .a8, .page = 0, .rect = .{ .x = 0, .y = 0, .w = 256, .h = 300 }, .start = 0 });
    try many.drawn.upload_bytes.appendSlice(gpa, texels);

    failures.store(1, .release);
    try renderer.draw(many.at(size));
    try expectTries(&renderer, "after the buffer of records was refused", 1);
    {
        const pixels = try renderer.readPixels(gpa);
        defer gpa.free(pixels);
        try expectPicture("while the frame is held", shown, pixels);
    }
    // The try finds no room for the staging buffer either.
    endWait(&renderer);
    failures.store(1, .release);
    try renderer.draw(many.at(size));
    try expectTries(&renderer, "after the staging buffer was refused", 2);

    endWait(&renderer);
    try renderer.draw(many.at(size));
    try expectTries(&renderer, "after a try with room", 0);
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);
    const expected = try reference(many.at(size), size);
    defer gpa.free(expected);
    try expectPicture("after a try with room", expected, pixels);
}

/// A window of the Wayland platform on the display that
/// `ZUI_TEST_WAYLAND_DISPLAY` names, and a renderer that draws into it.
const Shown = struct {
    platform: Platform,
    window: *Platform.Window,
    renderer: Renderer,
    picture: Picture,
    swapchains: std.atomic.Value(u32) = .init(0),
    canvases: std.atomic.Value(u32) = .init(0),
    acquires: std.atomic.Value(u32) = .init(0),

    /// Opens the window, and draws its first frame once the compositor
    /// configured it. Skips the test without a display. `shown` keeps its
    /// address, which the renderer's counts point into.
    fn init(shown: *Shown) !void {
        const display = testing.environ.getPosix("ZUI_TEST_WAYLAND_DISPLAY") orelse return error.SkipZigTest;
        shown.platform = try .init(gpa, testing.io, .{ .app_id = "dev.zui.test", .display = display });
        errdefer shown.platform.deinit();
        shown.window = try shown.platform.openWindow(.{ .title = "zui room test", .size = .{ .w = 320, .h = 200 } });
        errdefer shown.platform.closeWindow(shown.window);
        try shown.awaitConfigure();
        shown.renderer = try .init(gpa, testing.io, try test_context.get(), shown.window.surface(), shown.window.pixelSize());
        errdefer shown.renderer.deinit();
        shown.renderer.first_retry = .fromSeconds(3600);
        shown.swapchains = .init(0);
        shown.canvases = .init(0);
        shown.acquires = .init(0);
        shown.renderer.swapchain_failures = &shown.swapchains;
        shown.renderer.canvas_failures = &shown.canvases;
        shown.renderer.acquire_failures = &shown.acquires;
        shown.picture = try .init(&corners());
        errdefer shown.picture.deinit();
        try shown.draw(shown.window.pixelSize());
    }

    fn deinit(shown: *Shown) void {
        shown.renderer.deinit();
        shown.picture.deinit();
        shown.platform.closeWindow(shown.window);
        shown.platform.deinit();
    }

    /// Waits for the compositor's first configure of the window.
    fn awaitConfigure(shown: *Shown) !void {
        const deadline = (Io.Timeout{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } }).toDeadline(testing.io);
        var envelopes: [8]zui.input.Envelope = undefined;
        while (true) {
            const count = try shown.platform.wait(deadline, &envelopes);
            if (count == 0) return error.TestExpectedConfigure;
            for (envelopes[0..count]) |envelope| if (envelope.event == .resize) return;
        }
    }

    /// Hands the compositor's events to the platform, which answers what
    /// the compositor asks, for a tenth of a second.
    fn pump(shown: *Shown) !void {
        const deadline = (Io.Timeout{ .duration = .{ .raw = .fromMilliseconds(100), .clock = .awake } }).toDeadline(testing.io);
        var envelopes: [8]zui.input.Envelope = undefined;
        while (try shown.platform.wait(deadline, &envelopes) != 0) {}
    }

    fn draw(shown: *Shown, size: [2]u32) !void {
        try shown.renderer.draw(shown.picture.at(size));
        try shown.pump();
    }

    /// Fails, naming `when`, unless the window shows its swapchain at
    /// `size`, drawn as a renderer with room draws it.
    fn expectShown(shown: *Shown, when: []const u8, size: [2]u32) !void {
        if (shown.renderer.target != .window) {
            std.debug.print("{s}: the window has no swapchain\n", .{when});
            return error.TestUnexpectedResult;
        }
        const made = shown.renderer.target.window.swapchain.size;
        if (!std.mem.eql(u32, &made, &size)) {
            std.debug.print("{s}: the swapchain is {d} by {d}, where {d} by {d} was expected\n", .{ when, made[0], made[1], size[0], size[1] });
            return error.TestUnexpectedResult;
        }
        const pixels = try shown.renderer.readPixels(gpa);
        defer gpa.free(pixels);
        const expected = try reference(shown.picture.at(size), size);
        defer gpa.free(expected);
        try expectPicture(when, expected, pixels);
    }
};

test "a window whose GPU has no room for the swapchain of a new size keeps its last frame, and a try shows it at that size" {
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var shown: Shown = undefined;
    try shown.init();
    defer shown.deinit();
    const first = shown.window.pixelSize();
    try shown.expectShown("before the resize", first);

    const smaller: [2]u32 = .{ first[0] - 40, first[1] - 30 };
    _ = shown.renderer.takePresent();
    shown.swapchains.store(1, .release);
    try shown.renderer.resize(smaller);
    try expectTries(&shown.renderer, "after the resize was refused", 1);
    try shown.draw(smaller);
    try expectTries(&shown.renderer, "after a draw while the wait runs", 1);
    if (shown.renderer.takePresent()) return error.TestUnexpectedPresent;

    endWait(&shown.renderer);
    try shown.draw(smaller);
    try expectTries(&shown.renderer, "after a try with room", 0);
    try shown.expectShown("after a try with room", smaller);
}

test "a window whose GPU has no room for the canvas of a new size keeps its last frame, and a try shows it at that size" {
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var shown: Shown = undefined;
    try shown.init();
    defer shown.deinit();
    const first = shown.window.pixelSize();

    const larger: [2]u32 = .{ first[0] + 40, first[1] + 30 };
    shown.canvases.store(2, .release);
    try shown.renderer.resize(larger);
    try expectTries(&shown.renderer, "after the canvas was refused", 1);
    // The first try finds no room either, and waits longer.
    endWait(&shown.renderer);
    try shown.draw(larger);
    try expectTries(&shown.renderer, "after a try without room", 2);

    endWait(&shown.renderer);
    try shown.draw(larger);
    try expectTries(&shown.renderer, "after a try with room", 0);
    try shown.expectShown("after a try with room", larger);
}

test "resizes while a window waits for room end at the last size" {
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var shown: Shown = undefined;
    try shown.init();
    defer shown.deinit();
    const first = shown.window.pixelSize();

    shown.swapchains.store(1, .release);
    try shown.renderer.resize(.{ first[0] - 10, first[1] - 10 });
    try shown.renderer.resize(.{ first[0] - 20, first[1] - 30 });
    try shown.draw(.{ first[0] - 20, first[1] - 30 });
    const last: [2]u32 = .{ first[0] - 50, first[1] - 20 };
    try shown.renderer.resize(last);
    try expectTries(&shown.renderer, "after three resizes", 1);

    endWait(&shown.renderer);
    try shown.draw(last);
    try expectTries(&shown.renderer, "after a try with room", 0);
    try shown.expectShown("after a try with room", last);

    // And back to the first size, with room.
    try shown.renderer.resize(first);
    try shown.draw(first);
    try shown.expectShown("after a resize with room", first);
}

test "a surface out of date whose new swapchain the GPU has no room for leaves no error, and the next draw shows the window" {
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var shown: Shown = undefined;
    try shown.init();
    defer shown.deinit();
    const size = shown.window.pixelSize();

    shown.acquires.store(1, .release);
    shown.swapchains.store(1, .release);
    try shown.draw(size);
    // The worker met the refusal, and it does not stay as its error.
    try shown.renderer.waitIdle();
    try testing.expect(shown.renderer.takeMissedPresent());
    try testing.expect(shown.renderer.needsRedraw());

    try shown.renderer.redraw(shown.picture.at(size));
    try shown.pump();
    try expectTries(&shown.renderer, "after the draw that made the swapchain again", 0);
    try testing.expect(!shown.renderer.needsRedraw());
    try shown.expectShown("after the draw that made the swapchain again", size);
}

test "a surface out of date whose new swapchain the GPU has room for draws on" {
    var shown: Shown = undefined;
    try shown.init();
    defer shown.deinit();
    const size = shown.window.pixelSize();

    shown.acquires.store(1, .release);
    try shown.draw(size);
    try shown.renderer.waitIdle();
    try testing.expect(!shown.renderer.needsRedraw());
    try shown.expectShown("after the swapchain was made again", size);
}
