//! Where a video is in its file, on the clock of the window that shows it.
//!
//! The clock holds a place in the file and, while it runs, the time on the
//! window's clock at which the video was at that place. The place at any
//! later time follows from the two and the rate, so a running clock is
//! never ticked: a frame asks it where the video is, and a player with no
//! frame to draw costs nothing. A paused clock holds its place and no time.
//!
//! A file whose sound an output plays puts the clock where the sound is,
//! with `follow`, so that the picture follows the sound and not the other
//! way about: an ear hears a sound that stretches or skips, and an eye
//! does not see a picture that shows a few milliseconds early or late.
//!
//! Its shape, a small struct of values with no allocation, follows
//! `std.Io.Timestamp` and `std.Io.Duration` (std/Io.zig), whose arithmetic
//! it is written in.

const std = @import("std");
const Io = std.Io;
const Clock = @This();

/// The place in the file at `since`, or where the clock stands while it
/// does not run.
place: Io.Duration = .zero,
/// When the video was at `place`, on the window's clock, or null while the
/// clock does not run.
since: ?Io.Timestamp = null,
/// How many seconds of the file pass in one second of the window's clock.
rate: f32 = 1,

/// Whether the clock runs.
pub fn isRunning(clock: Clock) bool {
    return clock.since != null;
}

/// Where the video is at `now`.
pub fn placeAt(clock: Clock, now: Io.Timestamp) Io.Duration {
    const since = clock.since orelse return clock.place;
    return .fromNanoseconds(clock.place.nanoseconds + scaled(since.durationTo(now).nanoseconds, clock.rate));
}

/// When the video reaches `place`, on the window's clock, or null when it
/// never does: the clock does not run, or its rate is zero. A place the
/// video is past gives a time that is past.
pub fn timeOf(clock: Clock, place: Io.Duration) ?Io.Timestamp {
    const since = clock.since orelse return null;
    if (!(clock.rate > 0)) return null;
    const ahead = place.nanoseconds - clock.place.nanoseconds;
    // Rounded up, so that at the time returned the video is at `place` or
    // past it, and never a nanosecond short of it.
    const wait: f64 = @ceil(@as(f64, @floatFromInt(ahead)) / clock.rate);
    return since.addDuration(.fromNanoseconds(@intFromFloat(wait)));
}

/// Starts the clock at `now` from where it stands. A clock that runs keeps
/// running as it was.
pub fn start(clock: *Clock, now: Io.Timestamp) void {
    if (clock.since == null) clock.since = now;
}

/// Stops the clock at `now`, where the video then is.
pub fn stop(clock: *Clock, now: Io.Timestamp) void {
    clock.place = clock.placeAt(now);
    clock.since = null;
}

/// Puts the video at `place` at `now`. A clock that runs goes on from
/// there.
pub fn set(clock: *Clock, place: Io.Duration, now: Io.Timestamp) void {
    clock.place = place;
    if (clock.since != null) clock.since = now;
}

/// Changes the rate at `now`, so that the video goes on from where it is
/// then at the new rate.
pub fn setRate(clock: *Clock, rate: f32, now: Io.Timestamp) void {
    clock.set(clock.placeAt(now), now);
    clock.rate = rate;
}

/// Puts a running clock where the file's sound is at `now`, when its
/// output said that the sound of `place` reached the speaker at `heard`.
/// A clock that does not run stays.
pub fn follow(clock: *Clock, place: Io.Duration, heard: Io.Timestamp, now: Io.Timestamp) void {
    if (clock.since == null) return;
    clock.place = .fromNanoseconds(place.nanoseconds + scaled(heard.durationTo(now).nanoseconds, clock.rate));
    clock.since = now;
}

/// Puts a running clock where the file's sound is at `now` and has it run
/// at `rate` from there, when its output said that the sound of `place`
/// reached the speaker at `heard` and plays at `rate` from then on. A
/// clock that does not run takes the rate and stays.
pub fn turn(clock: *Clock, place: Io.Duration, heard: Io.Timestamp, rate: f32, now: Io.Timestamp) void {
    clock.rate = rate;
    clock.follow(place, heard, now);
}

/// `nanoseconds` times `rate`, to the nanosecond for the rate of one.
fn scaled(nanoseconds: i96, rate: f32) i96 {
    if (rate == 1) return nanoseconds;
    // To 64 bits and back: a span of the window's clock fits, and the
    // compiler's own backend has no float of 96 bits.
    const span: i64 = @intCast(nanoseconds);
    return @intFromFloat(@round(@as(f64, @floatFromInt(span)) * rate));
}

const testing = std.testing;

fn at(milliseconds: i64) Io.Timestamp {
    return .fromNanoseconds(milliseconds * std.time.ns_per_ms);
}

test "a clock that runs is where its start and its rate put it" {
    var clock: Clock = .{};
    try testing.expectEqual(Io.Duration.zero, clock.placeAt(at(500)));
    try testing.expectEqual(null, clock.timeOf(.fromMilliseconds(40)));

    clock.start(at(1000));
    try testing.expect(clock.isRunning());
    try testing.expectEqual(Io.Duration.fromMilliseconds(250), clock.placeAt(at(1250)));
    try testing.expectEqual(at(1040), clock.timeOf(.fromMilliseconds(40)).?);

    // Stopped, it holds its place however late it is asked.
    clock.stop(at(1300));
    try testing.expectEqual(Io.Duration.fromMilliseconds(300), clock.placeAt(at(9000)));
    // And goes on from it.
    clock.start(at(9000));
    try testing.expectEqual(Io.Duration.fromMilliseconds(400), clock.placeAt(at(9100)));
}

test "a rate plays the file faster or slower from where it is" {
    var clock: Clock = .{};
    clock.start(at(0));
    clock.setRate(2, at(100));
    try testing.expectEqual(Io.Duration.fromMilliseconds(300), clock.placeAt(at(200)));
    try testing.expectEqual(at(150), clock.timeOf(.fromMilliseconds(200)).?);
    clock.setRate(0.5, at(200));
    try testing.expectEqual(Io.Duration.fromMilliseconds(350), clock.placeAt(at(300)));
    clock.setRate(0, at(300));
    try testing.expectEqual(null, clock.timeOf(.fromMilliseconds(400)));
}

test "a seek puts a running clock and a stopped one at the place sought" {
    var clock: Clock = .{};
    clock.set(.fromSeconds(3), at(50));
    try testing.expect(!clock.isRunning());
    try testing.expectEqual(Io.Duration.fromSeconds(3), clock.placeAt(at(800)));
    clock.start(at(800));
    clock.set(.fromSeconds(1), at(900));
    try testing.expectEqual(Io.Duration.fromMilliseconds(1100), clock.placeAt(at(1000)));
}

test "a clock follows the sound to where its output heard it" {
    var clock: Clock = .{};
    clock.start(at(0));
    // The speaker played the sound of 30 ms at 35 ms, so the output runs
    // behind the window's clock.
    clock.follow(.fromMilliseconds(30), at(35), at(40));
    try testing.expectEqual(Io.Duration.fromMilliseconds(35), clock.placeAt(at(40)));
    try testing.expectEqual(Io.Duration.fromMilliseconds(45), clock.placeAt(at(50)));
    clock.stop(at(50));
    clock.follow(.fromMilliseconds(90), at(80), at(80));
    try testing.expectEqual(Io.Duration.fromMilliseconds(45), clock.placeAt(at(80)));
}

test "a clock turns to the rate of the sound at the place the sound turned" {
    var clock: Clock = .{};
    clock.start(at(0));
    // The sound of 100 ms reached the speaker at 100 ms and plays twice
    // as fast from there. The clock hears of it 20 ms later.
    clock.turn(.fromMilliseconds(100), at(100), 2, at(120));
    try testing.expectEqual(Io.Duration.fromMilliseconds(140), clock.placeAt(at(120)));
    try testing.expectEqual(Io.Duration.fromMilliseconds(200), clock.placeAt(at(150)));
    clock.stop(at(150));
    clock.turn(.fromMilliseconds(900), at(160), 0.5, at(170));
    try testing.expectEqual(Io.Duration.fromMilliseconds(200), clock.placeAt(at(170)));
    try testing.expectEqual(0.5, clock.rate);
}
