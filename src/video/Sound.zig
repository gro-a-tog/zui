//! The sound of a video, as an output takes it: samples of 32-bit floats,
//! channel after channel for each moment, at the rate and with the
//! channels the output asked for, each with its place in the file.
//!
//! zui plays no sound. It has no audio output, and the forge has no
//! library for one. A `Sound` is where the player's part ends and an
//! output's begins: the decoding task writes what FFmpeg decoded and
//! resampled, an output's thread reads it, and the output says when what
//! it read reaches the speaker (`noteHeard`). The player then puts its
//! clock where the sound is, so that the picture follows the sound.
//!
//! An output reads on a thread of its own, the one its library calls it
//! on, and must not wait there. `read` takes a lock that the decoding
//! task holds only while it copies samples, and returns what there is: no
//! samples while the player is paused, plays at another rate than the
//! file's, or has decoded no further. The output fills the rest with
//! silence.
//!
//! What the two outputs of Linux would each take:
//!
//! - PipeWire: a `pw_stream` of `SPA_AUDIO_FORMAT_F32` at this format's
//!   rate and channels, on a `pw_thread_loop`. Its `process` callback
//!   calls `read` into the buffer it dequeued and `noteHeard` with the
//!   place `read` returned, at now plus the delay of `pw_stream_get_time_n`.
//!   It needs libpipewire-0.3 and its headers, translated in an FFI
//!   directory, and a second thread that the library owns. A desktop that
//!   runs PipeWire mixes the stream with every other program's.
//! - ALSA: a `snd_pcm_t` opened on `default` with
//!   `SND_PCM_FORMAT_FLOAT_LE`, written from a thread of zui's own that
//!   waits in `snd_pcm_wait`, calls `read`, then `snd_pcm_writei`, and
//!   `noteHeard` at now plus `snd_pcm_delay`. It needs libasound, and on a
//!   desktop with PipeWire or PulseAudio the `default` device is their
//!   plug-in, so the sound reaches the same mixer by one more hop. On a
//!   machine with neither it takes the device for itself.
//!
//! Its ring under a lock follows `TypeErasedQueue` of std/Io.zig, without
//! the waiting: a reader that finds the ring empty takes nothing, and a
//! writer that finds it full drops the oldest samples, since sound that
//! nobody took in two seconds is sound nobody will hear.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Sound = @This();

format: Format,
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

pub const Format = struct {
    /// Moments in each second.
    sample_rate: u32 = 48_000,
    channel_count: u8 = 2,
};

/// The sound of `place` reached the speaker at `at`.
pub const Heard = struct {
    place: Io.Duration,
    at: Io.Timestamp,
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

pub fn create(gpa: Allocator, format: Format) Allocator.Error!*Sound {
    const sound = try gpa.create(Sound);
    errdefer gpa.destroy(sound);
    const moments: usize = @intCast(@divFloor(@as(i96, format.sample_rate) * capacity.nanoseconds, std.time.ns_per_s));
    sound.* = .{ .format = format, .samples = try gpa.alloc(f32, moments * format.channel_count) };
    return sound;
}

pub fn destroy(sound: *Sound, gpa: Allocator) void {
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
    const count = @min(into.len - into.len % channels, sound.len);
    const head = @min(count, sound.samples.len - sound.start);
    @memcpy(into[0..head], sound.samples[sound.start..][0..head]);
    @memcpy(into[head..count], sound.samples[0 .. count - head]);
    sound.start = (sound.start + count) % sound.samples.len;
    sound.len -= count;
    const moments = count / channels;
    sound.place = .fromNanoseconds(sound.place.nanoseconds + sound.durationOf(moments).nanoseconds);
    return .{ .moments = moments, .place = taken.place, .serial = taken.serial };
}

/// An output says that the sound of `place`, which a `read` with `serial`
/// returned, reaches the speaker at `at`. Threadsafe.
pub fn noteHeard(sound: *Sound, io: Io, serial: u32, place: Io.Duration, at: Io.Timestamp) void {
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    if (serial != sound.serial) return;
    sound.heard = .{ .place = place, .at = at };
}

/// Empties the ring for sound from `place` on, after a seek. The decoding
/// task calls this.
pub fn reset(sound: *Sound, io: Io, place: Io.Duration) void {
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    sound.start = 0;
    sound.len = 0;
    sound.place = place;
    sound.from = place;
    sound.serial +%= 1;
    sound.heard = null;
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

const testing = std.testing;

fn stamp(milliseconds: i64) Io.Timestamp {
    return .fromNanoseconds(milliseconds * std.time.ns_per_ms);
}

test "sound comes out in the order it went in, with its place, and only while it flows" {
    const io = testing.io;
    const sound = try create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 2 });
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
    const sound = try create(testing.allocator, .{ .sample_rate = 4, .channel_count = 1 });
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
    const sound = try create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 });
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
