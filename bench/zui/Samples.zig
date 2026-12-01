//! The samples of one kind of frame: how long each took, and how many
//! instructions each retired when a counter was open.
//!
//! The lists are `std.ArrayList`s, unmanaged, and a run reserves their
//! capacity before the frames it times, so taking a sample allocates
//! nothing.

const Samples = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Counter = @import("Counter.zig");

ns: std.ArrayList(u64) = .empty,
instructions: std.ArrayList(u64) = .empty,

/// One frame's time, and its instructions when a counter was open.
pub const Sample = struct {
    ns: u64,
    instructions: ?u64,
};

pub fn deinit(samples: *Samples, gpa: Allocator) void {
    samples.ns.deinit(gpa);
    samples.instructions.deinit(gpa);
    samples.* = undefined;
}

pub fn ensureTotalCapacity(samples: *Samples, gpa: Allocator, count: usize) Allocator.Error!void {
    try samples.ns.ensureTotalCapacity(gpa, count);
    try samples.instructions.ensureTotalCapacity(gpa, count);
}

/// Adds a sample. Either every sample has a count of instructions or none
/// has.
pub fn append(samples: *Samples, gpa: Allocator, sample: Sample) Allocator.Error!void {
    try samples.ns.append(gpa, sample.ns);
    if (sample.instructions) |count| try samples.instructions.append(gpa, count);
}

/// How the times spread, which sorts them.
pub fn time(samples: *Samples) Spread {
    return .of(samples.ns.items);
}

/// How the counts of instructions spread, which sorts them, or null when
/// the samples were taken with no counter.
pub fn instructionSpread(samples: *Samples) ?Spread {
    if (samples.instructions.items.len == 0) return null;
    return .of(samples.instructions.items);
}

/// The median, the 10th and 90th percentiles, and the least and most of a
/// list of samples.
pub const Spread = struct {
    median: u64,
    p10: u64,
    p90: u64,
    min: u64,
    max: u64,

    /// Sorts `values`, which must not be empty, and reads their spread.
    pub fn of(values: []u64) Spread {
        std.mem.sort(u64, values, {}, std.sort.asc(u64));
        return .{
            .median = percentile(values, 50),
            .p10 = percentile(values, 10),
            .p90 = percentile(values, 90),
            .min = values[0],
            .max = values[values.len - 1],
        };
    }
};

/// The sample below which `percent` of the sorted samples fall, as the gpui
/// side computes it.
pub fn percentile(sorted: []const u64, percent: usize) u64 {
    return sorted[@max(std.math.divCeil(usize, sorted.len * percent, 100) catch unreachable, 1) - 1];
}

/// Reads the clock, the counter when one is open, or both, around a frame.
///
/// The counter is read outside the clock's readings, so the time leaves
/// out the two system calls that read it, and the count holds the clock's
/// readings instead. Those are the kernel's vDSO code: they change with the
/// kernel, and they take one of two paths ten instructions apart, the
/// longer about once in 1,500 runs. So `init` counts an empty sample and
/// every count leaves that out, and a meter for a check of instructions
/// reads no clock at all.
pub const Meter = struct {
    io: Io,
    counter: ?Counter,
    is_timed: bool,
    /// The instructions of an empty sample: the readings of the clock and
    /// the edges of the counter's.
    overhead: u64 = 0,

    pub const Options = struct {
        /// Whether a sample reads the clock. A sample that does not has a
        /// time of 0.
        is_timed: bool = true,
    };

    pub const Mark = struct {
        instructions: u64,
        time: ?Io.Timestamp,
    };

    /// Takes empty samples and keeps the fewest instructions any of them
    /// counted as the overhead.
    pub fn init(io: Io, counter: ?Counter, options: Options) Counter.ReadError!Meter {
        var meter: Meter = .{ .io = io, .counter = counter, .is_timed = options.is_timed };
        if (counter == null) return meter;
        var fewest: u64 = std.math.maxInt(u64);
        for (0..16) |_| fewest = @min(fewest, (try meter.stop(try meter.start())).instructions.?);
        meter.overhead = fewest;
        return meter;
    }

    pub fn start(meter: Meter) Counter.ReadError!Mark {
        const instructions = if (meter.counter) |counter| try counter.read() else 0;
        return .{ .instructions = instructions, .time = if (meter.is_timed) Io.Clock.awake.now(meter.io) else null };
    }

    pub fn stop(meter: Meter, mark: Mark) Counter.ReadError!Sample {
        const ns: u64 = if (mark.time) |started| @intCast(started.durationTo(Io.Clock.awake.now(meter.io)).toNanoseconds()) else 0;
        const instructions = if (meter.counter) |counter| ((try counter.read()) - mark.instructions) -| meter.overhead else null;
        return .{ .ns = ns, .instructions = instructions };
    }
};

test percentile {
    const sorted: [10]u64 = .{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 };
    try std.testing.expectEqual(5, percentile(&sorted, 50));
    try std.testing.expectEqual(1, percentile(&sorted, 10));
    try std.testing.expectEqual(9, percentile(&sorted, 90));
    try std.testing.expectEqual(1, percentile(&sorted, 0));
}

test "samples without a counter have a time and no count of instructions" {
    const gpa = std.testing.allocator;
    var samples: Samples = .{};
    defer samples.deinit(gpa);
    for ([_]u64{ 30, 10, 20 }) |ns| try samples.append(gpa, .{ .ns = ns, .instructions = null });
    try std.testing.expectEqual(Spread{ .median = 20, .p10 = 10, .p90 = 30, .min = 10, .max = 30 }, samples.time());
    try std.testing.expectEqual(null, samples.instructionSpread());
}

test "samples with a counter spread their counts apart from their times" {
    const gpa = std.testing.allocator;
    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, 3);
    try samples.append(gpa, .{ .ns = 5, .instructions = 900 });
    try samples.append(gpa, .{ .ns = 7, .instructions = 1000 });
    try samples.append(gpa, .{ .ns = 6, .instructions = 1100 });
    try std.testing.expectEqual(6, samples.time().median);
    try std.testing.expectEqual(Spread{ .median = 1000, .p10 = 900, .p90 = 1100, .min = 900, .max = 1100 }, samples.instructionSpread().?);
}
