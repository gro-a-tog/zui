//! How a scroll that moves by itself goes from where it starts to where it
//! rests: the share of the way it has gone by a time since it started.
//!
//! A coast is how a flick slows, by GTK 4's curve, the decelerating phase
//! of `gtk/gtkkineticscrolling.c` with the friction of
//! `gtk/gtkscrolledwindow.c`: the speed decays by `e^(-friction * t)`, so
//! the content rests `speed / friction` from where the fingers lifted, and
//! has gone `1 - e^(-friction * t)` of that way by `t`. A glide is how a
//! scroll that a program asks for goes: an ease out over a time that grows
//! with the root of the distance.
//!
//! Both have a closed form, so the place at any time comes from the start
//! in one evaluation and nothing steps from frame to frame. A frame that
//! arrives late lands where the scroll is by then, and the scroll rests at
//! the same place whatever the frames were.
//!
//! `.audit/probes/kinetic-scroll/README.md` says why GTK's curve and where
//! this departs from it.
//!
//! Modelled on `std.Io.Duration` in std/Io.zig: a plain value that takes
//! and gives time as values and reads no clock, as `motion/Spring.zig` is.

const std = @import("std");
const Duration = std.Io.Duration;
const Curve = @This();

kind: Kind,
/// How long the scroll takes to rest.
duration: Duration,

pub const Kind = enum {
    /// A flick that slows.
    coast,
    /// A scroll that a program asked for.
    glide,
};

/// How fast a coast loses its speed, as a share of it a second: GTK 4's
/// `DECELERATION_FRICTION`.
pub const friction: f32 = 4;

/// How far from its resting place, in logical pixels, a coast counts as
/// there. It ends at the time its curve has this much left.
pub const rest: f32 = 0.5;

/// The slowest flick that coasts, in logical pixels a second.
pub const min_speed: f32 = 50;

/// The shortest and the longest glide, and the distance, in logical
/// pixels, that the shortest one covers. A glide of four times that
/// distance takes twice as long.
pub const min_glide: Duration = .fromMilliseconds(150);
pub const max_glide: Duration = .fromMilliseconds(600);
pub const short_glide: f32 = 100;

/// How far a flick at `speed` logical pixels a second coasts before it
/// rests, with the sign of the speed.
pub fn reach(speed: f32) f32 {
    return speed / friction;
}

/// The coast of a flick that rests `distance` logical pixels away, on the
/// axis it goes farther along.
pub fn coast(distance: f32) Curve {
    const far = @abs(distance);
    if (far <= rest) return .{ .kind = .coast, .duration = .zero };
    return .{ .kind = .coast, .duration = fromSeconds(@log(far / rest) / friction) };
}

/// The glide of a scroll to a place `distance` logical pixels away, on the
/// axis it goes farther along.
pub fn glide(distance: f32) Curve {
    const least: f32 = @floatFromInt(min_glide.nanoseconds);
    const most: f32 = @floatFromInt(max_glide.nanoseconds);
    const wanted = least * @sqrt(@abs(distance) / short_glide);
    return .{ .kind = .glide, .duration = .fromNanoseconds(@intFromFloat(std.math.clamp(wanted, least, most))) };
}

/// The share of its way the scroll has gone `elapsed` after it started:
/// zero at the start, one from `duration` on, and never less than before.
pub fn progress(curve: Curve, elapsed: Duration) f32 {
    if (elapsed.nanoseconds >= curve.duration.nanoseconds) return 1;
    if (elapsed.nanoseconds <= 0) return 0;
    const seconds = toSeconds(elapsed);
    return switch (curve.kind) {
        .coast => -std.math.expm1(-friction * seconds),
        .glide => {
            const left = 1 - (seconds / toSeconds(curve.duration));
            return 1 - (left * left * left);
        },
    };
}

fn toSeconds(duration: Duration) f32 {
    return @as(f32, @floatFromInt(duration.nanoseconds)) / std.time.ns_per_s;
}

fn fromSeconds(seconds: f32) Duration {
    return .fromNanoseconds(@intFromFloat(seconds * std.time.ns_per_s));
}

const testing = std.testing;

test "a flick rests a quarter of its speed away, as GTK 4's friction of four has it" {
    try testing.expectEqual(500, reach(2000));
    try testing.expectEqual(-250, reach(-1000));
    try testing.expectEqual(0, reach(0));
}

test "a coast has gone 1 - e^(-4t) of its way by t, and all of it once half a pixel is left" {
    const curve = coast(500);
    // ln(500 / 0.5) / 4 seconds.
    try testing.expectApproxEqAbs(1.7269, toSeconds(curve.duration), 0.0001);
    try testing.expectEqual(0, curve.progress(.zero));
    try testing.expectApproxEqAbs(0.32968, curve.progress(.fromMilliseconds(100)), 0.00001);
    try testing.expectApproxEqAbs(0.86466, curve.progress(.fromMilliseconds(500)), 0.00001);
    try testing.expectApproxEqAbs(0.98168, curve.progress(.fromMilliseconds(1000)), 0.00001);
    // Half a pixel of 500 is left just before the end.
    try testing.expect(500 * (1 - curve.progress(.fromMilliseconds(1726))) < 0.51);
    try testing.expectEqual(1, curve.progress(curve.duration));
    try testing.expectEqual(1, curve.progress(.fromMilliseconds(5000)));
}

test "a coast of half a pixel or less is over at once" {
    try testing.expectEqual(Duration.zero, coast(0.5).duration);
    try testing.expectEqual(1, coast(0.25).progress(.zero));
    try testing.expectEqual(1, coast(0).progress(.zero));
}

test "a glide eases out over a time that grows with the root of its distance" {
    try testing.expectEqual(min_glide, glide(10).duration);
    try testing.expectEqual(min_glide, glide(-100).duration);
    try testing.expectEqual(Duration.fromMilliseconds(300), glide(400).duration);
    try testing.expectEqual(max_glide, glide(100_000).duration);
    const curve = glide(400);
    try testing.expectEqual(0, curve.progress(.zero));
    // Half the time is seven eighths of the way.
    try testing.expectApproxEqAbs(0.875, curve.progress(.fromMilliseconds(150)), 0.00001);
    try testing.expectEqual(1, curve.progress(.fromMilliseconds(300)));
}

test "the share of the way never falls as time passes" {
    for ([_]Curve{ coast(900), glide(900) }) |curve| {
        var before: f32 = 0;
        var at: i64 = 0;
        while (at < 2500) : (at += 7) {
            const now = curve.progress(.fromMilliseconds(at));
            try testing.expect(now >= before and now <= 1);
            before = now;
        }
        try testing.expectEqual(1, before);
    }
}
