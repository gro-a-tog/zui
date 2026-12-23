//! Time as the motion math takes it: a caller passes `std.Io.Timestamp`
//! and `std.Io.Duration` values, and the formulas work in seconds. The
//! conversions with a fraction, which `Duration` lacks, are here.

const std = @import("std");
const Duration = std.Io.Duration;

/// The length of `duration` in seconds.
pub fn toSeconds(duration: Duration) f32 {
    return @floatCast(nanosecondsOf(duration) / std.time.ns_per_s);
}

/// The duration nearest to `seconds`. A length that no `Duration` holds
/// becomes the longest one, and a NaN becomes zero.
pub fn fromSeconds(seconds: f32) Duration {
    return .fromNanoseconds(std.math.lossyCast(i96, @round(@as(f64, seconds) * std.time.ns_per_s)));
}

/// How much of `whole` has passed after `elapsed`, where 1 is all of it.
pub fn fraction(elapsed: Duration, whole: Duration) f32 {
    return @floatCast(nanosecondsOf(elapsed) / nanosecondsOf(whole));
}

/// The nanoseconds of `duration`. A count that 64 bits hold, which is 292
/// years, is converted from those, since converting the 96 bits of a
/// `Duration` calls a function that takes forty instructions.
fn nanosecondsOf(duration: Duration) f64 {
    const count = std.math.cast(i64, duration.nanoseconds) orelse return @floatFromInt(duration.nanoseconds);
    return @floatFromInt(count);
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
    // 64 bits hold neither of these.
    try std.testing.expectEqual(@as(f32, -0.5), fraction(.fromSeconds(-1 << 40), .fromSeconds(1 << 41)));
}
