//! Tests that open windows.
//!
//! They run against the display that `ZUI_TEST_WAYLAND_DISPLAY` names and
//! are skipped without it, so that a plain `zig build test-wayland` never
//! opens a window on the desktop it runs in. The `verify-zui` skill starts
//! a compositor of its own for them.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;

const zui = @import("zui");
const input = zui.input;

const FakeCompositor = @import("FakeCompositor.zig");
const Platform = @import("Platform.zig");
const Window = Platform.Window;

pub fn connect() !Platform {
    const display = testing.environ.getPosix("ZUI_TEST_WAYLAND_DISPLAY") orelse return error.SkipZigTest;
    return .init(testing.allocator, testing.io, .{ .app_id = "dev.zui.test", .display = display });
}

pub fn milliseconds(count: i64) Io.Timeout {
    return .{ .duration = .{ .raw = .fromMilliseconds(count), .clock = .awake } };
}

/// Waits for the next event of `window` with the tag `tag` and returns its
/// payload. Drops the events before it, and fails when five seconds pass
/// without it.
pub fn expectEvent(
    platform: *Platform,
    window: *const Window,
    comptime tag: std.meta.Tag(input.Event),
) !@FieldType(input.Event, @tagName(tag)) {
    const deadline = milliseconds(5000).toDeadline(testing.io);
    // One at a time, so that what follows the event stays queued.
    var envelopes: [1]input.Envelope = undefined;
    while (try platform.wait(deadline, &envelopes) != 0) {
        const envelope = envelopes[0];
        if (envelope.window == window.id() and envelope.event == tag) return @field(envelope.event, @tagName(tag));
    }
    return error.TestExpectedEvent;
}

/// Fails if `window` gets an event with the tag `tag` in the next tenth of
/// a second.
pub fn expectNoEvent(platform: *Platform, window: *const Window, comptime tag: std.meta.Tag(input.Event)) !void {
    const deadline = milliseconds(100).toDeadline(testing.io);
    var envelopes: [1]input.Envelope = undefined;
    while (try platform.wait(deadline, &envelopes) != 0) {
        const envelope = envelopes[0];
        if (envelope.window == window.id() and envelope.event == tag) return error.TestUnexpectedEvent;
    }
}

/// Shows `window` in a flat color and waits until the seat's keyboard is on
/// it, as a window must be before the compositor lets it set a selection.
/// Skips the test when the seat has no keyboard.
pub fn showFocused(platform: *Platform, window: *Window) !void {
    _ = try expectEvent(platform, window, .resize);
    try window.fill(.rgb(0x445566));
    window.requestFrame();
    const seat = &platform.connection.seat;
    const deadline = milliseconds(5000).toDeadline(testing.io);
    var envelopes: [8]input.Envelope = undefined;
    while (seat.keyboard_focus != window) {
        if (seat.proxy == null) return error.SkipZigTest;
        if (try platform.wait(deadline, &envelopes) == 0) return error.TestExpectedKeyboard;
    }
}

/// Waits until the compositor has handled every request sent so far, and
/// the platform has heard what it answered.
pub fn roundtrip(platform: *Platform) !void {
    if (platform.connection.display.roundtrip() != .SUCCESS) return error.ConnectionLost;
}

/// A platform connected to a fake compositor that serves it from a task of
/// its own, for a test of what a window asks of a compositor.
pub const Session = struct {
    tmp: testing.TmpDir,
    fake: FakeCompositor,
    serving: Io.Future(FakeCompositor.ServeError!void),
    platform: Platform,
    /// The path of the fake's socket, which `testing.allocator` owns.
    display: []u8,

    /// Serves a fake compositor that offers `offers`, and connects the
    /// platform to it.
    pub fn start(session: *Session, offers: FakeCompositor.Offers) !void {
        try session.serve(offers);
        session.platform = Platform.init(testing.allocator, testing.io, .{ .app_id = "dev.zui.test", .display = session.display }) catch |err| {
            session.cancel();
            return err;
        };
    }

    /// Serves a fake compositor that offers `offers` at `display`, for a
    /// platform that the test connects itself, as an app does. `end` or
    /// `cancel` ends it.
    pub fn serve(session: *Session, offers: FakeCompositor.Offers) !void {
        const io = testing.io;
        session.tmp = testing.tmpDir(.{});
        errdefer session.tmp.cleanup();
        var buffer: [Io.Dir.max_path_bytes]u8 = undefined;
        const dir = buffer[0..try session.tmp.dir.realPath(io, &buffer)];
        session.display = try std.Io.Dir.path.join(testing.allocator, &.{ dir, "wayland" });
        errdefer testing.allocator.free(session.display);
        session.fake = try .listen(testing.allocator, io, session.display, offers);
        errdefer session.fake.deinit();
        session.serving = try io.concurrent(FakeCompositor.serve, .{&session.fake});
    }

    /// Disconnects, which ends the fake's task, and returns its error.
    pub fn stop(session: *Session) !void {
        session.platform.deinit();
        return session.end();
    }

    /// Waits for the fake's task, which ends when its client disconnects,
    /// frees the fake, and returns the task's error.
    pub fn end(session: *Session) !void {
        defer session.free();
        return session.serving.await(testing.io);
    }

    /// Ends a fake that no client reached.
    pub fn cancel(session: *Session) void {
        _ = session.serving.cancel(testing.io) catch {};
        session.free();
    }

    fn free(session: *Session) void {
        session.fake.deinit();
        testing.allocator.free(session.display);
        session.tmp.cleanup();
    }

    /// The lines the fake logged, after a round trip that sees every
    /// request sent so far handled. `testing.allocator` owns them.
    pub fn logged(session: *Session) ![]u8 {
        try roundtrip(&session.platform);
        return session.fake.logged(testing.allocator);
    }
};

/// Fails unless each of `lines` is a line of `log`, in this order.
pub fn expectInOrder(log: []const u8, lines: []const []const u8) !void {
    var rest = log;
    for (lines) |line| {
        var it = std.mem.splitScalar(u8, rest, '\n');
        while (it.next()) |each| {
            if (std.mem.eql(u8, each, line)) break;
        } else {
            std.debug.print("no line \"{s}\" in order in:\n{s}", .{ line, log });
            return error.TestExpectedLine;
        }
        rest = it.rest();
    }
}

/// How many lines of `log` start with `prefix`.
pub fn countLines(log: []const u8, prefix: []const u8) usize {
    var count: usize = 0;
    var it = std.mem.splitScalar(u8, log, '\n');
    while (it.next()) |each| count += @intFromBool(std.mem.startsWith(u8, each, prefix));
    return count;
}

/// Fails if a line of `log` starts with `prefix`.
pub fn expectNoLine(log: []const u8, prefix: []const u8) !void {
    var it = std.mem.splitScalar(u8, log, '\n');
    while (it.next()) |each| {
        if (std.mem.startsWith(u8, each, prefix)) {
            std.debug.print("a line \"{s}\" in:\n{s}", .{ each, log });
            return error.TestUnexpectedLine;
        }
    }
}

/// Text of `len` bytes that repeats the alphabet, a newline every 64 bytes.
/// The caller frees it.
pub fn longText(len: usize) ![]u8 {
    const text = try testing.allocator.alloc(u8, len);
    for (text, 0..) |*byte, i| byte.* = if (i % 64 == 63) '\n' else 'a' + @as(u8, @intCast(i % 26));
    return text;
}

/// Drops the events of the next tenth of a second.
pub fn drain(platform: *Platform) !void {
    const deadline = milliseconds(100).toDeadline(testing.io);
    var envelopes: [8]input.Envelope = undefined;
    while (try platform.wait(deadline, &envelopes) != 0) {}
}

test "no compositor at the name given" {
    try testing.expectError(error.NoDisplay, Platform.init(testing.allocator, testing.io, .{
        .display = "/nonexistent/zui-test-display",
    }));
}

test "a window gets its size and scale from the compositor" {
    var platform = try connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "size", .size = .{ .w = 320, .h = 240 } });
    defer platform.closeWindow(window);
    try testing.expectEqual(zui.geometry.Size{ .w = 320, .h = 240 }, window.size());

    const resize = try expectEvent(&platform, window, .resize);
    try testing.expect(resize.size.w >= 1);
    try testing.expect(resize.size.h >= 1);
    try testing.expect(resize.scale >= 1);
    try testing.expectEqual(resize.size, window.size());
    try testing.expectEqual(resize.scale, window.scale());
    try testing.expectEqual(.wayland, std.meta.activeTag(window.surface()));
}

test "windows have ids of their own" {
    var platform = try connect();
    defer platform.deinit();
    const first = try platform.openWindow(.{});
    defer platform.closeWindow(first);
    const second = try platform.openWindow(.{});
    defer platform.closeWindow(second);

    try testing.expect(first.id() != second.id());
    _ = try expectEvent(&platform, first, .resize);
    _ = try expectEvent(&platform, second, .resize);
}

test "a frame follows each request, once" {
    var platform = try connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "frame" });
    defer platform.closeWindow(window);

    _ = try expectEvent(&platform, window, .resize);
    try window.fill(.rgb(0x336699));
    window.requestFrame();
    try expectEvent(&platform, window, .frame_ready);

    window.requestFrame();
    window.requestFrame();
    try expectEvent(&platform, window, .frame_ready);
    try expectNoEvent(&platform, window, .frame_ready);
}

test "a window with a whole-number scale" {
    var platform = try connect();
    defer platform.deinit();
    // Without the fractional-scale global a window takes the integer scale
    // that its surface prefers.
    if (platform.connection.fractional_scale_manager) |manager| {
        manager.destroy();
        platform.connection.fractional_scale_manager = null;
    }
    const window = try platform.openWindow(.{ .title = "integer scale" });
    defer platform.closeWindow(window);
    try testing.expectEqual(null, window.fractional_scale);

    const resize = try expectEvent(&platform, window, .resize);
    try testing.expectEqual(@round(resize.scale), resize.scale);
    try window.fill(.rgb(0x996633));
    window.requestFrame();
    try expectEvent(&platform, window, .frame_ready);
}

test "a window with no viewport" {
    var platform = try connect();
    defer platform.deinit();
    if (platform.connection.viewporter) |viewporter| {
        viewporter.destroy();
        platform.connection.viewporter = null;
    }
    const window = try platform.openWindow(.{ .title = "buffer scale" });
    defer platform.closeWindow(window);
    try testing.expectEqual(null, window.viewport);
    try testing.expectEqual(null, window.fractional_scale);

    const resize = try expectEvent(&platform, window, .resize);
    try testing.expectEqual(@round(resize.scale), resize.scale);
    try window.fill(.rgb(0x669933));
    window.requestFrame();
    try expectEvent(&platform, window, .frame_ready);
}

test "wait returns nothing when its timeout passes" {
    var platform = try connect();
    defer platform.deinit();

    var envelopes: [4]input.Envelope = undefined;
    const start = Io.Clock.awake.now(testing.io);
    try testing.expectEqual(0, try platform.wait(milliseconds(50), &envelopes));
    const elapsed = start.untilNow(testing.io, .awake).toMilliseconds();
    try testing.expect(elapsed >= 50);
    try testing.expect(elapsed < 2000);
}

fn wakeSoon(window: *Window) void {
    milliseconds(20).sleep(testing.io) catch {};
    window.wake();
}

test "a wake from another thread ends a wait" {
    var platform = try connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "wake" });
    defer platform.closeWindow(window);
    _ = try expectEvent(&platform, window, .resize);

    const thread = try std.Thread.spawn(.{}, wakeSoon, .{window});
    defer thread.join();
    var envelopes: [4]input.Envelope = undefined;
    const start = Io.Clock.awake.now(testing.io);
    // A wait that returns no event before its timeout was woken.
    while (try platform.wait(milliseconds(5000), &envelopes) != 0) {}
    try testing.expect(start.untilNow(testing.io, .awake).toMilliseconds() < 2000);
}

test "a wake before a wait is kept" {
    var platform = try connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "early wake" });
    defer platform.closeWindow(window);
    _ = try expectEvent(&platform, window, .resize);
    // The configure that brought the size reports the focus too.
    _ = try expectEvent(&platform, window, .focus);

    window.wake();
    var envelopes: [4]input.Envelope = undefined;
    const start = Io.Clock.awake.now(testing.io);
    while (try platform.wait(milliseconds(5000), &envelopes) != 0) {}
    try testing.expect(start.untilNow(testing.io, .awake).toMilliseconds() < 2000);
}

test "a closed window gets no more events" {
    var platform = try connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "closed" });

    // With no room to hand anything out, the resize stays queued.
    try testing.expectEqual(0, try platform.wait(milliseconds(5000), &.{}));
    try testing.expect(platform.connection.events.len != 0);

    platform.closeWindow(window);
    var envelopes: [4]input.Envelope = undefined;
    try testing.expectEqual(0, try platform.wait(milliseconds(100), &envelopes));
}

test "events that do not fit stay for the next wait" {
    var platform = try connect();
    defer platform.deinit();
    const first = try platform.openWindow(.{});
    defer platform.closeWindow(first);
    const second = try platform.openWindow(.{});
    defer platform.closeWindow(second);

    // Both windows are configured, each with a state, a resize and a
    // focus, by the time any event is handed out.
    var envelopes: [1]input.Envelope = undefined;
    while (platform.connection.events.len < 6) {
        try testing.expectEqual(0, try platform.wait(milliseconds(5000), &.{}));
    }
    for ([_]*const Window{ first, first, first, second, second, second }) |window| {
        try testing.expectEqual(1, try platform.wait(milliseconds(5000), &envelopes));
        try testing.expectEqual(window.id(), envelopes[0].window);
    }
}

fn wakePlatformSoon(platform: *Platform) void {
    milliseconds(20).sleep(testing.io) catch {};
    platform.wake();
}

test "a wake of the platform from another thread ends a wait with no window open" {
    var platform = try connect();
    defer platform.deinit();

    const thread = try std.Thread.spawn(.{}, wakePlatformSoon, .{&platform});
    defer thread.join();
    var envelopes: [4]input.Envelope = undefined;
    const start = Io.Clock.awake.now(testing.io);
    // A wait that returns no event before its timeout was woken.
    while (try platform.wait(milliseconds(5000), &envelopes) != 0) {}
    try testing.expect(start.untilNow(testing.io, .awake).toMilliseconds() < 2000);
}
