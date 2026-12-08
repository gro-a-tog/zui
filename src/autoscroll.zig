//! Autoscroll: while a drag holds the pointer near or past the edge of a
//! scroll container around the element it drags, the container scrolls
//! toward that edge at each frame, the faster the farther the pointer is,
//! as GTK 4 scrolls a scrolled window under a drag that leaves it.
//!
//! Each axis goes to the innermost container around the dragged element
//! that can still move along it toward the pointer, as a wheel's scroll
//! goes. A step scrolls as a wheel does, through `Window.scrollTo`, so it
//! runs no body and lays out nothing, and the bars of the container show.
//! The dragged element hears where the pointer is at the drag's next move,
//! which a scroll does not make.
//!
//! The clock is the window's, which `Window.runTimers` sets and calls
//! `step` after, as the caret of `field` blinks on it. The window asks the
//! platform for frames while a drag is under way, so the first step comes
//! at the next frame.

const std = @import("std");
const Io = std.Io;
const geometry = @import("geometry.zig");
const hit = @import("hit.zig");
const Pointer = @import("Pointer.zig");
const Tape = @import("Tape.zig");
const Core = @import("Window.zig");
const Point = geometry.Point;

/// How far inside a container's edge, in logical pixels, a drag starts to
/// scroll it.
pub const zone: f32 = 24;

/// How fast a container scrolls for each logical pixel the pointer is into
/// its zone or past its edge, in logical pixels a second, and the fastest.
pub const gain: f32 = 20;
pub const max_speed: f32 = 2400;

/// The longest time one step scrolls for, in nanoseconds, so that a frame
/// that comes late after a stall does not throw the content far.
pub const max_step_ns: i64 = 100 * std.time.ns_per_ms;

/// What the window keeps of an autoscroll.
pub const State = struct {
    /// When the last step scrolled, on the window's clock, in nanoseconds,
    /// or null when none did.
    last: ?i64 = null,
};

/// How fast a container scrolls with the pointer `distance` logical pixels
/// into its zone or past its edge, in logical pixels a second.
pub fn speedAt(distance: f32) f32 {
    return @min(max_speed, @max(distance, 0) * gain);
}

/// Whether a drag is under way, which may scroll at the next frame.
pub fn isPending(core: *const Core) bool {
    const held = core.pointer.held orelse return false;
    return held.dragged != null;
}

/// Scrolls each container whose edge the drag holds the pointer near or
/// past, by its speed for the time since the step before. The first step of
/// a drag that reaches a zone scrolls nothing and starts the clock.
pub fn step(core: *Core) void {
    const state = &core.autoscrolling;
    const held = core.pointer.held orelse {
        state.last = null;
        return;
    };
    const at = held.dragged orelse {
        state.last = null;
        return;
    };
    const now: i64 = @intCast(core.now.nanoseconds);
    const elapsed: f32 = if (state.last) |last|
        @as(f32, @floatFromInt(std.math.clamp(now - last, 0, max_step_ns))) / std.time.ns_per_s
    else
        0;
    var is_scrolling = false;
    var has_x = false;
    var has_y = false;
    const target = Pointer.locate(core, held.over.ref) orelse {
        state.last = null;
        return;
    };
    var ancestors: hit.Ancestors = .init(core, target);
    while (ancestors.next()) |each| {
        const tape = &core.views.items(.tape)[each.view];
        const found = tape.targets.items[each.target];
        if (!found.flags.scrolls) continue;
        const clip = tape.clipOf(found.node) orelse continue;
        const entry = tape.clips.items[clip];
        const inside = hit.pointInElement(core, each.view, found.node, at) orelse continue;
        const rect = tape.nodes.items(.rect)[found.node];
        var velocity = velocityOf(entry, .{ .x = inside.x - (entry.rect.x - rect.x), .y = inside.y - (entry.rect.y - rect.y) });
        if (has_x) velocity.x = 0;
        if (has_y) velocity.y = 0;
        if (velocity.x == 0 and velocity.y == 0) continue;
        has_x = has_x or velocity.x != 0;
        has_y = has_y or velocity.y != 0;
        is_scrolling = true;
        _ = core.scrollTo(each.view, clip, .{ .x = entry.offset.x + (velocity.x * elapsed), .y = entry.offset.y + (velocity.y * elapsed) });
    }
    state.last = if (is_scrolling) now else null;
}

/// How fast `clip` scrolls along each axis with the pointer at `at`, from
/// the top-left corner of its rectangle, in logical pixels a second: toward
/// the edge whose zone holds the pointer or that it is past, along an axis
/// the clip scrolls and can still move along that way.
fn velocityOf(clip: Tape.Clip, at: Point) Point {
    const limit = clip.limit();
    return .{
        .x = if (limit.x > 0) along(at.x, clip.rect.w, clip.offset.x, limit.x) else 0,
        .y = if (limit.y > 0) along(at.y, clip.rect.h, clip.offset.y, limit.y) else 0,
    };
}

/// The velocity along one axis of a container `length` long, moved by
/// `offset` of `limit`, with the pointer at `at` along it.
fn along(at: f32, length: f32, offset: f32, limit: f32) f32 {
    // A container shorter than both zones scrolls from its middle.
    const width = @min(zone, length / 2);
    if (at < width and offset > 0) return -speedAt(width - at);
    if (at > length - width and offset < limit) return speedAt(at - (length - width));
    return 0;
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const Ui = @import("Ui.zig");

test "the speed grows with how far the pointer is into the zone or past the edge, up to the fastest" {
    try testing.expectEqual(0, speedAt(0));
    try testing.expectEqual(160, speedAt(8));
    try testing.expectEqual(480, speedAt(24));
    try testing.expectEqual(1280, speedAt(64));
    try testing.expectEqual(max_speed, speedAt(1000));
}

/// Twenty rows of 30 that a drag can take, in a container 100 high at the
/// top of a window 120 wide, which scrolls them by 500 at most.
const Dragged = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *Dragged, ui: *Ui, props: Props) !void {
        props.runs.* += 1;
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const list = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .{ .fixed = 100 } });
        defer ui.close(list);
        for (0..20) |i| ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = .rgb(0x336699), .draggable = true }));
    }
};

test "a drag past the bottom edge scrolls the container faster the farther it goes, and runs no body and lays out nothing" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    var runs: u32 = 0;
    const driver = try harness.openWindow(Dragged, .{ .runs = &runs }, .{ .size = .{ .w = 120, .h = 200 } });
    const list: Harness.Target = .{ .id = .named("list") };
    const from: Point = .{ .x = 60, .y = 40 };
    try driver.act(&.{
        .{ .pointer_move = from },
        .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
    });
    // The pointer 8 into the zone, at the edge, and 40 past it, for a tenth
    // of a second each.
    var offset: f32 = 0;
    for ([_]f32{ 84, 100, 140 }, [_]f32{ 160, 480, 1280 }) |y, speed| {
        try driver.moveTo(.{ .x = 60, .y = y });
        const before = runs;
        // The first frame starts the clock, and the next scrolls.
        try harness.advance(.fromMilliseconds(16));
        try harness.advance(.fromMilliseconds(100));
        offset += speed / 10;
        try testing.expectApproxEqAbs(offset, (try driver.scrollOffset(list)).y, 0.01);
        const frame = driver.lastFrame();
        try testing.expectEqual(1, frame.frames);
        try testing.expectEqual(0, frame.stats.views_rendered);
        try testing.expectEqual(0, frame.stats.layouts);
        try testing.expectEqual(before, runs);
        try testing.expect(isPending(&driver.window.core));
        // The pointer leaves the zone for a frame, which stops the clock.
        try driver.moveTo(from);
        try harness.advance(.fromMilliseconds(16));
        try testing.expectEqual(null, driver.window.core.autoscrolling.last);
    }
    // Back near the top, it scrolls up.
    try driver.moveTo(.{ .x = 60, .y = 0 });
    try harness.advance(.fromMilliseconds(16));
    try harness.advance(.fromMilliseconds(100));
    try testing.expectApproxEqAbs(offset - 48, (try driver.scrollOffset(list)).y, 0.01);
    // A release ends it.
    try driver.release();
    try testing.expect(!isPending(&driver.window.core));
    try harness.advance(.fromMilliseconds(100));
    try testing.expectApproxEqAbs(offset - 48, (try driver.scrollOffset(list)).y, 0.01);
}
