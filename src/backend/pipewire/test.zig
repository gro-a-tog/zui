//! Tests of the output against a real daemon: the one whose socket
//! `ZUI_TEST_PIPEWIRE` names, as a path. Without the variable each test
//! that needs a daemon is skipped, so that none reaches the daemon of
//! whoever runs them. `sound.sh` of the `verify-zui` skill starts a daemon
//! of its own for them, with a sink that plays to nothing.
//!
//! The source they play is a tone that counts what it gave and keeps what
//! the output said of it.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;
const pipewire = @import("pipewire.zig");

const Tone = struct {
    format: pipewire.Format = .{ .sample_rate = 48_000, .channel_count = 2 },
    mutex: Io.Mutex = .init,
    hertz: f32 = 440,
    /// Moments given.
    given: u64 = 0,
    /// Moments it has left to give, or null for a tone with no end.
    left: ?u64 = null,
    /// How often the output said what it heard, and the first and the
    /// last it said.
    words: u32 = 0,
    first: ?Heard = null,
    last: ?Heard = null,

    const Heard = struct { place: Io.Duration, at: Io.Timestamp };
    const Taken = struct { moments: usize, place: Io.Duration, serial: u32 };

    pub fn read(tone: *Tone, io: Io, into: []f32) Taken {
        tone.mutex.lockUncancelable(io);
        defer tone.mutex.unlock(io);
        const rate: f32 = @floatFromInt(tone.format.sample_rate);
        const place: Io.Duration = .fromNanoseconds(@divFloor(@as(i96, tone.given) * std.time.ns_per_s, tone.format.sample_rate));
        var moments = into.len / tone.format.channel_count;
        if (tone.left) |left| moments = @min(moments, left);
        for (0..moments) |moment| {
            const turn = @as(f32, @floatFromInt((tone.given + moment) % tone.format.sample_rate)) / rate;
            const level = 0.25 * @sin(2 * std.math.pi * tone.hertz * turn);
            for (into[moment * tone.format.channel_count ..][0..tone.format.channel_count]) |*sample| sample.* = level;
        }
        tone.given += moments;
        if (tone.left) |*left| left.* -= moments;
        return .{ .moments = moments, .place = place, .serial = 0 };
    }

    pub fn noteHeard(tone: *Tone, io: Io, serial: u32, place: Io.Duration, at: Io.Timestamp) void {
        _ = serial;
        tone.mutex.lockUncancelable(io);
        defer tone.mutex.unlock(io);
        if (tone.first == null) tone.first = .{ .place = place, .at = at };
        tone.last = .{ .place = place, .at = at };
        tone.words += 1;
    }

    fn snapshot(tone: *Tone, io: Io) Tone {
        tone.mutex.lockUncancelable(io);
        defer tone.mutex.unlock(io);
        return tone.*;
    }
};

const Output = pipewire.Output(Tone);

fn remote() error{SkipZigTest}![]const u8 {
    return testing.environ.getPosix("ZUI_TEST_PIPEWIRE") orelse error.SkipZigTest;
}

fn sleep(io: Io, milliseconds: i64) void {
    io.sleep(.fromMilliseconds(milliseconds), .awake) catch {};
}

/// Waits until the output said `count` more times what it heard, for five
/// seconds at most.
fn expectWords(io: Io, tone: *Tone, count: u32) !void {
    const from = tone.snapshot(io).words;
    for (0..500) |_| {
        if (tone.snapshot(io).words >= from + count) return;
        sleep(io, 10);
    }
    return error.TestExpectedWords;
}

test "an output with no daemon fails and frees what it made" {
    var tone: Tone = .{};
    try testing.expectError(error.ConnectionRefused, Output.create(testing.allocator, testing.io, &tone, .{ .remote = "/nonexistent/zui-verify-no-pipewire" }));
}

test "an output plays its source and says when each part of it is heard" {
    const io = testing.io;
    var tone: Tone = .{};
    const output = try Output.create(testing.allocator, io, &tone, .{ .remote = try remote(), .title = "a tone of 440 Hz" });
    defer output.destroy();

    // Silent, it asks for nothing.
    sleep(io, 300);
    try testing.expectEqual(0, output.cycles.load(.monotonic));
    try testing.expectEqual(0, tone.snapshot(io).given);

    output.set(.playing);
    try expectWords(io, &tone, 40);
    const now = Io.Clock.awake.now(io);
    const said = tone.snapshot(io);
    // What it read last is heard within half a second of now, not in the
    // past by more than a cycle.
    const ahead = now.durationTo(said.last.?.at).toMilliseconds();
    try testing.expect(ahead > -100 and ahead < 500);
    // The places it read lie as far apart as the times they are heard at:
    // the sound plays at its own rate.
    const places = said.last.?.place.nanoseconds - said.first.?.place.nanoseconds;
    const times = said.first.?.at.durationTo(said.last.?.at).nanoseconds;
    try testing.expect(places > 300 * std.time.ns_per_ms);
    errdefer std.debug.print("{d} ms of sound were heard over {d} ms\n", .{ @divFloor(places, std.time.ns_per_ms), @divFloor(times, std.time.ns_per_ms) });
    try testing.expect(@abs(places - times) < 10 * std.time.ns_per_ms);
    try testing.expect(!output.isLost());

    // Silent again, it asks for nothing more.
    output.set(.silent);
    sleep(io, 200);
    const cycles = output.cycles.load(.monotonic);
    const given = tone.snapshot(io).given;
    sleep(io, 300);
    try testing.expectEqual(cycles, output.cycles.load(.monotonic));
    try testing.expectEqual(given, tone.snapshot(io).given);

    // And goes on from where its source is, also after a flush.
    output.flush();
    output.set(.playing);
    try expectWords(io, &tone, 10);
    try testing.expect(tone.snapshot(io).given > given);
}

test "an output that ends plays the last of its source, falls silent, and plays again" {
    const io = testing.io;
    var tone: Tone = .{ .hertz = 880 };
    const output = try Output.create(testing.allocator, io, &tone, .{ .remote = try remote(), .title = "a tone of 880 Hz" });
    defer output.destroy();
    output.set(.playing);
    try expectWords(io, &tone, 10);

    // Half a second is left.
    {
        tone.mutex.lockUncancelable(io);
        defer tone.mutex.unlock(io);
        tone.left = 24_000;
    }
    const given = tone.snapshot(io).given;
    output.set(.ending);
    for (0..500) |_| {
        if (output.drains.load(.monotonic) == 1) break;
        sleep(io, 10);
    }
    try testing.expectEqual(1, output.drains.load(.monotonic));
    try testing.expectEqual(given + 24_000, tone.snapshot(io).given);
    sleep(io, 100);
    const cycles = output.cycles.load(.monotonic);
    sleep(io, 300);
    try testing.expectEqual(cycles, output.cycles.load(.monotonic));

    {
        tone.mutex.lockUncancelable(io);
        defer tone.mutex.unlock(io);
        tone.left = null;
    }
    output.set(.playing);
    try expectWords(io, &tone, 10);
    try testing.expectEqual(1, output.drains.load(.monotonic));
}

test "an output told to end when its source has nothing left plays again" {
    const io = testing.io;
    var tone: Tone = .{ .hertz = 660 };
    const output = try Output.create(testing.allocator, io, &tone, .{ .remote = try remote(), .title = "a tone of 660 Hz" });
    defer output.destroy();
    output.set(.playing);
    try expectWords(io, &tone, 10);

    // The source runs out before the output hears of the end, as the
    // sound of a file does, which an output reads ahead of the pictures.
    {
        tone.mutex.lockUncancelable(io);
        defer tone.mutex.unlock(io);
        tone.left = 0;
    }
    sleep(io, 100);
    output.set(.ending);
    for (0..500) |_| {
        if (output.drains.load(.monotonic) != 0) break;
        sleep(io, 10);
    }
    try testing.expect(output.drains.load(.monotonic) != 0);
    const given = tone.snapshot(io).given;

    // As a player that plays its file again: it stops the flow, drops what
    // the output held, and starts the flow.
    {
        tone.mutex.lockUncancelable(io);
        defer tone.mutex.unlock(io);
        tone.left = null;
    }
    output.set(.silent);
    output.flush();
    output.set(.playing);
    try expectWords(io, &tone, 10);
    try testing.expect(tone.snapshot(io).given > given);
}
