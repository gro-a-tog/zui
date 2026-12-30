//! The timing of CSS's transitions and animations, apart from the values
//! they move. `Transition` follows css-transitions-1 §3, so a change back
//! takes only the time the transition has run, and `sample` follows the
//! core animation model of Web Animations §4.8. Nothing here allocates or
//! reads a clock.

const std = @import("std");
const Duration = std.Io.Duration;
const Timestamp = std.Io.Timestamp;
const Easing = @import("easing.zig").Easing;
const time = @import("time.zig");
const transition = @import("transition.zig");
const Timing = transition.Timing;

/// The numbers of one value a transition or a keyframe moves: up to eight,
/// as a shadow has in its offset, blur, spread and color. A value that has
/// fewer leaves the rest at zero.
pub const Vector = @Vector(8, f32);

/// Whether two vectors hold the same numbers.
pub fn eql(a: Vector, b: Vector) bool {
    return @reduce(.And, a == b);
}

/// The value `fraction` of the way from `a` to `b`, which is `a` at 0 and
/// `b` at 1, as `interpolate.lerp` weighs both ends.
pub fn lerp(a: Vector, b: Vector, fraction: f32) Vector {
    const t: Vector = @splat(fraction);
    return a * (@as(Vector, @splat(1)) - t) + b * t;
}

/// How much of its change `timing` has made when `fraction` of its time has
/// passed: its easing's output, or how far a spring that starts at rest has
/// come. It is 0 before the start and 1 after the end.
pub fn progress(timing: Timing, fraction: f32) f32 {
    if (fraction < 0) return 0;
    if (fraction >= 1) return 1;
    switch (timing) {
        .eased => |eased| return eased.easing.at(fraction),
        .spring => {
            const unit: transition.Transition(f32) = .init(0, 1, .zero, timing);
            return unit.after(time.fromSeconds(fraction * time.toSeconds(unit.duration)));
        },
    }
}

/// How long `timing` takes: an eased timing's duration, or the time a
/// spring takes to settle from a change of one.
pub fn lengthOf(timing: Timing) Duration {
    return switch (timing) {
        .eased => |eased| eased.duration,
        .spring => (transition.Transition(f32).init(0, 1, .zero, timing)).duration,
    };
}

/// When a transition moves and how far its timing function has taken it,
/// as css-transitions-1 §3 keeps them apart from the values it moves: its
/// start time, its duration and its timing function, as a reversal
/// shortened them, and its reversing shortening factor. `Transition` moves
/// a vector by it, and `animation` moves a transform's functions and
/// matrices by it, so that every property starts and reverses alike.
pub const Run = struct {
    /// When it starts to move: the change, plus the delay as shortened.
    start: Timestamp,
    /// How long it moves, as shortened.
    duration: Duration,
    /// Its timing function, whose `spring()` runs over `duration`.
    timing: Timing,
    /// The reversing shortening factor, by which a reversed transition's
    /// duration, and a negative delay, are shortened.
    shortening: f32 = 1,

    /// The run of a transition that a change at `now` starts, or null when
    /// its combined duration, the duration less nothing plus the delay, is
    /// not positive, so that no transition starts and the value jumps.
    pub fn init(now: Timestamp, timing: Timing, delay: Duration) ?Run {
        const length = lengthOf(timing);
        if (@max(length.nanoseconds, 0) + delay.nanoseconds <= 0) return null;
        return .{ .start = now.addDuration(delay), .duration = length, .timing = timing };
    }

    /// The output of its timing function at `now`: 0 during its delay, and
    /// 1 once it ends.
    pub fn output(run: *const Run, now: Timestamp) f32 {
        const elapsed = run.start.durationTo(now);
        if (elapsed.nanoseconds < 0) return 0;
        if (elapsed.nanoseconds >= run.duration.nanoseconds) return 1;
        return progress(run.timing, time.fraction(elapsed, run.duration));
    }

    /// Whether the two have the same output at every time.
    fn isAlike(a: *const Run, b: *align(8) const Run) bool {
        return a.start.nanoseconds == b.start.nanoseconds and a.duration.nanoseconds == b.duration.nanoseconds and std.meta.eql(a.timing, b.timing);
    }

    /// Whether it has ended by `now`, after which its transition shows its
    /// end value and needs no frame.
    pub fn isDone(run: *const Run, now: Timestamp) bool {
        return run.start.durationTo(now).nanoseconds >= run.duration.nanoseconds;
    }

    /// Whether it moves at `now`: past its delay and before its end.
    pub fn isMoving(run: *const Run, now: Timestamp) bool {
        return run.start.durationTo(now).nanoseconds >= 0 and !run.isDone(now);
    }

    /// The run of a transition that reverses this one at `now`, with `timing`
    /// and `delay` as the element declares them, as §3 says: its duration and a
    /// negative delay shortened by how far its output says it has come. Null
    /// when the combined duration is not positive. A `spring()` runs in real
    /// time over the shortened duration, as WebKit times it.
    pub fn reversed(run: Run, now: Timestamp, timing: Timing, delay: Duration) ?Run {
        const length = lengthOf(timing);
        if (@max(length.nanoseconds, 0) + delay.nanoseconds <= 0) return null;
        const factor = std.math.clamp(@abs(run.output(now) * run.shortening + (1 - run.shortening)), 0, 1);
        const duration = scale(length, factor);
        return .{
            .start = now.addDuration(if (delay.nanoseconds < 0) scale(delay, factor) else delay),
            .duration = duration,
            .timing = over(timing, duration),
            .shortening = factor,
        };
    }
};

/// The outputs of many runs. Runs alike that follow each other at one time, as
/// those of the properties that one change moves, take theirs from the first.
pub const Outputs = struct {
    /// The run asked for last, whose output at `now` is `output`.
    last: ?Run = null,
    now: Timestamp = .zero,
    output: f32 = 0,

    /// `run.output(now)`.
    pub fn at(outputs: *align(8) Outputs, run: *const Run, now: Timestamp) f32 {
        if (outputs.last) |*last| if (outputs.now.nanoseconds == now.nanoseconds and run.isAlike(last)) return outputs.output;
        outputs.* = .{ .last = run.*, .now = now, .output = run.output(now) };
        return outputs.output;
    }
};

/// `timing` with its `spring()` running over `duration`.
fn over(timing: Timing, duration: Duration) Timing {
    var eased = switch (timing) {
        .eased => |eased| eased,
        .spring => return timing,
    };
    switch (eased.easing) {
        .spring => |*curve| curve.seconds = time.toSeconds(duration),
        else => return timing,
    }
    return .{ .eased = eased };
}

/// A transition of one property, as css-transitions-1 §3 starts it.
pub const Transition = struct {
    /// The start value: where the element showed when it started.
    from: Vector,
    /// The end value: the after-change value it goes to.
    to: Vector,
    /// The reversing-adjusted start value, which a change back to it
    /// reverses to.
    reversing_from: Vector,
    run: Run,

    /// A transition from `from` to `to` that a change at `now` starts, or
    /// null when its combined duration is not positive, so that no
    /// transition starts and the value jumps. In line, as a change of many
    /// elements at once starts one for each.
    pub inline fn init(from: Vector, to: Vector, now: Timestamp, timing: Timing, delay: Duration) ?Transition {
        return .{ .from = from, .to = to, .reversing_from = from, .run = Run.init(now, timing, delay) orelse return null };
    }

    /// The value at `now`. During its delay it holds its start value.
    pub fn at(t: Transition, now: Timestamp) Vector {
        if (t.isDone(now)) return t.to;
        return lerp(t.from, t.to, t.run.output(now));
    }

    /// Whether it has ended by `now`, after which it shows its end value
    /// and needs no frame.
    pub fn isDone(t: Transition, now: Timestamp) bool {
        return t.run.isDone(now);
    }

    /// The transition that a change of the property to `next` at `now`
    /// makes of this one, which is running, as §3 says, or null when the
    /// change cancels it and the property shows `next` at once.
    ///
    /// A change to the value it shows now, or one whose combined duration
    /// is not positive, cancels it. A change back to its reversing-adjusted
    /// start value reverses it from where it shows, as `Run.reversed` times
    /// it. Any other change starts a new transition from where it shows.
    pub fn change(running: Transition, next: Vector, now: Timestamp, timing: Timing, delay: Duration) ?Transition {
        const current = running.at(now);
        if (eql(current, next)) return null;
        if (!eql(running.reversing_from, next)) return init(current, next, now, timing, delay);
        return .{
            .from = current,
            .to = next,
            .reversing_from = running.to,
            .run = running.run.reversed(now, timing, delay) orelse return null,
        };
    }
};

fn scale(duration: Duration, factor: f32) Duration {
    return .fromNanoseconds(std.math.lossyCast(i96, @round(time.nanosecondsOf(duration) * factor)));
}

/// Which way each iteration of an animation runs: CSS's
/// `animation-direction`.
pub const Direction = enum(u2) { normal, reverse, alternate, alternate_reverse };

/// What an animation applies outside the time it runs: CSS's
/// `animation-fill-mode`.
pub const Fill = enum(u2) { none, forwards, backwards, both };

/// The timing of an animation through keyframes.
pub const Iterations = struct {
    /// One iteration.
    duration: Duration,
    /// How long after it was first declared it starts.
    delay: Duration = .zero,
    /// How many iterations, or infinity.
    count: f32 = 1,
    direction: Direction = .normal,
    fill: Fill = .none,

    /// The time it runs, past its delay: the duration of every iteration,
    /// and infinite when the count is.
    pub fn activeSeconds(iterations: Iterations) f64 {
        const seconds = secondsOf(iterations.duration);
        if (seconds == 0 or iterations.count == 0) return 0;
        return seconds * iterations.count;
    }

    /// The phase it is in `elapsed` after it was first declared.
    pub fn phaseOf(iterations: Iterations, elapsed: Duration) Phase {
        const t = secondsOf(elapsed);
        const delay = secondsOf(iterations.delay);
        const active = iterations.activeSeconds();
        const end = @max(delay + active, 0);
        const before_active = @max(@min(delay, end), 0);
        const active_after = @max(@min(delay + active, end), 0);
        if (t < before_active) return .before;
        if (t >= active_after) return .after;
        return .active;
    }

    /// Whether it applies a value in `phase`: while it runs, and before and
    /// after where its fill covers that.
    pub fn applies(iterations: Iterations, phase: Phase) bool {
        return switch (phase) {
            .before => iterations.fill == .backwards or iterations.fill == .both,
            .active => true,
            .after => iterations.fill == .forwards or iterations.fill == .both,
        };
    }

    /// Whether it applies a value `elapsed` after it was first declared, as
    /// `sample` then has one.
    pub fn appliesAt(iterations: Iterations, elapsed: Duration) bool {
        return iterations.applies(iterations.phaseOf(elapsed));
    }
};

/// The phases of Web Animations §4.6.10.
pub const Phase = enum { before, active, after };

/// The progress through the iteration an animation of `iterations` is in,
/// `elapsed` after it was first declared, as that iteration runs, from 0 to
/// 1, or null when it applies nothing then: in its delay or after its end
/// with no fill that covers them (Web Animations §4.8).
pub fn sample(iterations: Iterations, elapsed: Duration) ?f32 {
    const phase = iterations.phaseOf(elapsed);
    if (!iterations.applies(phase)) return null;
    const t = secondsOf(elapsed);
    const delay = secondsOf(iterations.delay);
    const active = iterations.activeSeconds();
    const active_time: f64 = switch (phase) {
        .before => @max(t - delay, 0),
        .active => t - delay,
        .after => @max(@min(t - delay, active), 0),
    };
    const duration = secondsOf(iterations.duration);
    const count: f64 = iterations.count;
    const overall: f64 = if (duration == 0)
        (if (phase == .before) 0 else count)
    else if (active_time == active)
        // The quotient may round to either side of the count.
        count
    else
        active_time / duration;
    const floor = @floor(overall);
    // Exact, as the remainder by one is, which would be a call.
    var simple: f64 = if (std.math.isInf(overall)) 0 else overall - floor;
    if (simple == 0 and phase != .before and active_time == active and count != 0) simple = 1;
    const current: f64 = if (phase == .after and std.math.isInf(count))
        std.math.inf(f64)
    else if (simple == 1)
        floor - 1
    else
        floor;
    const forwards = switch (iterations.direction) {
        .normal => true,
        .reverse => false,
        .alternate => !isOdd(current),
        .alternate_reverse => isOdd(current),
    };
    const directed: f32 = @floatCast(if (forwards) simple else 1 - simple);
    return directed;
}

/// Whether the whole number `iteration` is odd, as infinity is not.
fn isOdd(iteration: f64) bool {
    return !std.math.isInf(iteration) and iteration - 2 * @floor(iteration / 2) == 1;
}

/// `duration` in seconds.
fn secondsOf(duration: Duration) f64 {
    return time.nanosecondsOf(duration) / std.time.ns_per_s;
}

/// A keyframe as `between` reads it: where it stands in an iteration, and
/// the easing from it to the next.
pub const Stop = struct {
    offset: f32,
    easing: Easing,
};

/// Two stops and how far between them a progress lies.
pub const Interval = struct {
    first: usize,
    second: usize,
    /// How far from the first to the second, along the first's easing.
    fraction: f32,
};

/// The stops that `at`, a progress through an iteration, lies between, of
/// `stops` in the order of their offsets, which cover 0 to 1. A progress
/// outside them takes the stops at that end, and where several stops share
/// an offset at either end, the first at 0 or the last at 1 stands alone.
pub fn between(stops: []const Stop, at: f32) Interval {
    std.safety.assert(stops.len >= 2);
    const last = stops.len - 1;
    if (at < 0 and stops[1].offset == 0) return .{ .first = 0, .second = 0, .fraction = 0 };
    if (at >= 1 and stops[last - 1].offset == 1) return .{ .first = last, .second = last, .fraction = 0 };
    var first: usize = 0;
    if (at >= 1) {
        first = last - 1;
        // A keyframe may stand past the end, at a point of a timeline.
        while (first > 0 and stops[first].offset > at) first -= 1;
    } else if (at >= 0) {
        for (stops[0..last], 0..) |stop, i| {
            if (stop.offset <= at and stop.offset < 1) first = i;
        }
    }
    const second = first + 1;
    const span = stops[second].offset - stops[first].offset;
    const distance = if (span == 0) 0 else (at - stops[first].offset) / span;
    return .{ .first = first, .second = second, .fraction = stops[first].easing.at(distance) };
}

const testing = std.testing;
const Spring = @import("Spring.zig");

fn ms(milliseconds: i64) Timestamp {
    return .{ .nanoseconds = @as(i96, milliseconds) * std.time.ns_per_ms };
}

fn one(value: f32) Vector {
    var vector: Vector = @splat(0);
    vector[0] = value;
    return vector;
}

const linear_second: Timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } };

test "a transition holds its start value through its delay and eases to its end" {
    const t = Transition.init(one(0), one(100), ms(1000), .{ .eased = .{ .duration = .fromSeconds(1), .easing = .ease_in } }, .fromMilliseconds(500)).?;
    try testing.expectEqual(one(0), t.at(ms(1200)));
    try testing.expectEqual(one(0), t.at(ms(1500)));
    // ease-in, cubic-bezier(0.42, 0, 1, 1), is 0.3153 at half its time,
    // as the curve's own solution gives it.
    try testing.expectApproxEqAbs(@as(f32, 31.53), t.at(ms(2000))[0], 0.05);
    try testing.expectEqual(one(100), t.at(ms(2500)));
    try testing.expect(!t.isDone(ms(2499)));
    try testing.expect(t.isDone(ms(2500)));
}

test "a transition along steps that jump at the start shows the first step once its delay ends (css-easing-2 §step-easing-algo)" {
    const timing: Timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .{ .steps = .{ .count = 2, .jump = .start } } } };
    const t = Transition.init(one(0), one(10), ms(0), timing, .fromSeconds(1)).?;
    try testing.expectEqual(one(0), t.at(ms(999)));
    try testing.expectEqual(one(5), t.at(ms(1000)));
    try testing.expectEqual(one(10), t.at(ms(1500)));
    try testing.expectEqual(one(10), t.at(ms(2000)));
}

test "a transition with no combined duration starts nothing" {
    try testing.expectEqual(null, Transition.init(one(0), one(1), ms(0), .{ .eased = .{ .duration = .zero } }, .zero));
    try testing.expectEqual(null, Transition.init(one(0), one(1), ms(0), linear_second, .fromSeconds(-1)));
    // Half its time spent before the change: it starts half way.
    const t = Transition.init(one(0), one(10), ms(0), linear_second, .fromMilliseconds(-500)).?;
    try testing.expectApproxEqAbs(@as(f32, 5), t.at(ms(0))[0], 1e-4);
}

test "a transition sent back mid-way reverses in the time it has run" {
    // css-transitions-1 §3's example: a transition of 0 to 100 over a
    // second, reversed at a quarter of the way, comes back in a quarter of
    // a second.
    const out = Transition.init(one(0), one(100), ms(0), linear_second, .zero).?;
    const back = out.change(one(0), ms(250), linear_second, .zero).?;
    try testing.expectEqual(one(25), back.at(ms(250)));
    try testing.expectApproxEqAbs(@as(f32, 0.25), back.run.shortening, 1e-6);
    try testing.expectEqual(Duration.fromMilliseconds(250), back.run.duration);
    try testing.expectApproxEqAbs(@as(f32, 12.5), back.at(ms(375))[0], 1e-3);
    try testing.expectEqual(one(0), back.at(ms(500)));
    try testing.expectEqual(one(100), back.reversing_from);

    // Out again at half of that: the factor is that of the second
    // transition's output weighed by its own factor, plus what it left.
    const again = back.change(one(100), ms(375), linear_second, .zero).?;
    try testing.expectApproxEqAbs(@as(f32, 0.5 * 0.25 + 0.75), again.run.shortening, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 12.5), again.at(ms(375))[0], 1e-3);
    try testing.expectEqual(one(100), again.at(ms(375 + 875)));
}

test "a reversed transition shortens a negative delay and keeps a positive one" {
    const timing: Timing = linear_second;
    const out = Transition.init(one(0), one(100), ms(0), timing, .zero).?;
    const late = out.change(one(0), ms(500), timing, .fromMilliseconds(200)).?;
    try testing.expectEqual(ms(700), late.run.start);
    const early = out.change(one(0), ms(500), timing, .fromMilliseconds(-200)).?;
    try testing.expectEqual(ms(400), early.run.start);
    try testing.expectEqual(Duration.fromMilliseconds(500), early.run.duration);
}

test "a spring() sent back runs in real time over its shortened duration, as WebKit times it" {
    // A spring of 13 radians a second damped by 5.5 a second, over 1.2
    // seconds, sent back 100 milliseconds in, when it has come about 85% of
    // the way.
    const curve: Spring.Curve = .{ .spring = .{ .stiffness = 199.25, .damping = 11 }, .velocity = 5.5, .seconds = 1.2 };
    const timing: Timing = .{ .eased = .{ .duration = .fromMilliseconds(1200), .easing = .{ .spring = curve } } };
    const out = Transition.init(one(0), one(1), ms(0), timing, .zero).?;
    const back = out.change(one(0), ms(100), timing, .zero).?;
    const factor = curve.at(0.1 / 1.2);
    try testing.expectApproxEqAbs(factor, back.run.shortening, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1.2) * factor, time.toSeconds(back.run.duration), 1e-6);
    // 100 milliseconds on, it has come as much of the way back as it came
    // out in its first 100.
    try testing.expectApproxEqAbs(factor * (1 - factor), back.at(ms(200))[0], 1e-4);
    try testing.expectEqual(one(0), back.at(ms(100 + 1015)));
}

test "a change elsewhere starts again from where the value shows" {
    const out = Transition.init(one(0), one(100), ms(0), linear_second, .zero).?;
    const aside = out.change(one(50), ms(250), linear_second, .zero).?;
    try testing.expectEqual(one(25), aside.from);
    try testing.expectEqual(one(25), aside.reversing_from);
    try testing.expectEqual(@as(f32, 1), aside.run.shortening);
    try testing.expectEqual(Duration.fromSeconds(1), aside.run.duration);
    try testing.expectApproxEqAbs(@as(f32, 37.5), aside.at(ms(750))[0], 1e-3);
    try testing.expectEqual(null, out.change(one(25), ms(250), linear_second, .zero));
}

test Outputs {
    const eased: Timing = .{ .eased = .{ .duration = .fromMilliseconds(100) } };
    const first = Run.init(.zero, eased, .zero).?;
    const runs = [_]Run{
        first,
        first,
        Run.init(.zero, eased, .fromMilliseconds(10)).?,
        Run.init(.zero, .{ .eased = .{ .duration = .fromMilliseconds(200) } }, .zero).?,
        Run.init(.zero, .{ .eased = .{ .duration = .fromMilliseconds(100), .easing = .linear } }, .zero).?,
        Run.init(.zero, .{ .eased = .{ .duration = .fromMilliseconds(100), .easing = .ease_in } }, .zero).?,
        first,
    };
    const now = Timestamp.zero.addDuration(.fromMilliseconds(30));
    var outputs: Outputs = .{};
    for (&runs, 0..) |*run, i| {
        // The second takes the output of the first, whatever that is.
        if (i == 1) outputs.output += 1;
        try testing.expectEqual(run.output(now) + @as(f32, if (i == 1) 1 else 0), outputs.at(run, now));
    }
    const later = now.addDuration(.fromMilliseconds(30));
    try testing.expectEqual(first.output(later), outputs.at(&first, later));
}

test "a spring eases as one that starts at rest" {
    const spring: Timing = .{ .spring = .{ .stiffness = 100, .damping = 20 } };
    const t = Transition.init(one(0), one(10), ms(0), spring, .zero).?;
    try testing.expectEqual(lengthOf(spring), t.run.duration);
    try testing.expect(t.at(ms(50))[0] > 0);
    try testing.expectEqual(one(10), t.at(t.run.start.addDuration(t.run.duration)));
}

fn timingOf(fill: Fill, direction: Direction, count: f32) Iterations {
    return .{ .duration = .fromSeconds(1), .delay = .fromSeconds(1), .count = count, .direction = direction, .fill = fill };
}

fn sampleAt(of: Iterations, milliseconds: i64) ?f32 {
    return sample(of, .fromMilliseconds(milliseconds));
}

test "an animation applies nothing outside the time it runs unless it fills" {
    const none = timingOf(.none, .normal, 1);
    try testing.expectEqual(null, sampleAt(none, 500));
    try testing.expectEqual(@as(?f32, 0), sampleAt(none, 1000));
    try testing.expectEqual(@as(?f32, 0.5), sampleAt(none, 1500));
    try testing.expectEqual(null, sampleAt(none, 2000));
    const both = timingOf(.both, .normal, 1);
    try testing.expectEqual(@as(?f32, 0), sampleAt(both, 500));
    try testing.expectEqual(@as(?f32, 1), sampleAt(both, 2000));
    try testing.expectEqual(@as(?f32, 1), sampleAt(both, 9000));
    try testing.expectEqual(Phase.before, both.phaseOf(.fromMilliseconds(999)));
    try testing.expectEqual(Phase.active, both.phaseOf(.fromMilliseconds(1000)));
    try testing.expectEqual(Phase.after, both.phaseOf(.fromMilliseconds(2000)));
}

test "an animation applies a value exactly where its sample has one" {
    for (std.enums.values(Fill)) |fill| for (std.enums.values(Direction)) |direction| for ([_]f32{ 0, 1, 2.5, std.math.inf(f32) }) |count| {
        const timing = timingOf(fill, direction, count);
        for ([_]i64{ -1, 0, 999, 1000, 1999, 2000, 3500, 9000, std.math.maxInt(i64) }) |milliseconds| {
            try testing.expectEqual(sampleAt(timing, milliseconds) != null, timing.appliesAt(.fromMilliseconds(milliseconds)));
        }
    };
}

test "a time counts its seconds also where its nanoseconds need more than 64 bits" {
    try testing.expectEqual(1.5, secondsOf(.fromMilliseconds(1500)));
    try testing.expectEqual(-1.5, secondsOf(.fromMilliseconds(-1500)));
    try testing.expectEqual(1e10, secondsOf(.fromSeconds(10_000_000_000)));
    try testing.expectEqual(-1e10, secondsOf(.fromSeconds(-10_000_000_000)));
    try testing.expectEqual(@as(f64, 0x1p95) / 1e9, secondsOf(.fromNanoseconds(std.math.maxInt(i96))));
    try testing.expectEqual(@as(f64, -0x1p63) / 1e9, secondsOf(.fromNanoseconds(std.math.minInt(i64))));
    try testing.expectEqual(@as(f64, 0x1p63) / 1e9, secondsOf(.fromNanoseconds(-@as(i96, std.math.minInt(i64)))));
}

test "an animation that fills holds its last keyframe once it ends, whatever its duration and count" {
    for (1..1200) |hundredths| for ([_]f32{ 1, 2, 3, 7 }) |count| {
        const seconds = @as(f32, @floatFromInt(hundredths)) / 100;
        var timing = timingOf(.forwards, .normal, count);
        timing.duration = time.fromSeconds(seconds);
        timing.delay = .zero;
        try testing.expectEqual(@as(?f32, 1), sample(timing, .fromSeconds(100)));
        timing.direction = .alternate;
        try testing.expectEqual(@as(?f32, if (count == 2) 0 else 1), sample(timing, .fromSeconds(100)));
    };
}

test "an alternate animation runs every other iteration backwards and fills both ends as it ends" {
    // Two and a half iterations: forwards, backwards, and half forwards, so
    // it holds half way after its end, and its start before its delay.
    const alternate = timingOf(.both, .alternate, 2.5);
    try testing.expectEqual(@as(?f32, 0), sampleAt(alternate, 0));
    try testing.expectEqual(@as(?f32, 0.25), sampleAt(alternate, 1250));
    try testing.expectEqual(@as(?f32, 0.75), sampleAt(alternate, 2250));
    try testing.expectEqual(@as(?f32, 0.25), sampleAt(alternate, 3250));
    try testing.expectEqual(@as(?f32, 0.5), sampleAt(alternate, 3500));
    try testing.expectEqual(@as(?f32, 0.5), sampleAt(alternate, 60_000));
    // Two whole iterations end where the second ends: backwards, at 0.
    try testing.expectEqual(@as(?f32, 0), sampleAt(timingOf(.forwards, .alternate, 2), 5000));
    try testing.expectEqual(@as(?f32, 1), sampleAt(timingOf(.backwards, .alternate_reverse, 2), 0));
    try testing.expectEqual(@as(?f32, 0.75), sampleAt(timingOf(.none, .reverse, 1), 1250));
}

test "an animation that runs forever never ends" {
    const forever = timingOf(.none, .normal, std.math.inf(f32));
    try testing.expectEqual(@as(?f32, 0.5), sampleAt(forever, 1_000_000_500));
    try testing.expectEqual(Phase.active, forever.phaseOf(.fromSeconds(1_000_000)));
}

test "a keyframe interval eases along its first keyframe's easing" {
    const stops = [_]Stop{
        .{ .offset = 0, .easing = .linear },
        .{ .offset = 0.5, .easing = .{ .steps = .{ .count = 2 } } },
        .{ .offset = 1, .easing = .linear },
    };
    try testing.expectEqual(Interval{ .first = 0, .second = 1, .fraction = 0.5 }, between(&stops, 0.25));
    // steps(2, end) holds 0 for the first half of the second interval.
    try testing.expectEqual(Interval{ .first = 1, .second = 2, .fraction = 0 }, between(&stops, 0.6));
    try testing.expectEqual(Interval{ .first = 1, .second = 2, .fraction = 0.5 }, between(&stops, 0.8));
    try testing.expectEqual(Interval{ .first = 1, .second = 2, .fraction = 1 }, between(&stops, 1));
    const stepped = [_]Stop{ .{ .offset = 0, .easing = .{ .steps = .{ .count = 2, .jump = .start } } }, .{ .offset = 1, .easing = .linear } };
    try testing.expectEqual(Interval{ .first = 0, .second = 1, .fraction = 0.5 }, between(&stepped, 0));
    const doubled = [_]Stop{
        .{ .offset = 0, .easing = .linear },
        .{ .offset = 0.5, .easing = .linear },
        .{ .offset = 1, .easing = .linear },
        .{ .offset = 1, .easing = .linear },
    };
    try testing.expectEqual(Interval{ .first = 3, .second = 3, .fraction = 0 }, between(&doubled, 1));
}
