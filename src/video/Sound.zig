//! The sound of a video, as an output takes it: samples of 32-bit floats,
//! channel after channel for each moment, at the rate and with the
//! channels the output asked for, each with its place in the file.
//!
//! A `Sound` is where the player's part ends and an output's begins: the
//! decoding task writes what FFmpeg decoded and resampled, an output's
//! thread reads it, and the output says when what it read reaches the
//! speaker (`noteHeard`). The player then puts its clock where the sound
//! is, so that the picture follows the sound.
//!
//! The output of a build with `-Dvideo` is PipeWire's
//! (`src/backend/pipewire/pipewire.zig`), which the player makes when its
//! sound first flows. Anything else that reads a `Sound` as that output
//! does is an output too: a test stands in for one so.
//!
//! An output reads on a thread of its own, the one its library calls it
//! on, and must not wait there. `read` takes a lock that the decoding
//! task holds only while it copies samples, and returns what there is: no
//! samples while the player is paused, plays at another rate than the
//! file's, or has decoded no further. The output fills the rest with
//! silence.
//!
//! The player's volume is a gain that `read` multiplies each sample by,
//! so it is the same whatever the output is, and the system's mixer keeps
//! a volume of its own for the stream. A change of the gain is spread
//! over a hundredth of a second of samples, since a step in a wave is a
//! click.
//!
//! An output through ALSA would take a `snd_pcm_t` opened on `default`
//! with `SND_PCM_FORMAT_FLOAT_LE`, written from a thread of zui's own that
//! waits in `snd_pcm_wait`, calls `read`, then `snd_pcm_writei`, and
//! `noteHeard` at now plus `snd_pcm_delay`. On a desktop with PipeWire the
//! `default` device is PipeWire's plug-in, so the sound would reach the
//! same mixer by one more hop.
//!
//! Its ring under a lock follows `TypeErasedQueue` of std/Io.zig, without
//! the waiting: a reader that finds the ring empty takes nothing, and a
//! writer that finds it full drops the oldest samples, since sound that
//! nobody took in two seconds is sound nobody will hear.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Wake = @import("../input/Wake.zig");
const Sound = @This();

format: Format,
/// What the system's mixer shows the sound as. The strings are the
/// sound's own.
label: Label = .{},
mutex: Io.Mutex = .init,
/// The ring: whole moments, `format.channel_count` samples each.
samples: []f32,
start: usize = 0,
len: usize = 0,
/// The place in the file of the first moment in the ring.
place: Io.Duration = .zero,
/// The place sought, before which no sound is kept.
from: Io.Duration = .zero,
/// Changes with each `reset`, so that word of sound read before a seek
/// moves no clock after it.
serial: u32 = 0,
/// Whether the player plays at the file's own rate, so that a reader gets
/// samples.
is_flowing: bool = false,
/// What an output said last of the sound it played, until the player
/// takes it.
heard: ?Heard = null,
/// Moments that were written and never read.
dropped: u64 = 0,
/// Reads that found less sound than the output asked for while the sound
/// flowed and the file had more to give: the output played silence where
/// the file has sound.
starved: u64 = 0,
/// Whether the file has no sound after what the ring holds.
is_ended: bool = false,
/// What `read` multiplies each sample by: the player's volume, or zero
/// while it is muted.
gain: f32 = 1,
/// The gain of the last sample read, which the next read starts from.
gain_read: f32 = 1,
/// What the next word of an output wakes, once.
waker: ?Waker = null,
/// Whether the next sound read does not follow the last: a seek, a full
/// ring or a start of the flow further on dropped what lay between.
is_broken: bool = false,

pub const Format = struct {
    /// Moments in each second.
    sample_rate: u32 = 48_000,
    channel_count: u8 = 2,
};

/// What the system's mixer shows a sound as, beside the name of the
/// program, which the output's library reads from the process.
pub const Label = struct {
    /// What plays, such as a file's name.
    title: ?[]const u8 = null,
    /// The application's id, as its desktop file names it.
    app_id: ?[]const u8 = null,
    /// The socket of the sound daemon, as a name in the runtime directory
    /// or a whole path. Null is the session's.
    remote: ?[]const u8 = null,
};

/// The sound of `place` reached the speaker at `at`.
pub const Heard = struct {
    place: Io.Duration,
    at: Io.Timestamp,
};

/// What an output's first word of the sound it plays wakes: the window
/// of the player, whose pictures wait for that word.
pub const Waker = struct {
    wake: *Wake,
    token: Wake.Token,
};

/// What `read` took.
pub const Taken = struct {
    /// How many moments, each `format.channel_count` samples.
    moments: usize,
    /// The place in the file of the first.
    place: Io.Duration,
    /// For `noteHeard`.
    serial: u32,
};

/// How much sound the ring holds.
pub const capacity: Io.Duration = .fromSeconds(2);

/// Makes a sound with an empty ring. It copies the strings of `label`.
pub fn create(gpa: Allocator, format: Format, label: Label) Allocator.Error!*Sound {
    const sound = try gpa.create(Sound);
    errdefer gpa.destroy(sound);
    const moments: usize = @intCast(@divFloor(@as(i96, format.sample_rate) * capacity.nanoseconds, std.time.ns_per_s));
    const samples = try gpa.alloc(f32, moments * format.channel_count);
    errdefer gpa.free(samples);
    const title = try dupe(gpa, label.title);
    errdefer if (title) |string| gpa.free(string);
    const app_id = try dupe(gpa, label.app_id);
    errdefer if (app_id) |string| gpa.free(string);
    const remote = try dupe(gpa, label.remote);
    sound.* = .{ .format = format, .samples = samples, .label = .{ .title = title, .app_id = app_id, .remote = remote } };
    return sound;
}

fn dupe(gpa: Allocator, string: ?[]const u8) Allocator.Error!?[]const u8 {
    return try gpa.dupe(u8, string orelse return null);
}

pub fn destroy(sound: *Sound, gpa: Allocator) void {
    if (sound.label.title) |string| gpa.free(string);
    if (sound.label.app_id) |string| gpa.free(string);
    if (sound.label.remote) |string| gpa.free(string);
    gpa.free(sound.samples);
    gpa.destroy(sound);
}

/// How long `moments` of the sound last.
pub fn durationOf(sound: *const Sound, moments: usize) Io.Duration {
    return .fromNanoseconds(@divFloor(@as(i96, @intCast(moments)) * std.time.ns_per_s, sound.format.sample_rate));
}

/// Appends `samples`, whole moments that start at `starts` in the file.
/// The decoding task calls this. Moments before the place sought are left
/// out, and when the ring is full the oldest go.
pub fn write(sound: *Sound, io: Io, starts: Io.Duration, samples: []const f32) void {
    const channels = sound.format.channel_count;
    var rest = samples;
    var first = starts;
    if (first.nanoseconds < sound.from.nanoseconds) {
        // Rounded up, so that the first moment kept is at the place or
        // within a moment after it.
        const early: usize = @intCast(@divFloor((sound.from.nanoseconds - first.nanoseconds) * sound.format.sample_rate + std.time.ns_per_s - 1, std.time.ns_per_s));
        if (early * channels >= rest.len) return;
        rest = rest[early * channels ..];
        first = .fromNanoseconds(first.nanoseconds + sound.durationOf(early).nanoseconds);
    }
    if (rest.len > sound.samples.len) {
        const over = (rest.len - sound.samples.len) / channels;
        rest = rest[over * channels ..];
        first = .fromNanoseconds(first.nanoseconds + sound.durationOf(over).nanoseconds);
    }
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    if (sound.len == 0) sound.place = first;
    const room = sound.samples.len - sound.len;
    if (rest.len > room) {
        const over = (rest.len - room) / channels;
        sound.start = (sound.start + over * channels) % sound.samples.len;
        sound.len -= over * channels;
        sound.place = .fromNanoseconds(sound.place.nanoseconds + sound.durationOf(over).nanoseconds);
        sound.dropped += over;
        sound.is_broken = true;
    }
    const end = (sound.start + sound.len) % sound.samples.len;
    const head = @min(rest.len, sound.samples.len - end);
    @memcpy(sound.samples[end..][0..head], rest[0..head]);
    @memcpy(sound.samples[0 .. rest.len - head], rest[head..]);
    sound.len += rest.len;
}

/// Takes the oldest moments into `into`, as many as it has room for and
/// the ring holds, and none while the sound does not flow. An output's
/// thread calls this.
pub fn read(sound: *Sound, io: Io, into: []f32) Taken {
    const channels = sound.format.channel_count;
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    const taken: Taken = .{ .moments = 0, .place = sound.place, .serial = sound.serial };
    if (!sound.is_flowing) return taken;
    const asked = into.len - into.len % channels;
    const count = @min(asked, sound.len);
    if (count < asked and !sound.is_ended) sound.starved += 1;
    const head = @min(count, sound.samples.len - sound.start);
    @memcpy(into[0..head], sound.samples[sound.start..][0..head]);
    @memcpy(into[head..count], sound.samples[0 .. count - head]);
    sound.start = (sound.start + count) % sound.samples.len;
    sound.len -= count;
    const moments = count / channels;
    if (sound.gain != 1 or sound.gain_read != 1) sound.applyGain(into[0..count]);
    sound.place = .fromNanoseconds(sound.place.nanoseconds + sound.durationOf(moments).nanoseconds);
    return .{ .moments = moments, .place = taken.place, .serial = taken.serial };
}

/// Multiplies `samples`, which `read` just took, by the gain, and by what
/// lies between the gain of the last read and it over the first hundredth
/// of a second.
fn applyGain(sound: *Sound, samples: []f32) void {
    const channels = sound.format.channel_count;
    const from = sound.gain_read;
    const step = (sound.gain - from) / @as(f32, @floatFromInt(@max(sound.format.sample_rate / 100, 1)));
    var level = from;
    var at: usize = 0;
    while (at < samples.len and level != sound.gain) : (at += channels) {
        level += step;
        if ((step > 0) == (level > sound.gain)) level = sound.gain;
        for (samples[at..][0..channels]) |*sample| sample.* *= level;
    }
    sound.gain_read = level;
    if (sound.gain != 1) for (samples[at..]) |*sample| {
        sample.* *= sound.gain;
    };
}

/// Says that the file has no sound after what was written, until a seek.
/// The decoding task calls this at the end of the file.
pub fn finish(sound: *Sound, io: Io) void {
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    sound.is_ended = true;
}

/// Sets what `read` multiplies each sample by. The player calls this.
pub fn setGain(sound: *Sound, io: Io, gain: f32) void {
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    sound.gain = gain;
}

/// An output says that the sound of `place`, which a `read` with `serial`
/// returned, reaches the speaker at `at`. Threadsafe.
pub fn noteHeard(sound: *Sound, io: Io, serial: u32, place: Io.Duration, at: Io.Timestamp) void {
    const waker = waker: {
        sound.mutex.lockUncancelable(io);
        defer sound.mutex.unlock(io);
        if (serial != sound.serial) return;
        sound.heard = .{ .place = place, .at = at };
        defer sound.waker = null;
        break :waker sound.waker;
    };
    if (waker) |waits| waits.wake.post(io, waits.token);
}

/// Starts the flow at `place`: drops the sound from before it, which the
/// ring kept while nothing read it, and forgets what was heard before.
/// The first word of an output from then on wakes `waker`. Returns
/// whether the next sound read follows the last read before it, so that
/// what an output still holds of that goes with it. The player calls this
/// on the window's thread when its sound starts to flow.
pub fn startAt(sound: *Sound, io: Io, place: Io.Duration, waker: ?Waker) bool {
    const channels = sound.format.channel_count;
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    if (place.nanoseconds > sound.place.nanoseconds) {
        // Rounded down, so that the first moment kept is at the place or
        // within a moment before it.
        const early: usize = @intCast(@divFloor((place.nanoseconds - sound.place.nanoseconds) * sound.format.sample_rate, std.time.ns_per_s));
        const gone = @min(early, sound.len / channels);
        sound.start = (sound.start + gone * channels) % sound.samples.len;
        sound.len -= gone * channels;
        sound.place = .fromNanoseconds(sound.place.nanoseconds + sound.durationOf(gone).nanoseconds);
        if (gone != 0) sound.is_broken = true;
    }
    defer sound.is_broken = false;
    sound.is_flowing = true;
    // Word of a read from before, which may never have been heard, is no
    // word of this flow.
    sound.serial +%= 1;
    sound.heard = null;
    sound.waker = waker;
    return !sound.is_broken;
}

/// Empties the ring for sound from `place` on, after a seek, and stops
/// the flow, which the player starts again once it shows the picture of
/// the place. The player calls this when it is told to seek, and the
/// decoding task when it moves the file.
pub fn reset(sound: *Sound, io: Io, place: Io.Duration) void {
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    sound.start = 0;
    sound.len = 0;
    sound.place = place;
    sound.from = place;
    sound.serial +%= 1;
    sound.heard = null;
    sound.waker = null;
    sound.is_flowing = false;
    sound.is_broken = true;
    sound.is_ended = false;
}

/// Says whether readers get samples, and returns what an output said of
/// the sound it played since the last call. The player calls this on the
/// window's thread.
pub fn sync(sound: *Sound, io: Io, is_flowing: bool) ?Heard {
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    sound.is_flowing = is_flowing;
    defer sound.heard = null;
    return sound.heard;
}

/// How much sound waits in the ring.
pub fn waiting(sound: *Sound, io: Io) Io.Duration {
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    return sound.durationOf(sound.len / sound.format.channel_count);
}

const testing = std.testing;

fn stamp(milliseconds: i64) Io.Timestamp {
    return .fromNanoseconds(milliseconds * std.time.ns_per_ms);
}

test "sound comes out in the order it went in, with its place, and only while it flows" {
    const io = testing.io;
    const sound = try create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 2 }, .{});
    defer sound.destroy(testing.allocator);
    sound.write(io, .fromMilliseconds(100), &.{ 1, -1, 2, -2, 3, -3 });
    var out: [4]f32 = undefined;
    try testing.expectEqual(0, sound.read(io, &out).moments);

    try testing.expectEqual(null, sound.sync(io, true));
    const first = sound.read(io, &out);
    try testing.expectEqual(2, first.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(100), first.place);
    try testing.expectEqualSlices(f32, &.{ 1, -1, 2, -2 }, &out);
    sound.write(io, .fromMilliseconds(103), &.{ 4, -4 });
    const second = sound.read(io, &out);
    try testing.expectEqual(2, second.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(102), second.place);
    try testing.expectEqualSlices(f32, &.{ 3, -3, 4, -4 }, &out);
    try testing.expectEqual(0, sound.read(io, &out).moments);
}

test "a full ring drops the oldest sound" {
    const io = testing.io;
    const sound = try create(testing.allocator, .{ .sample_rate = 4, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    // Two seconds of four moments each.
    try testing.expectEqual(8, sound.samples.len);
    _ = sound.sync(io, true);
    sound.write(io, .zero, &.{ 0, 1, 2, 3, 4, 5 });
    sound.write(io, .fromMilliseconds(1500), &.{ 6, 7, 8, 9 });
    try testing.expectEqual(2, sound.dropped);
    var out: [8]f32 = undefined;
    const taken = sound.read(io, &out);
    try testing.expectEqual(8, taken.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(500), taken.place);
    try testing.expectEqualSlices(f32, &.{ 2, 3, 4, 5, 6, 7, 8, 9 }, &out);
}

test "a seek empties the ring, keeps out sound from before the place sought, and forgets what was heard" {
    const io = testing.io;
    const sound = try create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    _ = sound.sync(io, true);
    sound.write(io, .zero, &.{ 1, 2, 3 });
    var out: [8]f32 = undefined;
    const before = sound.read(io, out[0..1]);
    sound.reset(io, .fromMilliseconds(500));
    // The output played what it read before the seek.
    sound.noteHeard(io, before.serial, before.place, stamp(10));
    try testing.expectEqual(null, sound.sync(io, true));

    // The decoder starts at the key frame before the place.
    sound.write(io, .fromMilliseconds(498), &.{ 7, 8, 9, 10 });
    const after = sound.read(io, &out);
    try testing.expectEqual(2, after.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(500), after.place);
    try testing.expectEqualSlices(f32, &.{ 9, 10 }, out[0..2]);
    sound.noteHeard(io, after.serial, after.place, stamp(20));
    try testing.expectEqual(Heard{ .place = .fromMilliseconds(500), .at = stamp(20) }, sound.sync(io, true).?);
    try testing.expectEqual(null, sound.sync(io, true));
}

test "a start of the flow drops the sound before its place and says whether the sound goes on unbroken" {
    const io = testing.io;
    const sound = try create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    sound.write(io, .zero, &.{ 0, 1, 2, 3, 4, 5, 6, 7 });
    var out: [2]f32 = undefined;
    // The first flow follows nothing, and nothing lies between.
    try testing.expect(sound.startAt(io, .zero, null));
    try testing.expectEqualSlices(f32, &.{ 0, 1 }, out[0..sound.read(io, &out).moments]);
    // A flow that goes on where the last read ended is unbroken, also
    // when its place is before what was read.
    _ = sound.sync(io, false);
    try testing.expect(sound.startAt(io, .fromMilliseconds(1), null));
    try testing.expectEqualSlices(f32, &.{ 2, 3 }, out[0..sound.read(io, &out).moments]);
    // One that starts further on drops what lies between.
    _ = sound.sync(io, false);
    try testing.expect(!sound.startAt(io, .fromMilliseconds(6), null));
    const taken = sound.read(io, &out);
    try testing.expectEqual(Io.Duration.fromMilliseconds(6), taken.place);
    try testing.expectEqualSlices(f32, &.{ 6, 7 }, out[0..taken.moments]);
    // And so is one after a seek.
    sound.reset(io, .fromMilliseconds(100));
    try testing.expectEqual(0, sound.read(io, &out).moments);
    try testing.expect(!sound.startAt(io, .fromMilliseconds(100), null));
    try testing.expect(sound.startAt(io, .fromMilliseconds(100), null));
}

test "a read that finds less sound than was asked for is counted while the sound flows and the file has more" {
    const io = testing.io;
    const sound = try create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    sound.write(io, .zero, &.{ 0, 1, 2 });
    var out: [2]f32 = undefined;
    _ = sound.read(io, &out);
    try testing.expectEqual(0, sound.starved);
    _ = sound.sync(io, true);
    try testing.expectEqual(2, sound.read(io, &out).moments);
    try testing.expectEqual(0, sound.starved);
    try testing.expectEqual(1, sound.read(io, &out).moments);
    try testing.expectEqual(1, sound.starved);
    try testing.expectEqual(Io.Duration.zero, sound.waiting(io));
    // At the end of the file a short read is the end, and no gap.
    sound.finish(io);
    try testing.expectEqual(0, sound.read(io, &out).moments);
    try testing.expectEqual(1, sound.starved);
    sound.reset(io, .zero);
    _ = sound.sync(io, true);
    try testing.expectEqual(0, sound.read(io, &out).moments);
    try testing.expectEqual(2, sound.starved);
}
