//! A value on its way from one place to another.
//!
//! A transition is a plain value: where it started, where it is going, when
//! it started, and how it moves. `at` gives the value for any time, in any
//! order, with nothing stepped and nothing remembered between calls. It
//! reads no clock: the caller passes the time.
//!
//! Modelled on `std.Io.Timestamp` and `std.Io.Duration`, whose arithmetic
//! takes and returns values, on `std.Io.Timeout` for `Timing`, and on
//! `std.math.Complex` for a generic value type with `init`.

const std = @import("std");
const Duration = std.Io.Duration;
const Timestamp = std.Io.Timestamp;
const Easing = @import("easing.zig").Easing;
const interpolate = @import("interpolate.zig");
const Spring = @import("Spring.zig");
const time = @import("time.zig");

/// How a transition moves.
pub const Timing = union(enum) {
    /// For a fixed length of time, along an easing.
    eased: Eased,
    /// As a spring does, for as long as the spring takes to settle.
    spring: Spring,

    pub const Eased = struct {
        duration: Duration,
        easing: Easing = .ease,
    };
};

/// A transition of a `T`, which is any type `interpolate` takes: an `f32`,
/// a `geometry.Color`, or a struct made of those.
pub fn Transition(comptime T: type) type {
    return struct {
        /// Where the value was at `start`.
        from: Vector,
        /// Where the value comes to rest.
        to: Vector,
        /// How fast the value was moving when this transition took over, for
        /// each second. It is zero when the transition started from rest.
        velocity: Vector,
        start: Timestamp,
        /// How long after `start` the value arrives. A spring's is the time
        /// it takes to settle.
        duration: Duration,
        timing: Timing,

        const Self = @This();

        /// The numbers of a `T`. A velocity is one of these for each second,
        /// because a `T` such as a color cannot hold a rate of change.
        pub const Vector = interpolate.Vector(T);

        const zero: Vector = @splat(0);

        /// A transition from `from` to `to` that starts at rest at `start`.
        /// Before `start` it stays at `from`, so a later `start` is a delay.
        pub fn init(from: T, to: T, start: Timestamp, timing: Timing) Self {
            return begin(interpolate.toVector(T, from), zero, to, start, timing);
        }

        /// A transition from `from` to `to` that starts at `start` already
        /// moving at `velocity`, for each second, as `retarget` hands one
        /// over. A caller that keeps a value in coordinates of its own, as
        /// `matrix.Transition` keeps a rotation, retargets with it.
        pub fn moving(from: T, velocity: Vector, to: T, start: Timestamp, timing: Timing) Self {
            return begin(interpolate.toVector(T, from), velocity, to, start, timing);
        }

        /// A value that is not moving. `retarget` sets it off.
        pub fn resting(value: T) Self {
            const vector = interpolate.toVector(T, value);
            return .{
                .from = vector,
                .to = vector,
                .velocity = zero,
                .start = .zero,
                .duration = .zero,
                .timing = .{ .eased = .{ .duration = .zero } },
            };
        }

        /// The value at `now`.
        pub fn at(transition: Self, now: Timestamp) T {
            return transition.after(transition.start.durationTo(now));
        }

        /// The value when `elapsed` has passed since the start.
        pub fn after(transition: Self, elapsed: Duration) T {
            return interpolate.fromVector(T, transition.vectorAfter(elapsed));
        }

        /// How fast the value is moving at `now`, for each second.
        pub fn velocityAt(transition: Self, now: Timestamp) Vector {
            return transition.velocityAfter(transition.start.durationTo(now));
        }

        /// How fast the value is moving when `elapsed` has passed since the
        /// start, for each second.
        pub fn velocityAfter(transition: Self, elapsed: Duration) Vector {
            if (elapsed.nanoseconds < 0) return zero;
            if (elapsed.nanoseconds >= transition.duration.nanoseconds) return zero;
            // At the start nothing has moved yet, so the velocity is still
            // the one that came in. An easing that starts at speed gets
            // there only after this instant.
            if (elapsed.nanoseconds == 0) return transition.velocity;
            const change = transition.to - transition.from;
            switch (transition.timing) {
                .eased => |eased| {
                    const progress = time.fraction(elapsed, transition.duration);
                    const seconds = time.toSeconds(transition.duration);
                    const carried = transition.carriedOver(eased.easing, seconds);
                    return scale(
                        scale(change, eased.easing.slope(progress)) + scale(carried, (1 - progress) * (1 - 3 * progress)),
                        1 / seconds,
                    );
                },
                .spring => |spring| return spring.response(elapsed).velocity(-change, transition.velocity),
            }
        }

        /// Whether the value has arrived by `now`. A transition that is done
        /// gives `target` at every later time, so it needs no more frames.
        pub fn isDone(transition: Self, now: Timestamp) bool {
            return transition.start.durationTo(now).nanoseconds >= transition.duration.nanoseconds;
        }

        /// The time at which the value arrives.
        pub fn end(transition: Self) Timestamp {
            return .{ .nanoseconds = transition.start.nanoseconds +| transition.duration.nanoseconds };
        }

        /// Where the value comes to rest.
        pub fn target(transition: Self) T {
            return interpolate.fromVector(T, transition.to);
        }

        /// A transition to a new place that takes over at `now`, from the
        /// value this one has then and at the velocity it has then. Nothing
        /// jumps and nothing stops short, whichever way the new target lies.
        ///
        /// A spring simply starts with that velocity. An easing has a shape
        /// of its own and may start at another speed, so the difference is
        /// laid on top of the easing and fades out by the end. That bends
        /// the start of the easing and leaves its length and its end alone.
        ///
        /// A transition that is not moving at `now`, because it is done or
        /// has not started, has no velocity to hand over. The new one then
        /// runs its easing exactly as drawn, as one from `init` does.
        pub fn retarget(transition: Self, to: T, now: Timestamp, timing: Timing) Self {
            const elapsed = transition.start.durationTo(now);
            return begin(transition.vectorAfter(elapsed), transition.velocityAfter(elapsed), to, now, timing);
        }

        fn begin(from: Vector, velocity: Vector, to: T, start: Timestamp, timing: Timing) Self {
            const target_vector = interpolate.toVector(T, to);
            return .{
                .from = from,
                .to = target_vector,
                .velocity = velocity,
                .start = start,
                .duration = switch (timing) {
                    .eased => |eased| eased.duration,
                    .spring => |spring| spring.settleTime(from - target_vector, velocity),
                },
                .timing = timing,
            };
        }

        fn vectorAfter(transition: Self, elapsed: Duration) Vector {
            if (elapsed.nanoseconds >= transition.duration.nanoseconds) return transition.to;
            if (elapsed.nanoseconds <= 0) return transition.from;
            const change = transition.to - transition.from;
            switch (transition.timing) {
                .eased => |eased| {
                    const progress = time.fraction(elapsed, transition.duration);
                    const carried = transition.carriedOver(eased.easing, time.toSeconds(transition.duration));
                    return transition.from +
                        scale(change, eased.easing.at(progress)) +
                        scale(carried, progress * (1 - progress) * (1 - progress));
                },
                .spring => |spring| return transition.to + spring.response(elapsed).displacement(-change, transition.velocity),
            }
        }

        /// The velocity that came in, less the velocity the easing starts
        /// with by itself, as a distance over the whole duration.
        ///
        /// Added along `u * (1 - u) * (1 - u)`, which leaves 0 with slope 1
        /// and arrives at 1 flat at 0, it makes the velocity at the start
        /// the one that came in and changes neither end. With no velocity
        /// coming in there is nothing to match, and the easing runs as drawn.
        fn carriedOver(transition: Self, easing: Easing, seconds: f32) Vector {
            if (@reduce(.And, transition.velocity == zero)) return zero;
            return scale(transition.velocity, seconds) - scale(transition.to - transition.from, easing.slope(0));
        }

        fn scale(vector: Vector, factor: f32) Vector {
            return vector * @as(Vector, @splat(factor));
        }
    };
}

const geometry = @import("../geometry.zig");
const Color = geometry.Color;

fn ms(milliseconds: i64) Timestamp {
    return .{ .nanoseconds = @as(i96, milliseconds) * std.time.ns_per_ms };
}

fn us(microseconds: i64) Timestamp {
    return .{ .nanoseconds = @as(i96, microseconds) * std.time.ns_per_us };
}

const timings = [_]Timing{
    .{ .eased = .{ .duration = .fromMilliseconds(300), .easing = .linear } },
    .{ .eased = .{ .duration = .fromMilliseconds(300), .easing = .ease } },
    .{ .eased = .{ .duration = .fromMilliseconds(300), .easing = .ease_in } },
    .{ .eased = .{ .duration = .fromMilliseconds(300), .easing = .ease_out } },
    .{ .eased = .{ .duration = .fromMilliseconds(300), .easing = .ease_in_out } },
    .{ .spring = .{ .stiffness = 200, .damping = 8 } },
    .{ .spring = .{ .stiffness = 100, .damping = 20 } },
    .{ .spring = .{ .stiffness = 100, .damping = 50 } },
};

test "an eased transition runs from its start to its end" {
    const t: Transition(f32) = .init(10, 110, ms(1000), .{ .eased = .{ .duration = .fromMilliseconds(200), .easing = .linear } });
    try std.testing.expectEqual(@as(f32, 10), t.at(ms(0)));
    try std.testing.expectEqual(@as(f32, 10), t.at(ms(1000)));
    try std.testing.expectApproxEqAbs(@as(f32, 35), t.at(ms(1050)), 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 60), t.at(ms(1100)), 1e-4);
    try std.testing.expectEqual(@as(f32, 110), t.at(ms(1200)));
    try std.testing.expectEqual(@as(f32, 110), t.at(ms(99_000)));
    try std.testing.expectApproxEqAbs(@as(f32, 60), t.after(.fromMilliseconds(100)), 1e-4);

    try std.testing.expectEqual(ms(1200), t.end());
    try std.testing.expectEqual(@as(f32, 110), t.target());
    try std.testing.expect(!t.isDone(ms(1199)));
    try std.testing.expect(t.isDone(ms(1200)));

    // 100 units in 0.2 seconds.
    try std.testing.expectApproxEqAbs(@as(f32, 500), t.velocityAt(ms(1100))[0], 1e-2);
    try std.testing.expectEqual(@as(f32, 0), t.velocityAt(ms(900))[0]);
    try std.testing.expectEqual(@as(f32, 0), t.velocityAt(ms(1000))[0]);
    try std.testing.expectEqual(@as(f32, 0), t.velocityAt(ms(1300))[0]);
}

test "an easing shapes the way" {
    const t: Transition(f32) = .init(0, 1, ms(0), .{ .eased = .{ .duration = .fromMilliseconds(1000), .easing = .ease } });
    try std.testing.expectApproxEqAbs(@as(f32, 0.802403), t.at(ms(500)), 0.001);
    const stepped: Transition(f32) = .init(0, 1, ms(0), .{ .eased = .{ .duration = .fromMilliseconds(1000), .easing = .{ .steps = .{ .count = 4 } } } });
    try std.testing.expectEqual(@as(f32, 0.5), stepped.at(ms(600)));
}

test "a spring transition arrives and then rests" {
    for (timings) |timing| {
        const t: Transition(f32) = .init(0, 100, ms(50), timing);
        const end = t.end();
        try std.testing.expect(end.nanoseconds > ms(50).nanoseconds);
        try std.testing.expect(!t.isDone(.{ .nanoseconds = end.nanoseconds - 1 }));
        try std.testing.expect(t.isDone(end));
        try std.testing.expectEqual(@as(f32, 100), t.at(end));
        // The last step to the target is too small to see.
        try std.testing.expectApproxEqAbs(@as(f32, 100), t.at(.{ .nanoseconds = end.nanoseconds - 1 }), 0.01);
        // A frame that arrives an hour late lands on the target.
        try std.testing.expectEqual(@as(f32, 100), t.at(ms(3_600_000)));
        try std.testing.expectEqual(@as(f32, 0), t.velocityAt(ms(3_600_000))[0]);
    }
}

test "an under-damped spring swings past its target" {
    const t: Transition(f32) = .init(0, 100, ms(0), .{ .spring = .{ .stiffness = 200, .damping = 8 } });
    var highest: f32 = 0;
    for (0..2000) |i| highest = @max(highest, t.at(ms(@intCast(i))));
    try std.testing.expect(highest > 110);
}

test "no time at all is an instant change" {
    const t: Transition(f32) = .init(1, 2, ms(10), .{ .eased = .{ .duration = .zero } });
    try std.testing.expectEqual(@as(f32, 1), t.at(ms(9)));
    try std.testing.expectEqual(@as(f32, 2), t.at(ms(10)));
    try std.testing.expect(t.isDone(ms(10)));
}

test "a resting value stays put until it is retargeted" {
    const resting: Transition(geometry.Point) = .resting(.{ .x = 3, .y = 4 });
    try std.testing.expectEqual(geometry.Point{ .x = 3, .y = 4 }, resting.at(ms(-5)));
    try std.testing.expectEqual(geometry.Point{ .x = 3, .y = 4 }, resting.at(ms(123_456)));
    try std.testing.expect(resting.isDone(ms(0)));

    const moving = resting.retarget(.{ .x = 13, .y = 24 }, ms(1000), .{ .eased = .{ .duration = .fromMilliseconds(100), .easing = .linear } });
    try std.testing.expectEqual(geometry.Point{ .x = 3, .y = 4 }, moving.at(ms(1000)));
    try std.testing.expectEqual(geometry.Point{ .x = 8, .y = 14 }, moving.at(ms(1050)));
    try std.testing.expectEqual(geometry.Point{ .x = 13, .y = 24 }, moving.at(ms(1100)));
}

test "every geometry value and a color can be in transition" {
    const timing: Timing = .{ .eased = .{ .duration = .fromMilliseconds(100), .easing = .linear } };
    const size: Transition(geometry.Size) = .init(.{ .w = 0, .h = 10 }, .{ .w = 10, .h = 30 }, ms(0), timing);
    try std.testing.expectEqual(geometry.Size{ .w = 5, .h = 20 }, size.at(ms(50)));
    const rect: Transition(geometry.Rect) = .init(.{}, .{ .x = 2, .y = 4, .w = 6, .h = 8 }, ms(0), timing);
    try std.testing.expectEqual(geometry.Rect{ .x = 1, .y = 2, .w = 3, .h = 4 }, rect.at(ms(50)));
    const edges: Transition(geometry.Edges) = .init(.all(0), .all(8), ms(0), timing);
    try std.testing.expectEqual(geometry.Edges.all(4), edges.at(ms(50)));
    const corners: Transition(geometry.Corners) = .init(.all(2), .all(4), ms(0), timing);
    try std.testing.expectEqual(geometry.Corners.all(3), corners.at(ms(50)));

    // A fade out keeps the color and loses only alpha.
    const fade: Transition(Color) = .init(.rgb(0xff0000), .transparent, ms(0), timing);
    try std.testing.expectEqual(Color.rgb(0xff0000), fade.at(ms(0)));
    try std.testing.expectEqual(Color.rgba(0xff000080), fade.at(ms(50)));
    try std.testing.expectEqual(Color.transparent, fade.at(ms(100)));

    const sprung: Transition(Color) = .init(.rgb(0x000000), .rgb(0xffffff), ms(0), .{ .spring = .{ .stiffness = 100, .damping = 20 } });
    try std.testing.expectEqual(Color.rgb(0xffffff), sprung.at(sprung.end()));
}

test "the velocity is the rate at which the value changes" {
    const h = 100;
    for (timings) |timing| {
        // The second transition carries a velocity over, which the first
        // does not.
        const first: Transition(f32) = .init(0, 1, ms(0), timing);
        const second = first.retarget(0.25, ms(90), timing);
        for ([_]Transition(f32){ first, second }) |t| {
            var at_us: i64 = 100_000;
            while (at_us < 280_000) : (at_us += 10_000) {
                const measured = (t.at(us(at_us + h)) - t.at(us(at_us - h))) / (2.0 * @as(f32, h) / std.time.us_per_s);
                try std.testing.expectApproxEqAbs(measured, t.velocityAt(us(at_us))[0], 0.02);
            }
        }
    }
}

test "retargeting keeps the value and the velocity" {
    // One side of the moment is measured on the old transition and the
    // other on the new one, a tenth of a millisecond away each.
    const h = 100;
    const moment = 110_000;
    for (timings) |old_timing| {
        for (timings) |new_timing| {
            // Onward past the old target, and back the way it came.
            for ([_]f32{ 3, -0.5 }) |new_target| {
                const old: Transition(f32) = .init(0, 1, ms(0), old_timing);
                const new = old.retarget(new_target, us(moment), new_timing);

                try std.testing.expectEqual(old.at(us(moment)), new.at(us(moment)));
                try std.testing.expectApproxEqAbs(old.at(us(moment - h)), new.at(us(moment + h)), 2e-3);

                const before = (old.at(us(moment)) - old.at(us(moment - h))) / (@as(f32, h) / std.time.us_per_s);
                const after = (new.at(us(moment + h)) - new.at(us(moment))) / (@as(f32, h) / std.time.us_per_s);
                try std.testing.expect(@abs(before) > 1);
                try std.testing.expectApproxEqAbs(before, after, 0.1);

                try std.testing.expectApproxEqAbs(old.velocityAt(us(moment))[0], new.velocityAt(us(moment))[0], 1e-4);
                try std.testing.expectEqual(new_target, new.target());
                try std.testing.expectEqual(new_target, new.at(new.end()));
            }
        }
    }
}

test "retargeting keeps every component of a value" {
    const Rect = geometry.Rect;
    const spring: Timing = .{ .spring = .{ .stiffness = 200, .damping = 8 } };
    const old: Transition(Rect) = .init(.{ .x = 0, .y = 0, .w = 10, .h = 10 }, .{ .x = 100, .y = -40, .w = 30, .h = 10 }, ms(0), spring);
    const new = old.retarget(.{ .x = 0, .y = 0, .w = 10, .h = 80 }, ms(120), .{ .eased = .{ .duration = .fromMilliseconds(250) } });
    try std.testing.expectEqual(old.at(ms(120)), new.at(ms(120)));
    const old_velocity: [4]f32 = old.velocityAt(ms(120));
    const new_velocity: [4]f32 = new.velocityAt(ms(120));
    for (old_velocity, new_velocity) |expected, actual| try std.testing.expectApproxEqAbs(expected, actual, 1e-3);
    // The height was at rest and still is.
    try std.testing.expectEqual(@as(f32, 0), new_velocity[3]);
    try std.testing.expect(@abs(new_velocity[0]) > 100);
}

test "retargeting a transition that is not moving starts from rest" {
    const timing: Timing = .{ .eased = .{ .duration = .fromMilliseconds(100), .easing = .linear } };
    const t: Transition(f32) = .init(0, 10, ms(100), timing);

    const after_the_end = t.retarget(20, ms(500), timing);
    try std.testing.expectEqual(@as(f32, 10), after_the_end.at(ms(500)));
    try std.testing.expectEqual(@as(f32, 0), after_the_end.velocity[0]);
    try std.testing.expectApproxEqAbs(@as(f32, 15), after_the_end.at(ms(550)), 1e-4);

    const before_the_start = t.retarget(20, ms(40), timing);
    try std.testing.expectEqual(@as(f32, 0), before_the_start.at(ms(40)));
    try std.testing.expectEqual(@as(f32, 0), before_the_start.velocity[0]);

    // With nothing to carry over, the easing runs as `init` starts it.
    for (timings) |any_timing| {
        const fresh: Transition(f32) = .init(10, 20, ms(500), any_timing);
        try std.testing.expectEqual(fresh, t.retarget(20, ms(500), any_timing));
    }
}

test "retargeting twice in one instant keeps the velocity" {
    // Two events between two frames carry the same time.
    const timing: Timing = .{ .eased = .{ .duration = .fromMilliseconds(200), .easing = .ease_out } };
    const first: Transition(f32) = .init(0, 10, ms(0), timing);
    const second = first.retarget(4, ms(80), timing);
    const third = second.retarget(10, ms(80), timing);
    try std.testing.expectEqual(first.at(ms(80)), third.at(ms(80)));
    try std.testing.expectEqual(first.velocityAt(ms(80)), third.velocityAt(ms(80)));
    try std.testing.expect(third.velocityAt(ms(80))[0] > 1);
}

test "uneven frames see the same values as even ones" {
    const frame = 16_666_667;
    const retarget_frame = 20;
    const frames = 90;
    for (timings) |first_timing| {
        for (timings) |second_timing| {
            const first: Transition(Color) = .init(.rgb(0x102030), .rgba(0xf0c08040), .{ .nanoseconds = 0 }, first_timing);
            const second = first.retarget(.rgb(0x00ff80), .{ .nanoseconds = retarget_frame * frame }, second_timing);

            // A display that shows every frame on time.
            var even: [frames]Color = undefined;
            for (&even, 0..) |*value, i| {
                const now: Timestamp = .{ .nanoseconds = @as(i96, @intCast(i)) * frame };
                value.* = if (i < retarget_frame) first.at(now) else second.at(now);
            }

            // One that drops frames, stalls, and catches up, and a reader
            // that asks out of order and twice.
            const uneven = [_]usize{ 0, 1, 2, 9, 10, 19, 20, 21, 44, 45, 89, 60, 3, 3, 31, 30, 88, 20, 19 };
            for (uneven) |i| {
                const now: Timestamp = .{ .nanoseconds = @as(i96, @intCast(i)) * frame };
                const value = if (i < retarget_frame) first.at(now) else second.at(now);
                try std.testing.expectEqual(even[i], value);
            }

            // Retargeting does not depend on which frames were shown either.
            const again = first.retarget(.rgb(0x00ff80), .{ .nanoseconds = retarget_frame * frame }, second_timing);
            try std.testing.expectEqual(second, again);
        }
    }
}

test "a spring sampled at uneven times follows one curve" {
    // The values at uneven times lie on the curve that fine, even sampling
    // draws: between two neighbors of the even run, never off to the side.
    const t: Transition(f32) = .init(0, 100, ms(0), .{ .spring = .{ .stiffness = 100, .damping = 50 } });
    const uneven_us = [_]i64{ 1, 333, 4_999, 5_001, 16_667, 50_123, 50_124, 250_000, 249_999, 700_001, 1_999_999 };
    for (uneven_us) |at_us| {
        const below = t.at(us(at_us - @mod(at_us, 100)));
        const above = t.at(us(at_us - @mod(at_us, 100) + 100));
        const value = t.at(us(at_us));
        // An over-damped spring from rest only ever rises.
        try std.testing.expect(value >= below);
        try std.testing.expect(value <= above);
    }
}
