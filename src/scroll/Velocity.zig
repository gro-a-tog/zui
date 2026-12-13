//! How fast fingers scrolled when they lifted: the scroll events of the
//! last moments of a scroll, and the speed they make.
//!
//! The speed is the distance scrolled after the first event of the last
//! 150 ms, over the time from that event to the last, which is how GTK 4
//! reads a flick in `gtk/gtkeventcontrollerscroll.c`
//! (`SCROLL_CAPTURE_THRESHOLD_MS`), less the first event's own distance:
//! the fingers went that way before the first event's time. Fingers that
//! rested before they lifted flicked nothing.
//!
//! Times are milliseconds on a clock that wraps, as `wl_pointer.axis`
//! gives them, so every comparison is of a difference.
//!
//! A ring of a fixed size in the value itself, as `std.Deque` in
//! std/deque.zig is a ring over a buffer it was handed with `initBuffer`:
//! it allocates nothing, and the oldest event gives way to a new one.

const std = @import("std");
const geometry = @import("../geometry.zig");
const Point = geometry.Point;
const Velocity = @This();

samples: [capacity]Sample = undefined,
/// Where the oldest event is in `samples`, and how many it holds.
head: u8 = 0,
len: u8 = 0,

pub const capacity = 32;

/// The events older than this before the last one say nothing of the
/// speed at the lift, in milliseconds.
pub const window: u32 = 150;

/// Fingers that lift this long after their last move rested first, in
/// milliseconds.
pub const pause: u32 = 100;

const Sample = struct {
    time: u32,
    delta: Point,
};

/// Takes in a scroll by `delta` logical pixels at `time`.
pub fn push(history: *Velocity, time: u32, delta: Point) void {
    history.dropBefore(time);
    if (history.len == capacity) {
        history.head = (history.head + 1) % capacity;
        history.len -= 1;
    }
    history.samples[(history.head + history.len) % capacity] = .{ .time = time, .delta = delta };
    history.len += 1;
}

/// Forgets the scroll, as when another device scrolls.
pub fn clear(history: *Velocity) void {
    history.len = 0;
}

/// The speed of the scroll whose fingers lifted at `time`, in logical
/// pixels a second along each axis, and forgets the scroll. Zero when the
/// fingers rested first, and when fewer than two events tell.
pub fn finish(history: *Velocity, time: u32) Point {
    defer history.clear();
    if (history.len < 2) return .{};
    const last = history.at(history.len - 1);
    if (time -% last.time > pause) return .{};
    history.dropBefore(last.time);
    if (history.len < 2) return .{};
    const first = history.at(0);
    const elapsed = last.time -% first.time;
    if (elapsed == 0) return .{};
    var distance: Point = .{};
    for (1..history.len) |i| {
        const sample = history.at(@intCast(i));
        distance.x += sample.delta.x;
        distance.y += sample.delta.y;
    }
    const seconds = @as(f32, @floatFromInt(elapsed)) / std.time.ms_per_s;
    return .{ .x = distance.x / seconds, .y = distance.y / seconds };
}

fn at(history: *const Velocity, index: u8) Sample {
    return history.samples[(history.head + index) % capacity];
}

/// Forgets the events more than `window` before `time`.
fn dropBefore(history: *Velocity, time: u32) void {
    while (history.len != 0 and time -% history.at(0).time > window) {
        history.head = (history.head + 1) % capacity;
        history.len -= 1;
    }
}

const testing = std.testing;

test "the speed is the distance after the first event over the time since it" {
    var history: Velocity = .{};
    // Fingers that move 20 pixels each 10 ms scroll at 2000 a second.
    for (0..6) |i| history.push(@intCast(1000 + (i * 10)), .{ .y = 20 });
    const speed = history.finish(1055);
    try testing.expectApproxEqAbs(2000, speed.y, 0.01);
    try testing.expectEqual(0, speed.x);
    // The scroll is forgotten.
    try testing.expectEqual(Point{}, history.finish(1056));
}

test "only the last 150 ms tell the speed" {
    var history: Velocity = .{};
    // A fast start, then 200 ms later a slow end.
    history.push(1000, .{ .y = 500 });
    history.push(1010, .{ .y = 500 });
    history.push(1210, .{ .y = 2 });
    history.push(1220, .{ .y = 2 });
    history.push(1230, .{ .y = 2 });
    try testing.expectApproxEqAbs(200, history.finish(1232).y, 0.01);
}

test "fingers that rested before they lifted flicked nothing, and neither did one event" {
    var history: Velocity = .{};
    for (0..6) |i| history.push(@intCast(1000 + (i * 10)), .{ .x = -8 });
    try testing.expectEqual(Point{}, history.finish(1050 + pause + 1));
    history.push(2000, .{ .y = 30 });
    try testing.expectEqual(Point{}, history.finish(2001));
    // Events of one time tell no speed.
    history.push(3000, .{ .y = 30 });
    history.push(3000, .{ .y = 30 });
    try testing.expectEqual(Point{}, history.finish(3001));
}

test "the clock may wrap, and more events than the ring holds keep the newest" {
    var history: Velocity = .{};
    const start: u32 = std.math.maxInt(u32) - 25;
    for (0..6) |i| history.push(start +% @as(u32, @intCast(i * 10)), .{ .y = -10 });
    try testing.expectApproxEqAbs(-1000, history.finish(start +% 52).y, 0.01);
    for (0..100) |i| history.push(@intCast(5000 + i), .{ .x = 1 });
    try testing.expectApproxEqAbs(1000, history.finish(5100).x, 0.01);
}
