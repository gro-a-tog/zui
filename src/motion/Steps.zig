//! A stepped easing, as CSS defines `steps()`: the change happens in jumps
//! of equal size at equal intervals, and holds still between them.
//!
//! Modelled on `std.Io.Duration`: a plain value with its named constants
//! declared on the type.

const std = @import("std");
const assert = std.debug.assert;
const Steps = @This();

/// How many intervals the time divides into. At least 1, and at least 2
/// when `jump` is `none`.
count: u32,
jump: Jump = .end,

/// Where the jumps fall.
pub const Jump = enum {
    /// The first jump comes as the time starts, so the last interval holds
    /// the end value.
    start,
    /// The last jump comes as the time ends, so the first interval holds the
    /// start value.
    end,
    /// No jump at either end. The first interval holds the start value and
    /// the last one holds the end value, with one jump fewer between them.
    none,
    /// A jump at both ends, so neither the start value nor the end value is
    /// held, with one jump more.
    both,
};

/// The whole change at once, as the time starts. CSS calls it `step-start`.
pub const start: Steps = .{ .count = 1, .jump = .start };
/// The whole change at once, as the time ends. CSS calls it `step-end`.
pub const end: Steps = .{ .count = 1, .jump = .end };

/// The change that has happened when `progress` of the time has passed. It
/// is 0 at and before 0, and 1 at and after 1.
///
/// CSS gives a jump at the start its first step at 0 already. Here 0 is
/// still the start value, so that every easing starts where the value was,
/// and the first step comes right after.
pub fn at(steps: Steps, progress: f32) f32 {
    assert(steps.count >= 1);
    if (progress <= 0) return 0;
    if (progress >= 1) return 1;
    const count: f32 = @floatFromInt(steps.count);
    const jumps = switch (steps.jump) {
        .start, .end => count,
        .none => count - 1,
        .both => count + 1,
    };
    assert(jumps >= 1);
    const passed = @floor(progress * count) + @as(f32, switch (steps.jump) {
        .start, .both => 1,
        .end, .none => 0,
    });
    return @min(passed, jumps) / jumps;
}

test at {
    const quarter = 1.0 / 4.0;
    const cases = [_]struct { steps: Steps, progress: f32, expected: f32 }{
        .{ .steps = .{ .count = 4 }, .progress = 0.1, .expected = 0 },
        .{ .steps = .{ .count = 4 }, .progress = 0.3, .expected = quarter },
        .{ .steps = .{ .count = 4 }, .progress = 0.5, .expected = 2 * quarter },
        .{ .steps = .{ .count = 4 }, .progress = 0.99, .expected = 3 * quarter },
        .{ .steps = .{ .count = 4, .jump = .start }, .progress = 0.1, .expected = quarter },
        .{ .steps = .{ .count = 4, .jump = .start }, .progress = 0.3, .expected = 2 * quarter },
        .{ .steps = .{ .count = 4, .jump = .start }, .progress = 0.99, .expected = 1 },
        .{ .steps = .{ .count = 4, .jump = .none }, .progress = 0.1, .expected = 0 },
        .{ .steps = .{ .count = 4, .jump = .none }, .progress = 0.3, .expected = 1.0 / 3.0 },
        .{ .steps = .{ .count = 4, .jump = .none }, .progress = 0.99, .expected = 1 },
        .{ .steps = .{ .count = 4, .jump = .both }, .progress = 0.1, .expected = 1.0 / 5.0 },
        .{ .steps = .{ .count = 4, .jump = .both }, .progress = 0.3, .expected = 2.0 / 5.0 },
        .{ .steps = .{ .count = 4, .jump = .both }, .progress = 0.99, .expected = 4.0 / 5.0 },
        .{ .steps = start, .progress = 0.01, .expected = 1 },
        .{ .steps = end, .progress = 0.99, .expected = 0 },
    };
    for (cases) |case| {
        try std.testing.expectApproxEqAbs(case.expected, case.steps.at(case.progress), 1e-6);
    }
}

test "steps start at 0 and end at 1" {
    for ([_]Jump{ .start, .end, .none, .both }) |jump| {
        const steps: Steps = .{ .count = 3, .jump = jump };
        try std.testing.expectEqual(@as(f32, 0), steps.at(0));
        try std.testing.expectEqual(@as(f32, 1), steps.at(1));
    }
}

test "many steps stay within 0 and 1" {
    // Here `progress * count` rounds up to the count itself.
    const steps: Steps = .{ .count = 10_000_000, .jump = .none };
    try std.testing.expect(steps.at(0.99999994) <= 1);
}
