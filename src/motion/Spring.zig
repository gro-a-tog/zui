//! A damped spring: a mass pulled toward rest by a force that grows with its
//! distance, and slowed by a force that grows with its speed.
//!
//! The motion has a closed form, so the state at any time comes from the
//! start in one evaluation and nothing steps from frame to frame. A frame
//! that arrives late lands where the spring is by then.
//!
//! A displacement is how far the value is from where it comes to rest. The
//! functions that take one accept an `f32` or a vector of `f32`, as
//! `std.math.lerp` does, and a vector moves as one spring in each component.
//!
//! Modelled on `std.Io.Duration`: a plain value that takes and gives time as
//! values and reads no clock.

const std = @import("std");
const assert = std.debug.assert;
const Duration = std.Io.Duration;
const time = @import("time.zig");
const Spring = @This();

mass: f32 = 1,
/// The pull toward rest for each unit of displacement.
stiffness: f32,
/// The drag for each unit of velocity. It decides how the spring arrives:
/// below `2 * @sqrt(stiffness * mass)` it swings past rest and back, at that
/// value it arrives soonest without passing, and above it creeps in.
damping: f32,
/// How close to rest counts as settled, in the units of the displacement.
tolerance: f32 = 0.001,

/// How a spring carries a displacement and a velocity across one stretch of
/// time. The motion is linear in both, so these four numbers serve every
/// start, and every component of a vector.
pub const Response = struct {
    /// The displacement left of one unit of displacement.
    xx: f32,
    /// The displacement that one unit of velocity has become.
    xv: f32,
    /// The velocity that one unit of displacement has become.
    vx: f32,
    /// The velocity left of one unit of velocity.
    vv: f32,

    /// The displacement of a spring that started with these two.
    pub fn displacement(r: Response, start: anytype, start_velocity: @TypeOf(start)) @TypeOf(start) {
        const T = @TypeOf(start);
        return start * @as(T, @splat(r.xx)) + start_velocity * @as(T, @splat(r.xv));
    }

    /// The velocity of a spring that started with these two.
    pub fn velocity(r: Response, start: anytype, start_velocity: @TypeOf(start)) @TypeOf(start) {
        const T = @TypeOf(start);
        return start * @as(T, @splat(r.vx)) + start_velocity * @as(T, @splat(r.vv));
    }
};

/// A spring as an easing, as WebKit reads CSS's `spring(mass stiffness
/// damping velocity)`: how far a spring released from the start toward
/// the end has come, at the time that the progress is of `seconds`. The
/// time is real, so the spring swings at its own pace whatever the
/// duration, and a duration too short to settle in jumps to the end, as
/// any easing ends at 1.
///
/// Modelled on `Bezier`: a plain value whose `at` and `slope` read one
/// progress.
pub const Curve = struct {
    spring: Spring,
    /// How fast the value already moves toward the end when it starts, in
    /// changes a second, as `spring()`'s initial velocity is.
    velocity: f32 = 0,
    /// How many seconds a progress from 0 to 1 spans: the duration of the
    /// transition or the iteration it eases, which `css.Motions` gives it.
    seconds: f32 = 1,

    /// The change that has happened when `progress` of the time has
    /// passed. It is 0 at and before 0, and 1 at and after 1.
    pub fn at(curve: Curve, progress: f32) f32 {
        if (progress <= 0) return 0;
        if (progress >= 1) return 1;
        return 1 - curve.spring.responseAt(progress * curve.seconds).displacement(@as(f32, 1), -curve.velocity);
    }

    /// How fast the change happens at `progress`, for each unit of
    /// progress: the derivative of `at`.
    pub fn slope(curve: Curve, progress: f32) f32 {
        const seconds = std.math.clamp(progress, 0, 1) * curve.seconds;
        return -curve.seconds * curve.spring.responseAt(seconds).velocity(@as(f32, 1), -curve.velocity);
    }
};

/// What the spring makes of a start after `elapsed`.
pub fn response(spring: Spring, elapsed: Duration) Response {
    return spring.responseAt(time.toSeconds(elapsed));
}

/// The damping as a share of the damping that is critical: below 1 the
/// spring swings, at 1 it is critically damped, above 1 it creeps.
pub fn dampingRatio(spring: Spring) f32 {
    return spring.damping / (2 * @sqrt(spring.stiffness * spring.mass));
}

/// Whether a spring with this displacement and velocity has come to rest.
///
/// The measure is the spring's energy, as the displacement that would hold
/// the same energy standing still. Damping only ever takes energy away, so a
/// spring that is settled stays settled, and it is never called settled
/// while it flies through its rest position.
pub fn isSettled(spring: Spring, displacement: anytype, velocity: @TypeOf(displacement)) bool {
    const reach = dot(displacement, displacement) + dot(velocity, velocity) * spring.mass / spring.stiffness;
    return reach <= spring.tolerance * spring.tolerance;
}

/// How long a spring that starts with this displacement and velocity takes
/// to settle. `isSettled` is false before then and true from then on.
/// Asserts that the spring has damping, without which it never settles.
pub fn settleTime(spring: Spring, displacement: anytype, velocity: @TypeOf(displacement)) Duration {
    assert(spring.damping > 0);
    const start: Squares = .{
        .xx = dot(displacement, displacement),
        .xv = dot(displacement, velocity),
        .vv = dot(velocity, velocity),
    };
    const limit = spring.tolerance * spring.tolerance;
    if (spring.reachAt(start, 0) <= limit) return .zero;

    // The reach only falls, so one crossing exists. Doubling from the
    // spring's own time scale brackets it, and halving closes in.
    var low: f32 = 0;
    var high: f32 = @sqrt(spring.mass / spring.stiffness);
    for (0..max_doublings) |_| {
        if (spring.reachAt(start, high) <= limit) break;
        low = high;
        high *= 2;
    }
    for (0..max_halvings) |_| {
        const middle = (low + high) / 2;
        if (spring.reachAt(start, middle) <= limit) high = middle else low = middle;
    }
    return time.fromSeconds(high);
}

const max_doublings = 64;
/// After 24 an `f32` cannot tell the two ends of the bracket apart.
const max_halvings = 24;

/// The start of a motion as far as its energy can tell: the squares of the
/// displacement and the velocity and their product, summed over components.
const Squares = struct { xx: f32, xv: f32, vv: f32 };

/// The square of the displacement that would hold, standing still, the
/// energy the spring has `seconds` after `start`.
fn reachAt(spring: Spring, start: Squares, seconds: f32) f32 {
    const r = spring.responseAt(seconds);
    const displacement = start.xx * r.xx * r.xx + 2 * start.xv * r.xx * r.xv + start.vv * r.xv * r.xv;
    const velocity = start.xx * r.vx * r.vx + 2 * start.xv * r.vx * r.vv + start.vv * r.vv * r.vv;
    return displacement + velocity * spring.mass / spring.stiffness;
}

fn responseAt(spring: Spring, seconds: f32) Response {
    assert(spring.mass > 0);
    assert(spring.stiffness > 0);
    assert(spring.damping >= 0);
    const decay = spring.damping / (2 * spring.mass);
    const natural = spring.stiffness / spring.mass;
    // The sign of this tells the three kinds of motion apart.
    const excess = decay * decay - natural;

    // Every kind is the same sum of two basic motions, `c` that starts at 1
    // with no velocity term and `s` that starts at 0 and rises at rate 1.
    var c: f32 = undefined;
    var s: f32 = undefined;
    if (excess < 0) {
        // Under-damped: a decaying swing.
        const frequency = @sqrt(-excess);
        const envelope = @exp(-decay * seconds);
        c = envelope * @cos(frequency * seconds);
        s = envelope * @sin(frequency * seconds) / frequency;
    } else if (excess > 0) {
        // Over-damped: two decays, a slow one and a fast one. Each is
        // written without `cosh` and `sinh`, which overflow long before the
        // motion ends, and without subtracting numbers that are nearly
        // equal when the spring is close to critical.
        const spread = @sqrt(excess);
        const slow = @exp(-natural / (decay + spread) * seconds);
        const fast = @exp(-(decay + spread) * seconds);
        c = (slow + fast) / 2;
        s = slow * -std.math.expm1(-2 * spread * seconds) / (2 * spread);
    } else {
        // Critically damped: the limit of both.
        const envelope = @exp(-decay * seconds);
        c = envelope;
        s = seconds * envelope;
    }
    return .{
        .xx = c + decay * s,
        .xv = s,
        .vx = -natural * s,
        .vv = c - decay * s,
    };
}

fn dot(a: anytype, b: @TypeOf(a)) f32 {
    return switch (@typeInfo(@TypeOf(a))) {
        .vector => @reduce(.Add, a * b),
        else => a * b,
    };
}

const under_damped: Spring = .{ .stiffness = 100, .damping = 4 };
const critically_damped: Spring = .{ .stiffness = 100, .damping = 20 };
const over_damped: Spring = .{ .stiffness = 100, .damping = 50 };
const all_kinds = [_]Spring{
    under_damped,
    critically_damped,
    over_damped,
    // A hair to either side of critical, where a careless closed form
    // divides by nearly nothing.
    .{ .stiffness = 100, .damping = 19.999 },
    .{ .stiffness = 100, .damping = 20.001 },
    // A heavy mass and a stiff, slow spring.
    .{ .mass = 3, .stiffness = 420, .damping = 9 },
    .{ .mass = 0.5, .stiffness = 30, .damping = 40 },
};

test dampingRatio {
    try std.testing.expectApproxEqAbs(@as(f32, 0.2), under_damped.dampingRatio(), 1e-6);
    try std.testing.expectEqual(@as(f32, 1), critically_damped.dampingRatio());
    try std.testing.expectApproxEqAbs(@as(f32, 2.5), over_damped.dampingRatio(), 1e-6);
}

/// The spring's equation of motion, stepped in double precision with the
/// classical Runge-Kutta method. It shares nothing with the closed form.
const Stepped = struct {
    spring: Spring,
    x: f64,
    v: f64,

    fn acceleration(stepped: Stepped, x: f64, v: f64) f64 {
        const spring = stepped.spring;
        return -(@as(f64, spring.stiffness) * x + @as(f64, spring.damping) * v) / @as(f64, spring.mass);
    }

    fn step(stepped: *Stepped, dt: f64) void {
        const x = stepped.x;
        const v = stepped.v;
        const k1x = v;
        const k1v = stepped.acceleration(x, v);
        const k2x = v + dt / 2 * k1v;
        const k2v = stepped.acceleration(x + dt / 2 * k1x, v + dt / 2 * k1v);
        const k3x = v + dt / 2 * k2v;
        const k3v = stepped.acceleration(x + dt / 2 * k2x, v + dt / 2 * k2v);
        const k4x = v + dt * k3v;
        const k4v = stepped.acceleration(x + dt * k3x, v + dt * k3v);
        stepped.x = x + dt / 6 * (k1x + 2 * k2x + 2 * k3x + k4x);
        stepped.v = v + dt / 6 * (k1v + 2 * k2v + 2 * k3v + k4v);
    }
};

test "the closed form matches the equation of motion stepped finely" {
    const starts = [_][2]f32{ .{ 1, 0 }, .{ 1, 12 }, .{ 0, -8 }, .{ -0.5, -30 } };
    for (all_kinds) |spring| {
        for (starts) |start| {
            var stepped: Stepped = .{ .spring = spring, .x = start[0], .v = start[1] };
            // 30,000 steps of 100 microseconds, checked every 10 milliseconds.
            for (0..300) |hundredth| {
                const r = spring.response(.fromMilliseconds(@intCast(hundredth * 10)));
                try std.testing.expectApproxEqAbs(stepped.x, @as(f64, r.displacement(start[0], start[1])), 1e-4);
                try std.testing.expectApproxEqAbs(stepped.v, @as(f64, r.velocity(start[0], start[1])), 1e-3);
                for (0..100) |_| stepped.step(1e-4);
            }
        }
    }
}

test "the three kinds of motion look as they should" {
    // An under-damped spring passes its rest position, and the others do not.
    var passed = [_]bool{ false, false, false };
    for ([_]Spring{ under_damped, critically_damped, over_damped }, &passed) |spring, *did_pass| {
        for (0..3000) |ms| {
            const x = spring.response(.fromMilliseconds(@intCast(ms))).displacement(@as(f32, 1), 0);
            if (x < 0) did_pass.* = true;
        }
    }
    try std.testing.expectEqual([_]bool{ true, false, false }, passed);

    // Of the two that do not pass, the critically damped one arrives first.
    const critical = critically_damped.settleTime(@as(f32, 1), 0);
    const over = over_damped.settleTime(@as(f32, 1), 0);
    try std.testing.expect(critical.nanoseconds < over.nanoseconds);
}

test response {
    for (all_kinds) |spring| {
        // No time, no change.
        const still = spring.response(.zero);
        try std.testing.expectEqual(Response{ .xx = 1, .xv = 0, .vx = 0, .vv = 1 }, still);

        // A frame that arrives an hour late finds the spring at rest, and
        // finds a number.
        const late = spring.response(.fromSeconds(3600));
        try std.testing.expectEqual(@as(f32, 0), late.displacement(@as(f32, 1), 5));
        try std.testing.expectEqual(@as(f32, 0), late.velocity(@as(f32, 1), 5));
    }
}

test "a vector moves as one spring in each component" {
    const Pair = @Vector(2, f32);
    for (all_kinds) |spring| {
        const r = spring.response(.fromMilliseconds(120));
        const start: [2]f32 = .{ 1, -3 };
        const start_velocity: [2]f32 = .{ 4, 0.5 };
        const x: [2]f32 = r.displacement(@as(Pair, start), @as(Pair, start_velocity));
        const v: [2]f32 = r.velocity(@as(Pair, start), @as(Pair, start_velocity));
        for (0..2) |i| {
            try std.testing.expectEqual(r.displacement(start[i], start_velocity[i]), x[i]);
            try std.testing.expectEqual(r.velocity(start[i], start_velocity[i]), v[i]);
        }
    }
}

test settleTime {
    const starts = [_][2]f32{ .{ 1, 0 }, .{ 100, -900 }, .{ 0, 20 } };
    for (all_kinds) |spring| {
        for (starts) |start| {
            const settle = spring.settleTime(start[0], start[1]);
            try std.testing.expect(settle.nanoseconds > 0);

            // Not yet settled a millisecond before.
            const before = spring.response(.{ .nanoseconds = settle.nanoseconds - std.time.ns_per_ms });
            try std.testing.expect(!spring.isSettled(before.displacement(start[0], start[1]), before.velocity(start[0], start[1])));

            // Settled a millisecond after, and at every later time, with the
            // displacement itself within the tolerance.
            for (0..200) |i| {
                const later: Duration = .{ .nanoseconds = settle.nanoseconds + (1 + 7 * @as(i96, @intCast(i))) * std.time.ns_per_ms };
                const r = spring.response(later);
                const x = r.displacement(start[0], start[1]);
                try std.testing.expect(spring.isSettled(x, r.velocity(start[0], start[1])));
                try std.testing.expect(@abs(x) <= spring.tolerance);
            }
        }
    }
}

test "a spring at rest takes no time to settle" {
    for (all_kinds) |spring| {
        try std.testing.expectEqual(Duration.zero, spring.settleTime(@as(f32, 0), 0));
        try std.testing.expectEqual(Duration.zero, spring.settleTime(@as(f32, 0.0005), 0));
    }
}

test isSettled {
    const spring = under_damped;
    try std.testing.expect(spring.isSettled(@as(f32, 0.0005), 0));
    try std.testing.expect(!spring.isSettled(@as(f32, 0.002), 0));
    // At its rest position but still moving, it is not settled.
    try std.testing.expect(!spring.isSettled(@as(f32, 0), 1));
    // A vector settles when all of it has.
    const Pair = @Vector(2, f32);
    try std.testing.expect(spring.isSettled(Pair{ 0.0005, 0.0005 }, Pair{ 0, 0 }));
    try std.testing.expect(!spring.isSettled(Pair{ 0, 0.5 }, Pair{ 0, 0 }));
}

test "a tighter tolerance settles later" {
    for (all_kinds) |spring| {
        var tight = spring;
        tight.tolerance = spring.tolerance / 100;
        try std.testing.expect(tight.settleTime(@as(f32, 1), 0).nanoseconds > spring.settleTime(@as(f32, 1), 0).nanoseconds);
    }
}

test "a curve is the closed form of the spring it names, sampled at every hundredth of a second" {
    // A mass of one on a stiffness of 13² + 5.5² with a drag of 11 swings at
    // 13 radians a second inside an envelope of e^(−5.5t). Released toward
    // rest at 5.5 a second, its sine cancels, and what is left of the change
    // is q = e^(−5.5t)·cos(13t), as WebKit's SpringSolver gives it.
    const curve: Curve = .{ .spring = .{ .stiffness = 199.25, .damping = 11 }, .velocity = 5.5, .seconds = 1.2 };
    for (0..120) |hundredth| {
        const t = @as(f32, @floatFromInt(hundredth)) / 100;
        const q = @exp(-5.5 * t) * @cos(13 * t);
        const expected: f32 = if (hundredth == 0) 0 else 1 - q;
        try std.testing.expectApproxEqAbs(expected, curve.at(t / curve.seconds), 1e-5);
    }
    // Its first swing passes the end by about 29% of the change, and the
    // end of its duration holds the end.
    try std.testing.expectApproxEqAbs(@as(f32, 1.2852), curve.at(0.2 / 1.2), 1e-4);
    try std.testing.expectEqual(@as(f32, 1), curve.at(1));
}

test "a curve's time is real, whatever the duration" {
    const long: Curve = .{ .spring = under_damped, .seconds = 2 };
    const short: Curve = .{ .spring = under_damped, .seconds = 0.5 };
    try std.testing.expectEqual(long.at(0.1), short.at(0.4));
    // Its slope is the derivative of `at`, for each unit of progress.
    const h: f32 = 1e-3;
    const numeric = (long.at(0.3 + h) - long.at(0.3 - h)) / (2 * h);
    try std.testing.expectApproxEqRel(numeric, long.slope(0.3), 1e-2);
    // Released from rest, it leaves with no speed.
    try std.testing.expectEqual(@as(f32, 0), long.slope(0));
}
