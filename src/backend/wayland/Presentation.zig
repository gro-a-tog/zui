//! Presentation feedback of one window, `wp_presentation` of the
//! presentation-time protocol: when each frame the window committed
//! reached the screen, which the window reports as a `presented` event.
//!
//! The window asks for feedback with each request for a frame, which the
//! next commit of its surface carries, as it carries the frame callback
//! (`Window.askFrame`). The compositor answers each with `presented` and the
//! time the frame turned to light, or with `discarded` for a frame that
//! never showed, and either ends the feedback object.
//!
//! The time is on the clock the compositor named with `clock_id` when the
//! platform bound the global. A window reports it only when that clock is
//! the one `Io.Clock.awake` reads, `CLOCK_MONOTONIC` on Linux
//! (`clockToPosix` in std/Io/Threaded.zig), so that an app can set it
//! against its own readings, and reports a frame with no time otherwise.
//!
//! A window waits on at most `capacity` frames at once and asks no more
//! until one is answered, so that it allocates nothing of its own for
//! feedback. A frame paced by its frame callback waits on one or two.

const Presentation = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const posix = std.posix;

const protocols = @import("wayland_protocols");
const wp = protocols.client.wp;

const Connection = @import("Connection.zig");
const Window = @import("Window.zig");
const listen = @import("listen.zig").listen;

slots: [capacity]Slot = @splat(.{}),

/// How many frames a window waits on at once.
pub const capacity = 4;

/// A frame the window waits to hear of. The slot is the listener's
/// context, so it reaches its window and its feedback object both.
const Slot = struct {
    feedback: ?*wp.PresentationFeedback = null,
    window: *Window = undefined,
};

/// Binds the presentation global the registry offers, unless one is bound,
/// and listens for the clock it names.
pub fn bind(connection: *Connection, name: u32, version: u32) Allocator.Error!void {
    if (connection.presentation != null) return;
    const presentation = try connection.registry.bind(name, wp.Presentation, version);
    listen(presentation, connection, onPresentation);
    connection.presentation = presentation;
}

fn onPresentation(connection: *Connection, event: wp.Presentation.Event) void {
    switch (event) {
        .clock_id => |clock| connection.presentation_clock = clock.clk_id,
    }
}

/// Asks the compositor to say when the next commit of `window`'s surface
/// reaches the screen. Nothing happens where the compositor cannot say, or
/// while the window waits on `capacity` frames.
pub fn request(window: *Window) Allocator.Error!void {
    const presentation = window.connection.presentation orelse return;
    const slot = for (&window.presentation.slots) |*slot| {
        if (slot.feedback == null) break slot;
    } else return;
    const feedback = try presentation.feedback(window.wl_surface);
    slot.* = .{ .feedback = feedback, .window = window };
    listen(feedback, slot, onFeedback);
}

/// Lets go of the feedback the window still waits on. The compositor's
/// answers to it then go nowhere.
pub fn deinit(presentation: *Presentation) void {
    for (&presentation.slots) |*slot| {
        if (slot.feedback) |feedback| feedback.destroy();
    }
    presentation.* = undefined;
}

fn onFeedback(slot: *Slot, event: wp.PresentationFeedback.Event) void {
    const window = slot.window;
    const connection = window.connection;
    switch (event) {
        .sync_output => return,
        .presented => |presented| connection.push(window, .{ .presented = .{ .at = timestampOf(connection.presentation_clock, presented) } }),
        .discarded => connection.push(window, .{ .presented = .{ .at = null } }),
    }
    // Both answers end the object on the compositor's side.
    if (slot.feedback) |feedback| feedback.destroy();
    slot.feedback = null;
}

/// When a frame reached the screen, as `presented` says, on the awake
/// clock, or null when the compositor's clock is another or unknown.
pub fn timestampOf(clock: ?u32, presented: @FieldType(wp.PresentationFeedback.Event, "presented")) ?Io.Timestamp {
    const known = clock orelse return null;
    if (known != @backingInt(posix.CLOCK.MONOTONIC)) return null;
    const seconds = (@as(u64, presented.tv_sec_hi) << 32) | presented.tv_sec_lo;
    return .{ .nanoseconds = @as(i96, seconds) * std.time.ns_per_s + presented.tv_nsec };
}

const testing = std.testing;

test timestampOf {
    const presented: @FieldType(wp.PresentationFeedback.Event, "presented") = .{
        .tv_sec_hi = 1,
        .tv_sec_lo = 5,
        .tv_nsec = 250,
        .refresh = 16_666_666,
        .seq_hi = 0,
        .seq_lo = 0,
        .flags = .{},
    };
    const at = timestampOf(@backingInt(posix.CLOCK.MONOTONIC), presented).?;
    try testing.expectEqual(((@as(i96, 1) << 32) + 5) * std.time.ns_per_s + 250, at.nanoseconds);
    try testing.expectEqual(null, timestampOf(null, presented));
    try testing.expectEqual(null, timestampOf(@backingInt(posix.CLOCK.REALTIME), presented));
}

test "a window's frames reach the screen at a time on the awake clock" {
    const display_test = @import("test.zig");
    var platform = try display_test.connect();
    defer platform.deinit();
    if (platform.connection.presentation == null) return error.SkipZigTest;
    const window = try platform.openWindow(.{ .title = "presentation" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    const before: Io.Timestamp = .now(testing.io, .awake);
    try window.fill(.rgb(0x445566));
    window.requestFrame();
    const presented = try display_test.expectEvent(&platform, window, .presented);
    const after: Io.Timestamp = .now(testing.io, .awake);
    const at = presented.at orelse return error.TestExpectedTime;
    try testing.expect(at.nanoseconds >= before.nanoseconds);
    try testing.expect(at.nanoseconds <= after.nanoseconds);
}
