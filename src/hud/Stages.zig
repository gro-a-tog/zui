//! How long each stage of one frame took, which `Window.updateMarked`
//! marks as it goes: the bodies it ran, layout, paint, and compose with
//! what follows it. A frame that runs a stage twice, as a virtual list that
//! paint found taller does, adds both runs.
//!
//! It reads the awake clock, `Io.Clock.awake`, as the meter of the
//! benchmark does (`bench/zui/Samples.zig`), and keeps whole nanoseconds,
//! as `std.Io.Duration` does.

const Stages = @This();

const std = @import("std");
const Io = std.Io;

io: Io,
/// When the stage under way began.
since: Io.Timestamp = .zero,
/// The nanoseconds of each stage of the frame under way.
ns: std.EnumArray(Stage, u64) = .initFill(0),

pub const Stage = enum { declare, layout, paint, compose };

/// Starts a frame: every stage at zero, and the first from now.
pub fn begin(stages: *Stages) void {
    stages.ns = .initFill(0);
    stages.since = .now(stages.io, .awake);
}

/// Ends the stage under way as `stage`, which takes the time since the last
/// mark, and starts the next.
pub fn mark(stages: *Stages, stage: Stage) void {
    const now: Io.Timestamp = .now(stages.io, .awake);
    const took = stages.since.durationTo(now).nanoseconds;
    stages.ns.getPtr(stage).* += @intCast(@max(took, 0));
    stages.since = now;
}

/// The nanoseconds of every stage together.
pub fn total(stages: *const Stages) u64 {
    var sum: u64 = 0;
    for (stages.ns.values) |ns| sum += ns;
    return sum;
}

const testing = std.testing;

test "each mark takes the time since the one before, and a stage marked twice adds both" {
    var stages: Stages = .{ .io = testing.io };
    stages.begin();
    stages.mark(.declare);
    stages.mark(.layout);
    // Some work, so that the clock moves on.
    var sum: u64 = 0;
    for (0..100_000) |i| {
        sum +%= i;
        std.mem.doNotOptimizeAway(sum);
    }
    stages.mark(.declare);
    stages.mark(.compose);
    try testing.expectEqual(0, stages.ns.get(.paint));
    try testing.expect(stages.ns.get(.declare) > 0);
    try testing.expectEqual(stages.ns.get(.declare) + stages.ns.get(.layout) + stages.ns.get(.compose), stages.total());

    stages.begin();
    try testing.expectEqual(0, stages.total());
}
