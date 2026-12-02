//! The instructions per frame that each scene of the benchmark cost when a
//! commit last accepted its cost, as `bench/baseline.zon` holds them, and
//! the check of a run against them.
//!
//! The file is ZON, which `std.zon.parse.fromSlice` reads and
//! `std.zon.stringify.serialize` writes, one scene to a line, so accepting
//! a cost shows in a diff as the lines of the scenes it moved.

const Baseline = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// The compiler that built the program which measured the counts. Another
/// compiler can emit other instructions for the same source.
zig_version: []const u8,
/// The CPU model the program was built for, which picks its instructions
/// as well.
cpu: []const u8,
scenes: []const Scene,

pub const Scene = struct {
    name: []const u8,
    instructions_per_frame: u64,
};

/// A baseline that names no scene, for a run with no file to compare with.
pub const empty: Baseline = .{ .zig_version = "", .cpu = "", .scenes = &.{} };

/// How much more, in percent, a scene may cost than its baseline before the
/// check fails.
///
/// A hundred runs of every scene, each in a process of its own, at a load
/// average of 23 to 32, gave each scene the same median to the instruction,
/// and five runs at 17 moved one median by one instruction
/// (`.audit/probes/speed-guard/README.md`). A frame takes the same path
/// through the same code each time, the counter leaves out what the kernel
/// does, and a check reads no clock. One instruction of the smallest scene,
/// a turn of the wheel at about 1,900, is 0.05%, and a tenth of a percent is
/// the least that stays clear of it in every scene. It lets no more cost than
/// that in without a change to the baseline.
pub const tolerance_percent = 0.1;

pub const ParseError = error{ OutOfMemory, ParseZon };

/// Reads a baseline from ZON. Its strings and its list of scenes are
/// allocated in `arena`, and `gpa` is for scratch.
pub fn parse(gpa: Allocator, arena: Allocator, source: [:0]const u8, diagnostics: *std.zon.parse.Diagnostics) ParseError!Baseline {
    return std.zon.parse.fromSlice(Baseline, .{ .gpa = gpa, .arena = arena, .source = source, .diagnostics = diagnostics });
}

/// Writes the baseline as ZON, as `parse` reads it.
pub fn write(baseline: Baseline, writer: *Writer) Writer.Error!void {
    try std.zon.stringify.serialize(baseline, .{}, writer);
    try writer.writeByte('\n');
}

/// The baseline's count for the scene named `name`, when it has one.
pub fn find(baseline: Baseline, name: []const u8) ?u64 {
    for (baseline.scenes) |scene| {
        if (std.mem.eql(u8, scene.name, name)) return scene.instructions_per_frame;
    }
    return null;
}

/// The baseline with each scene it names at the lower of its own count and
/// the count of `now`, so that recording what a change gained writes in no
/// cost that the change, or one before it, added under the tolerance. A
/// scene the run did not measure keeps its count, and a scene the baseline
/// does not name stays out, since neither is a gain. The list of scenes is
/// allocated with `allocator`, as `std.mem.concat` allocates its result.
/// When `now` was measured by a program another compiler built or one built
/// for another CPU, its counts do not compare with the baseline's, and this
/// returns `error.Incomparable`.
pub fn gains(baseline: Baseline, now: Baseline, allocator: Allocator) error{ OutOfMemory, Incomparable }!Baseline {
    if (!std.mem.eql(u8, baseline.zig_version, now.zig_version) or !std.mem.eql(u8, baseline.cpu, now.cpu)) return error.Incomparable;
    const scenes = try allocator.alloc(Scene, baseline.scenes.len);
    for (scenes, baseline.scenes) |*kept, scene| {
        const count = now.find(scene.name) orelse scene.instructions_per_frame;
        kept.* = .{ .name = scene.name, .instructions_per_frame = @min(scene.instructions_per_frame, count) };
    }
    return .{ .zig_version = baseline.zig_version, .cpu = baseline.cpu, .scenes = scenes };
}

/// By how much `now` differs from `before`, in percent of `before`.
pub fn changePercent(before: u64, now: u64) f64 {
    if (before == 0) return if (now == 0) 0 else std.math.inf(f64);
    const ratio = @as(f64, @floatFromInt(now)) / @as(f64, @floatFromInt(before));
    return (ratio - 1) * 100;
}

/// Whether `now` costs more than `before` by more than the tolerance.
pub fn isOver(before: u64, now: u64) bool {
    return changePercent(before, now) > tolerance_percent;
}

/// What a check found.
pub const Verdict = struct {
    /// Scenes that cost more than their baseline by more than the
    /// tolerance.
    over: usize = 0,
    /// Scenes the run measured and the baseline does not name.
    new: usize = 0,
    /// Scenes the baseline names and the run did not measure.
    gone: usize = 0,
    /// Scenes that cost less than their baseline by more than the
    /// tolerance. They pass, and until the baseline records them, a later
    /// change can spend what they gained without failing the check.
    cheaper: usize = 0,

    pub fn isPass(verdict: Verdict) bool {
        return verdict.over + verdict.new + verdict.gone == 0;
    }
};

/// Checks the counts of a run, `now`, against `baseline`.
///
/// It writes a line to `out` for every scene, with its baseline, its count
/// now and the change, and a line to `failures` for every scene that fails
/// the check, with the same three numbers. A scene fails when it costs
/// more than the tolerance allows, when the baseline does not name it, and
/// when the baseline names it and the run did not measure it.
pub fn check(baseline: Baseline, now: Baseline, out: *Writer, failures: *Writer) Writer.Error!Verdict {
    var verdict: Verdict = .{};
    try out.print("{s: <28} {s: >10} {s: >10} {s: >9}\n", .{ "scene", "baseline", "now", "change" });
    for (now.scenes) |scene| {
        const count = scene.instructions_per_frame;
        const before = baseline.find(scene.name) orelse {
            verdict.new += 1;
            try out.print("{s: <28} {s: >10} {d: >10} {s: >9}\n", .{ scene.name, "-", count, "new" });
            try failures.print("  {s}: {d} instructions per frame, and the baseline does not name it\n", .{ scene.name, count });
            continue;
        };
        var text: [32]u8 = undefined;
        const change = percentText(&text, changePercent(before, count));
        try out.print("{s: <28} {d: >10} {d: >10} {s: >9}\n", .{ scene.name, before, count, change });
        if (isOver(count, before)) verdict.cheaper += 1;
        if (isOver(before, count)) {
            verdict.over += 1;
            try failures.print("  {s}: {d} instructions per frame against a baseline of {d}, {s}\n", .{ scene.name, count, before, change });
        }
    }
    for (baseline.scenes) |scene| {
        if (now.find(scene.name) != null) continue;
        verdict.gone += 1;
        try out.print("{s: <28} {d: >10} {s: >10} {s: >9}\n", .{ scene.name, scene.instructions_per_frame, "-", "gone" });
        try failures.print("  {s}: a baseline of {d} instructions per frame, and the run did not measure it\n", .{ scene.name, scene.instructions_per_frame });
    }
    if (baseline.scenes.len != 0 and !(std.mem.eql(u8, baseline.zig_version, now.zig_version) and std.mem.eql(u8, baseline.cpu, now.cpu))) {
        try out.print("The baseline was measured by a program that zig {s} built for {s}, and this run by one that zig {s} built for {s}. Another compiler or CPU emits other instructions, which moves every scene a little.\n", .{
            baseline.zig_version, baseline.cpu, now.zig_version, now.cpu,
        });
    }
    return verdict;
}

/// A change in percent with its sign, as the check shows it.
fn percentText(buffer: []u8, change: f64) []const u8 {
    return std.mem.print(buffer, "{s}{d:.2}%", .{ if (change >= 0) "+" else "", change }) catch "huge";
}

const testing = std.testing;

fn scenesOf(counts: []const u64, names: []const []const u8, buffer: []Scene) []const Scene {
    for (buffer[0..counts.len], counts, names) |*scene, count, name| scene.* = .{ .name = name, .instructions_per_frame = count };
    return buffer[0..counts.len];
}

test "a run within the tolerance of its baseline passes, and the table names every scene" {
    const names: []const []const u8 = &.{ "grid small rebuild styled", "table past" };
    var before: [2]Scene = undefined;
    var now: [2]Scene = undefined;
    const baseline: Baseline = .{ .zig_version = "1", .cpu = "x", .scenes = scenesOf(&.{ 100_000, 2_000 }, names, &before) };
    // 0.1% more for the grid, and less for the table.
    const run: Baseline = .{ .zig_version = "1", .cpu = "x", .scenes = scenesOf(&.{ 100_100, 1_000 }, names, &now) };

    var out_buffer: [1024]u8 = undefined;
    var out: Writer = .fixed(&out_buffer);
    var failures_buffer: [1024]u8 = undefined;
    var failures: Writer = .fixed(&failures_buffer);
    const verdict = try check(baseline, run, &out, &failures);
    try testing.expect(verdict.isPass());
    try testing.expectEqual(1, verdict.cheaper);
    try testing.expectEqualStrings("", failures.buffered());
    try testing.expectStringEndsWith(out.buffered(),
        \\grid small rebuild styled        100000     100100    +0.10%
        \\table past                         2000       1000   -50.00%
        \\
    );
}

test "a scene over the tolerance fails, and the failure names it with its baseline, its count and the change" {
    const names: []const []const u8 = &.{ "grid large one-cell plain", "grid large scroll plain" };
    var before: [2]Scene = undefined;
    var now: [2]Scene = undefined;
    const baseline: Baseline = .{ .zig_version = "1", .cpu = "x", .scenes = scenesOf(&.{ 10_000, 10_000 }, names, &before) };
    const run: Baseline = .{ .zig_version = "1", .cpu = "x", .scenes = scenesOf(&.{ 10_011, 10_010 }, names, &now) };

    var out_buffer: [1024]u8 = undefined;
    var out: Writer = .fixed(&out_buffer);
    var failures_buffer: [1024]u8 = undefined;
    var failures: Writer = .fixed(&failures_buffer);
    const verdict = try check(baseline, run, &out, &failures);
    try testing.expect(!verdict.isPass());
    try testing.expectEqual(1, verdict.over);
    // A tenth of a percent more is the most that passes.
    try testing.expectEqualStrings("  grid large one-cell plain: 10011 instructions per frame against a baseline of 10000, +0.11%\n", failures.buffered());
}

test "a scene the baseline lacks fails, and so does one the run left out" {
    var before: [1]Scene = undefined;
    var now: [1]Scene = undefined;
    const baseline: Baseline = .{ .zig_version = "1", .cpu = "x", .scenes = scenesOf(&.{1_000}, &.{"table inside"}, &before) };
    const run: Baseline = .{ .zig_version = "1", .cpu = "x", .scenes = scenesOf(&.{1_000}, &.{"table outside"}, &now) };

    var out_buffer: [1024]u8 = undefined;
    var out: Writer = .fixed(&out_buffer);
    var failures_buffer: [1024]u8 = undefined;
    var failures: Writer = .fixed(&failures_buffer);
    const verdict = try check(baseline, run, &out, &failures);
    try testing.expectEqual(Verdict{ .over = 0, .new = 1, .gone = 1 }, verdict);
    try testing.expectEqualStrings(
        \\  table outside: 1000 instructions per frame, and the baseline does not name it
        \\  table inside: a baseline of 1000 instructions per frame, and the run did not measure it
        \\
    , failures.buffered());
}

test "a run from another compiler says so under the table" {
    var before: [1]Scene = undefined;
    var now: [1]Scene = undefined;
    const baseline: Baseline = .{ .zig_version = "1", .cpu = "znver2", .scenes = scenesOf(&.{1_000}, &.{"table inside"}, &before) };
    const run: Baseline = .{ .zig_version = "2", .cpu = "znver2", .scenes = scenesOf(&.{1_000}, &.{"table inside"}, &now) };

    var out_buffer: [1024]u8 = undefined;
    var out: Writer = .fixed(&out_buffer);
    var discard_buffer: [64]u8 = undefined;
    var failures: Writer = .fixed(&discard_buffer);
    try testing.expect((try check(baseline, run, &out, &failures)).isPass());
    try testing.expect(std.mem.find(u8, out.buffered(), "zig 1 built for znver2, and this run by one that zig 2 built for znver2") != null);
}

test "a baseline reads back as it was written" {
    var scenes: [2]Scene = undefined;
    const baseline: Baseline = .{
        .zig_version = "0.18.0-dev.1375+c37d733de",
        .cpu = "znver2",
        .scenes = scenesOf(&.{ 1_234_567, 89 }, &.{ "grid small text styled", "table inside" }, &scenes),
    };
    var buffer: [1024]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try baseline.write(&writer);
    try writer.writeByte(0);
    const written = writer.buffered();

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const read = try parse(testing.allocator, arena.allocator(), written[0 .. written.len - 1 :0], &diagnostics);
    try testing.expectEqualDeep(baseline, read);
}

test "a change is a percent of the baseline" {
    try testing.expectEqual(0, changePercent(0, 0));
    try testing.expect(isOver(0, 1));
    try testing.expectEqual(50, changePercent(1_000, 1_500));
    try testing.expect(!isOver(1_000, 1_001));
    try testing.expect(isOver(1_000, 1_002));
    try testing.expect(!isOver(1_000, 1));
}

test "gains keeps each scene at its lower count, and writes in no cost added under the tolerance" {
    const names: []const []const u8 = &.{ "paragraph cold", "sheet apply", "table past" };
    var before: [3]Scene = undefined;
    var now: [2]Scene = undefined;
    const baseline: Baseline = .{ .zig_version = "1", .cpu = "x", .scenes = scenesOf(&.{ 100_000, 2_000, 500 }, names, &before) };
    // The paragraph costs 0.09% more, under the tolerance, the sheet costs
    // half, and the run measured no table.
    const run: Baseline = .{ .zig_version = "1", .cpu = "x", .scenes = scenesOf(&.{ 100_090, 1_000 }, names[0..2], &now) };

    const kept = try baseline.gains(run, testing.allocator);
    defer testing.allocator.free(kept.scenes);
    try testing.expectEqual(3, kept.scenes.len);
    try testing.expectEqual(100_000, kept.find("paragraph cold").?);
    try testing.expectEqual(1_000, kept.find("sheet apply").?);
    try testing.expectEqual(500, kept.find("table past").?);

    const other: Baseline = .{ .zig_version = "2", .cpu = "x", .scenes = run.scenes };
    try testing.expectError(error.Incomparable, baseline.gains(other, testing.allocator));
}
