//! Time as the motion math takes it. A caller passes `std.Io.Timestamp` and
//! `std.Io.Duration` values, and the formulas work in seconds.
//!
//! `std.Io.Duration` converts to and from whole units only, so the
//! conversions with a fraction are here, named as its own are.

const std = @import("std");
const Duration = std.Io.Duration;

/// The length of `duration` in seconds.
pub fn toSeconds(duration: Duration) f32 {
    return @floatCast(@as(f64, @floatFromInt(duration.nanoseconds)) / std.time.ns_per_s);
}

/// The duration nearest to `seconds`. A length that no `Duration` holds
/// becomes the longest one, and a NaN becomes zero.
pub fn fromSeconds(seconds: f32) Duration {
    return .fromNanoseconds(std.math.lossyCast(i96, @round(@as(f64, seconds) * std.time.ns_per_s)));
}

/// How much of `whole` has passed after `elapsed`, where 1 is all of it.
pub fn fraction(elapsed: Duration, whole: Duration) f32 {
    return @floatCast(@as(f64, @floatFromInt(elapsed.nanoseconds)) / @as(f64, @floatFromInt(whole.nanoseconds)));
}

test toSeconds {
    try std.testing.expectEqual(@as(f32, 0.25), toSeconds(.fromMilliseconds(250)));
    try std.testing.expectEqual(@as(f32, -2), toSeconds(.fromSeconds(-2)));
}

test fromSeconds {
    try std.testing.expectEqual(Duration.fromMilliseconds(250), fromSeconds(0.25));
    try std.testing.expectEqual(Duration.max, fromSeconds(std.math.inf(f32)));
    try std.testing.expectEqual(Duration.zero, fromSeconds(std.math.nan(f32)));
}

test fraction {
    try std.testing.expectEqual(@as(f32, 0.5), fraction(.fromMilliseconds(100), .fromMilliseconds(200)));
}
