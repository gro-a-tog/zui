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
//! samples while the player is paused, plays at a rate at which no sound
//! plays, or has decoded no further. The output fills the rest with
//! silence.
//!
//! A moment of the ring lasts one moment of the output. At the file's own
//! rate it stands for one moment of the file. A player that plays faster
//! or slower has its sound stretched on its way here (`Stretch.zig`), and
//! a moment of that stands for as much of the file as the rate says: two
//! moments at twice the rate. The ring keeps its sound in runs, each the
//! moments written at one rate with the place in the file of its first,
//! so that every moment has its place whatever was written before it.
//! Sound stretched for one rate and still in the ring when the rate
//! changes plays out as it is, and what an output says it heard carries
//! the rate of that sound, which the player's clock then takes.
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
/// The runs of the sound in the ring, the oldest at `run_start`. An empty
/// ring has none.
runs: [max_runs]Run = undefined,
run_start: u8 = 0,
run_count: u8 = 0,
/// The place in the file of the first moment in the ring, and with an
/// empty ring the place after the last moment read.
place: Io.Duration = .zero,
/// The rate of the first moment the last read took.
read_rate: f32 = 1,
/// Where what the last read took went from one run into another, when it
/// did.
read_turn: ?Turn = null,
/// The place sought, or the place the flow last started at when that is
/// further on, before which no sound is kept.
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
/// The rate of the sound that the output's last word was of.
heard_rate: f32 = 1,
/// Whether `heard` is the first word of sound at its rate, which says
/// where and when the sound turned to that rate.
is_heard_turn: bool = false,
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

/// The sound of `place` reached the speaker at `at`, and the sound from
/// there on stands for `rate` seconds of the file in each second.
pub const Heard = struct {
    place: Io.Duration,
    at: Io.Timestamp,
    rate: f32 = 1,
};

/// A stretch of the ring's sound that was written at one rate.
const Run = struct {
    /// The place in the file of the first moment written to it.
    origin: Io.Duration,
    /// The seconds of the file that each second of it stands for.
    rate: f32,
    /// How many of its moments have left the ring, read or dropped.
    gone: u64 = 0,
    /// How many of its moments wait in the ring.
    waiting: usize = 0,

    /// The place in the file of its first moment in the ring.
    fn place(run: *const Run, sample_rate: u32) Io.Duration {
        return .fromNanoseconds(run.origin.nanoseconds + spanOf(run.gone, run.rate, sample_rate).nanoseconds);
    }
};

/// The start of a run inside what a read took.
const Turn = struct {
    /// How many moments the read took before it.
    after: usize,
    place: Io.Duration,
    rate: f32,
};

/// How many runs the ring keeps apart: one more than the changes of the
/// rate that its two seconds can hold. When a program changes the rate
/// more often than that, the oldest run goes as the oldest sound of a
/// full ring goes.
const max_runs = 8;

/// The slowest and the fastest at which a video's sound plays, in seconds
/// of the file for each second. Outside them a video plays in silence.
/// They are what two filters of `Stretch.zig` in a row cover without
/// skipping sound.
pub const min_rate: f32 = 0.25;
pub const max_rate: f32 = 4;

/// Whether a video's sound plays at `rate`.
pub fn isPlayable(rate: f32) bool {
    return rate >= min_rate and rate <= max_rate;
}

/// How much of a file `moments` of sound stand for that were stretched
/// to play at `rate`, at `sample_rate` moments a second. To the
/// nanosecond, rounded down, for the rate of one.
pub fn spanOf(moments: u64, rate: f32, sample_rate: u32) Io.Duration {
    if (rate == 1) return .fromNanoseconds(@divFloor(@as(i96, moments) * std.time.ns_per_s, sample_rate));
    const seconds = @as(f64, @floatFromInt(moments)) * rate / @as(f64, @floatFromInt(sample_rate));
    return .fromNanoseconds(@intFromFloat(@round(seconds * std.time.ns_per_s)));
}

/// How many moments of sound stretched to play at `rate` stand for `span`
/// of a file, rounded down, or up with `rounds_up`.
pub fn momentsIn(span: Io.Duration, rate: f32, sample_rate: u32, rounds_up: bool) usize {
    if (rate == 1) {
        const scaled = span.nanoseconds * sample_rate;
        return @intCast(@divFloor(if (rounds_up) scaled + std.time.ns_per_s - 1 else scaled, std.time.ns_per_s));
    }
    const nanoseconds: i64 = @intCast(span.nanoseconds);
    const moments = @as(f64, @floatFromInt(nanoseconds)) * @as(f64, @floatFromInt(sample_rate)) / (@as(f64, rate) * std.time.ns_per_s);
    return @intFromFloat(if (rounds_up) @ceil(moments) else @floor(moments));
}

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

/// Appends `samples`, whole moments of the file's sound at its own rate
/// that start at `starts` in the file. The decoding task calls this.
/// Moments before the place sought are left out, and when the ring is
/// full the oldest go.
pub fn write(sound: *Sound, io: Io, starts: Io.Duration, samples: []const f32) void {
    sound.writeStretched(io, starts, 1, samples);
}

/// Appends `samples`, whole moments that were stretched to play at `rate`
/// and start at `starts` in the file, as `write` appends plain sound. Each
/// moment stands for `rate` moments of the file. Sound at the rate of the
/// sound written last goes on with it, whatever `starts` says, and sound
/// at another rate starts at `starts`.
pub fn writeStretched(sound: *Sound, io: Io, starts: Io.Duration, rate: f32, samples: []const f32) void {
    const channels = sound.format.channel_count;
    const sample_rate = sound.format.sample_rate;
    var rest = samples;
    var first = starts;
    if (first.nanoseconds < sound.from.nanoseconds) {
        // Rounded up, so that the first moment kept is at the place or
        // within a moment after it.
        const early = momentsIn(.fromNanoseconds(sound.from.nanoseconds - first.nanoseconds), rate, sample_rate, true);
        if (early * channels >= rest.len) return;
        rest = rest[early * channels ..];
        first = .fromNanoseconds(first.nanoseconds + spanOf(early, rate, sample_rate).nanoseconds);
    }
    if (rest.len > sound.samples.len) {
        const over = (rest.len - sound.samples.len) / channels;
        rest = rest[over * channels ..];
        first = .fromNanoseconds(first.nanoseconds + spanOf(over, rate, sample_rate).nanoseconds);
    }
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    if (sound.len == 0) {
        sound.run_count = 0;
        sound.place = first;
    }
    if (sound.run_count == 0 or sound.lastRun().rate != rate) sound.startRun(first, rate);
    const room = sound.samples.len - sound.len;
    if (rest.len > room) {
        const over = (rest.len - room) / channels;
        sound.dropOldest(over);
        sound.dropped += over;
        sound.is_broken = true;
    }
    const end = (sound.start + sound.len) % sound.samples.len;
    const head = @min(rest.len, sound.samples.len - end);
    @memcpy(sound.samples[end..][0..head], rest[0..head]);
    @memcpy(sound.samples[0 .. rest.len - head], rest[head..]);
    sound.len += rest.len;
    sound.lastRun().waiting += rest.len / channels;
}

fn firstRun(sound: *Sound) *Run {
    return &sound.runs[sound.run_start];
}

fn lastRun(sound: *Sound) *Run {
    return &sound.runs[(sound.run_start + sound.run_count - 1) % max_runs];
}

/// Starts a run at `origin` after the last. With no room for one more, the
/// oldest run goes, and its sound with it.
fn startRun(sound: *Sound, origin: Io.Duration, rate: f32) void {
    if (sound.run_count == max_runs) {
        const gone = sound.firstRun().waiting;
        sound.dropOldest(gone);
        sound.dropped += gone;
        sound.is_broken = true;
    }
    sound.runs[(sound.run_start + sound.run_count) % max_runs] = .{ .origin = origin, .rate = rate };
    sound.run_count += 1;
}

fn popRun(sound: *Sound) void {
    sound.run_start = (sound.run_start + 1) % max_runs;
    sound.run_count -= 1;
}

/// Takes the oldest `moments` out of the ring, which holds as many, and
/// the runs they emptied with them, but for the last run, which the next
/// write may go on with.
fn dropOldest(sound: *Sound, moments: usize) void {
    const channels = sound.format.channel_count;
    var left = moments;
    while (true) {
        const run = sound.firstRun();
        const gone = @min(left, run.waiting);
        run.gone += gone;
        run.waiting -= gone;
        left -= gone;
        if (run.waiting != 0 or sound.run_count == 1) break;
        sound.popRun();
    }
    std.lang.assert(left == 0);
    sound.start = (sound.start + moments * channels) % sound.samples.len;
    sound.len -= moments * channels;
    sound.place = sound.firstRun().place(sound.format.sample_rate);
}

/// Takes the newest sound back out of the ring and appends it to `into`,
/// when it is sound at the file's own rate: all of its last run but what
/// leaves `keep` of playing in the ring. Returns the place in the file of
/// the first moment it took, or null when it took none. The sound is then
/// no longer ended, since what was taken is yet to come.
///
/// The decoding task calls this when its file starts to stretch the
/// sound, so that the sound it decoded ahead plays at the new rate, and
/// not for as long as the file keeps its sound ahead of its pictures.
pub fn takeBack(sound: *Sound, gpa: Allocator, io: Io, keep: Io.Duration, into: *std.ArrayList(f32)) Allocator.Error!?Io.Duration {
    const channels = sound.format.channel_count;
    const sample_rate = sound.format.sample_rate;
    // Before the lock, which an output's thread waits for.
    try into.ensureUnusedCapacity(gpa, sound.samples.len);
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    if (sound.run_count == 0) return null;
    const run = sound.lastRun();
    if (run.rate != 1) return null;
    const held = sound.len / channels;
    const kept = momentsIn(keep, 1, sample_rate, true);
    if (held <= kept) return null;
    const moments = @min(held - kept, run.waiting);
    if (moments == 0) return null;
    const count = moments * channels;
    const from = (sound.start + sound.len - count) % sound.samples.len;
    const head = @min(count, sound.samples.len - from);
    into.appendSliceAssumeCapacity(sound.samples[from..][0..head]);
    into.appendSliceAssumeCapacity(sound.samples[0 .. count - head]);
    sound.len -= count;
    run.waiting -= moments;
    const place: Io.Duration = .fromNanoseconds(run.origin.nanoseconds + spanOf(run.gone + run.waiting, 1, sample_rate).nanoseconds);
    // A run that is left with nothing goes, but for the only one, which
    // the next write may go on with.
    if (run.waiting == 0 and sound.run_count > 1) sound.run_count -= 1;
    sound.is_ended = false;
    return place;
}

/// Takes the oldest moments into `into`, as many as it has room for and
/// the ring holds, and none while the sound does not flow. An output's
/// thread calls this, and then `noteHeard` for what it took, before it
/// reads again.
pub fn read(sound: *Sound, io: Io, into: []f32) Taken {
    const channels = sound.format.channel_count;
    const sample_rate = sound.format.sample_rate;
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    var taken: Taken = .{ .moments = 0, .place = sound.place, .serial = sound.serial };
    if (!sound.is_flowing) return taken;
    const asked = into.len / channels;
    sound.read_turn = null;
    while (taken.moments < asked and sound.run_count != 0) {
        const run = sound.firstRun();
        if (run.waiting == 0) break;
        const moments = @min(asked - taken.moments, run.waiting);
        const count = moments * channels;
        const out = into[taken.moments * channels ..][0..count];
        const head = @min(count, sound.samples.len - sound.start);
        @memcpy(out[0..head], sound.samples[sound.start..][0..head]);
        @memcpy(out[head..], sound.samples[0 .. count - head]);
        sound.start = (sound.start + count) % sound.samples.len;
        sound.len -= count;
        if (taken.moments == 0) {
            taken.place = run.place(sample_rate);
            sound.read_rate = run.rate;
        } else {
            sound.read_turn = .{ .after = taken.moments, .place = run.place(sample_rate), .rate = run.rate };
        }
        run.gone += moments;
        run.waiting -= moments;
        taken.moments += moments;
        sound.place = run.place(sample_rate);
        if (run.waiting == 0) {
            sound.popRun();
            if (sound.run_count != 0) sound.place = sound.firstRun().place(sample_rate);
        }
    }
    if (taken.moments < asked and !sound.is_ended) sound.starved += 1;
    if (sound.gain != 1 or sound.gain_read != 1) sound.applyGain(into[0 .. taken.moments * channels]);
    return taken;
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

/// An output says that the sound of `place`, which its last `read`
/// returned with `serial`, reaches the speaker at `at`. Threadsafe.
///
/// Where that read went from sound of one rate into sound of another,
/// what the player hears of it is the start of the later sound: its
/// place, and the time that follows from `at` and the moments before it.
/// The sound up to that time is at the rate the player knows, so the
/// player has its clock turn there.
pub fn noteHeard(sound: *Sound, io: Io, serial: u32, place: Io.Duration, at: Io.Timestamp) void {
    const waker = waker: {
        sound.mutex.lockUncancelable(io);
        defer sound.mutex.unlock(io);
        if (serial != sound.serial) return;
        const word: Heard = if (sound.read_turn) |turn|
            .{ .place = turn.place, .at = at.addDuration(sound.durationOf(turn.after)), .rate = turn.rate }
        else
            .{ .place = place, .at = at, .rate = sound.read_rate };
        const turns = word.rate != sound.heard_rate;
        sound.heard_rate = word.rate;
        // A later word of the same rate says nothing that the word of
        // the turn does not, and the player must know when the sound
        // turned, so that word stays until the player has taken it.
        if (turns or !sound.is_heard_turn or sound.heard == null) {
            sound.heard = word;
            sound.is_heard_turn = turns;
        }
        defer sound.waker = null;
        break :waker sound.waker;
    };
    if (waker) |waits| waits.wake.post(io, waits.token);
}

/// Starts the flow at `place`: drops the sound from before it, which the
/// ring kept while nothing read it, leaves out what is written of before
/// it from now on, and forgets what was heard before.
/// The first word of an output from then on wakes `waker`. Returns
/// whether the next sound read follows the last read before it, so that
/// what an output still holds of that goes with it. The player calls this
/// on the window's thread when its sound starts to flow.
pub fn startAt(sound: *Sound, io: Io, place: Io.Duration, waker: ?Waker) bool {
    sound.mutex.lockUncancelable(io);
    defer sound.mutex.unlock(io);
    while (sound.len != 0) {
        const run = sound.firstRun();
        const ahead = place.nanoseconds - run.place(sound.format.sample_rate).nanoseconds;
        if (ahead <= 0) break;
        // Rounded down, so that the first moment kept is at the place or
        // within a moment before it.
        const early = momentsIn(.fromNanoseconds(ahead), run.rate, sound.format.sample_rate, false);
        const gone = @min(early, run.waiting);
        if (gone != 0) {
            sound.dropOldest(gone);
            sound.is_broken = true;
        }
        // A run that ends before the place goes whole, and the next is
        // looked at.
        if (gone < early and sound.firstRun() != run) continue;
        break;
    }
    defer sound.is_broken = false;
    // Sound of before the place that waited to be stretched while nothing
    // read the ring comes after this, and is as old.
    if (place.nanoseconds > sound.from.nanoseconds) sound.from = place;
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
    sound.run_count = 0;
    sound.read_turn = null;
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
    defer {
        sound.heard = null;
        sound.is_heard_turn = false;
    }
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

test "sound stretched for a rate comes out with the place in the file that each moment stands for" {
    const io = testing.io;
    const sound = try create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 2 }, .{});
    defer sound.destroy(testing.allocator);
    _ = sound.sync(io, true);
    // Three moments at twice the rate stand for 6 ms of the file.
    sound.writeStretched(io, .fromMilliseconds(100), 2, &.{ 1, -1, 2, -2, 3, -3 });
    var out: [4]f32 = undefined;
    const first = sound.read(io, &out);
    try testing.expectEqual(2, first.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(100), first.place);
    sound.noteHeard(io, first.serial, first.place, stamp(30));
    try testing.expectEqual(Heard{ .place = .fromMilliseconds(100), .at = stamp(30), .rate = 2 }, sound.sync(io, true).?);
    // More at the same rate goes on with it, wherever it says it starts.
    sound.writeStretched(io, .fromMilliseconds(999), 2, &.{ 4, -4 });
    const second = sound.read(io, &out);
    try testing.expectEqual(2, second.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(104), second.place);
    try testing.expectEqualSlices(f32, &.{ 3, -3, 4, -4 }, &out);
    // At half the rate four moments stand for 2 ms.
    sound.writeStretched(io, .fromMilliseconds(108), 0.5, &.{ 5, -5, 6, -6, 7, -7, 8, -8, 9, -9 });
    try testing.expectEqual(Io.Duration.fromMilliseconds(108), sound.read(io, &out).place);
    try testing.expectEqual(Io.Duration.fromMilliseconds(109), sound.read(io, &out).place);
    const last = sound.read(io, &out);
    try testing.expectEqual(1, last.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(110), last.place);
    try testing.expectEqual(Io.Duration.fromMicroseconds(110_500), sound.read(io, &out).place);
}

test "a read that goes from sound of one rate into sound of another is heard as the start of the later sound" {
    const io = testing.io;
    const sound = try create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    _ = sound.sync(io, true);
    // Plain sound of 100 ms to 103 ms, then sound of 103 ms on that was
    // stretched to play twice as fast, then plain sound again.
    sound.write(io, .fromMilliseconds(100), &.{ 0, 1, 2 });
    sound.writeStretched(io, .fromMilliseconds(103), 2, &.{ 3, 5, 7, 9 });
    sound.write(io, .fromMilliseconds(111), &.{ 11, 12 });
    try testing.expectEqual(0, sound.dropped);
    var out: [5]f32 = undefined;

    // A read inside one run is heard where the output says.
    var taken = sound.read(io, out[0..2]);
    try testing.expectEqual(Io.Duration.fromMilliseconds(100), taken.place);
    sound.noteHeard(io, taken.serial, taken.place, stamp(20));
    try testing.expectEqual(Heard{ .place = .fromMilliseconds(100), .at = stamp(20), .rate = 1 }, sound.sync(io, true).?);

    // This one takes the last plain moment and three stretched ones. Its
    // first moment is heard at 22 ms, so the stretched sound starts a
    // moment later.
    taken = sound.read(io, out[0..4]);
    try testing.expectEqual(4, taken.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(102), taken.place);
    try testing.expectEqualSlices(f32, &.{ 2, 3, 5, 7 }, out[0..4]);
    sound.noteHeard(io, taken.serial, taken.place, stamp(22));
    try testing.expectEqual(Heard{ .place = .fromMilliseconds(103), .at = stamp(23), .rate = 2 }, sound.sync(io, true).?);

    // And this one the last stretched moment and the plain ones after.
    taken = sound.read(io, &out);
    try testing.expectEqual(3, taken.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(109), taken.place);
    sound.noteHeard(io, taken.serial, taken.place, stamp(26));
    try testing.expectEqual(Heard{ .place = .fromMilliseconds(111), .at = stamp(27), .rate = 1 }, sound.sync(io, true).?);
    try testing.expectEqual(Io.Duration.fromMilliseconds(113), sound.read(io, &out).place);
}

test "the newest plain sound comes back out of the ring with its place, and what an output takes next stays" {
    const io = testing.io;
    const gpa = testing.allocator;
    const sound = try create(gpa, .{ .sample_rate = 1000, .channel_count = 2 }, .{});
    defer sound.destroy(gpa);
    _ = sound.sync(io, true);
    var back: std.ArrayList(f32) = .empty;
    defer back.deinit(gpa);
    // Nothing waits, so nothing comes back.
    try testing.expectEqual(null, try sound.takeBack(gpa, io, .fromMilliseconds(2), &back));
    // Six moments from 100 ms on, of which an output has taken one.
    sound.write(io, .fromMilliseconds(100), &.{ 0.5, -0.5, 1, -1, 2, -2, 3, -3, 4, -4, 5, -5 });
    sound.finish(io);
    var out: [2]f32 = undefined;
    _ = sound.read(io, &out);
    // All but two of the five that wait come back, and the first of them
    // is the sound of 103 ms.
    try testing.expectEqual(Io.Duration.fromMilliseconds(103), (try sound.takeBack(gpa, io, .fromMilliseconds(2), &back)).?);
    try testing.expectEqualSlices(f32, &.{ 3, -3, 4, -4, 5, -5 }, back.items);
    try testing.expectEqual(Io.Duration.fromMilliseconds(2), sound.waiting(io));
    try testing.expect(!sound.is_ended);
    // No more than that comes back a second time.
    try testing.expectEqual(null, try sound.takeBack(gpa, io, .fromMilliseconds(2), &back));
    // Stretched, it goes on where the plain sound ends, and the output
    // reads the two in their order.
    sound.writeStretched(io, .fromMilliseconds(103), 2, &.{ 3, -3, 5, -5 });
    var all: [8]f32 = undefined;
    const taken = sound.read(io, &all);
    try testing.expectEqual(4, taken.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(101), taken.place);
    try testing.expectEqualSlices(f32, &.{ 1, -1, 2, -2, 3, -3, 5, -5 }, &all);
    sound.noteHeard(io, taken.serial, taken.place, stamp(50));
    try testing.expectEqual(Heard{ .place = .fromMilliseconds(103), .at = stamp(52), .rate = 2 }, sound.sync(io, true).?);
    // Stretched sound stays where it is: what it was made from is gone.
    sound.writeStretched(io, .fromMilliseconds(107), 2, &.{ 7, -7, 9, -9, 11, -11 });
    try testing.expectEqual(null, try sound.takeBack(gpa, io, .zero, &back));

    // A ring that wraps gives its sound back in order.
    const small = try create(gpa, .{ .sample_rate = 4, .channel_count = 1 }, .{});
    defer small.destroy(gpa);
    try testing.expectEqual(8, small.samples.len);
    _ = small.sync(io, true);
    small.write(io, .zero, &.{ 0, 1, 2, 3, 4, 5 });
    var six: [6]f32 = undefined;
    _ = small.read(io, &six);
    small.write(io, .fromMilliseconds(1500), &.{ 6, 7, 8, 9, 10 });
    back.clearRetainingCapacity();
    try testing.expectEqual(Io.Duration.fromMilliseconds(1750), (try small.takeBack(gpa, io, .fromMilliseconds(250), &back)).?);
    try testing.expectEqualSlices(f32, &.{ 7, 8, 9, 10 }, back.items);
}

test "word of where the sound turned to another rate stays until the player takes it" {
    const io = testing.io;
    const sound = try create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    _ = sound.sync(io, true);
    sound.write(io, .fromMilliseconds(100), &.{ 0, 1, 2 });
    sound.writeStretched(io, .fromMilliseconds(103), 2, &.{ 3, 5, 7, 9, 11, 13 });
    var out: [3]f32 = undefined;
    var taken = sound.read(io, &out);
    sound.noteHeard(io, taken.serial, taken.place, stamp(20));
    try testing.expectEqual(1, sound.sync(io, true).?.rate);
    // The output reads twice before the player looks again. The first
    // read is the start of the stretched sound, and its word is the one
    // the player gets.
    taken = sound.read(io, &out);
    sound.noteHeard(io, taken.serial, taken.place, stamp(23));
    taken = sound.read(io, &out);
    try testing.expectEqual(Io.Duration.fromMilliseconds(109), taken.place);
    sound.noteHeard(io, taken.serial, taken.place, stamp(26));
    try testing.expectEqual(Heard{ .place = .fromMilliseconds(103), .at = stamp(23), .rate = 2 }, sound.sync(io, true).?);
    // After that, the last word is the one it gets, as at one rate.
    sound.writeStretched(io, .fromMilliseconds(115), 2, &.{ 15, 17, 19, 21 });
    taken = sound.read(io, out[0..2]);
    sound.noteHeard(io, taken.serial, taken.place, stamp(29));
    taken = sound.read(io, out[0..2]);
    sound.noteHeard(io, taken.serial, taken.place, stamp(31));
    try testing.expectEqual(Heard{ .place = .fromMilliseconds(119), .at = stamp(31), .rate = 2 }, sound.sync(io, true).?);
}

test "a start of the flow and a seek count the sound they leave out by the rate it was stretched for" {
    const io = testing.io;
    const sound = try create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    // Plain sound of 0 to 4 ms, and then sound of 4 to 20 ms at four times
    // the rate.
    sound.write(io, .zero, &.{ 0, 1, 2, 3 });
    sound.writeStretched(io, .fromMilliseconds(4), 4, &.{ 4, 8, 12, 16 });
    var out: [8]f32 = undefined;
    // A flow from 12 ms drops the plain sound and two stretched moments.
    try testing.expect(!sound.startAt(io, .fromMilliseconds(12), null));
    const taken = sound.read(io, &out);
    try testing.expectEqual(2, taken.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(12), taken.place);
    try testing.expectEqualSlices(f32, &.{ 12, 16 }, out[0..2]);

    // After a seek to 50 ms, of sound from 44 ms on at a quarter of the
    // rate, the first 24 moments are from before the place.
    sound.reset(io, .fromMilliseconds(50));
    var slow: [32]f32 = undefined;
    for (&slow, 0..) |*sample, moment| sample.* = 44 + @as(f32, @floatFromInt(moment)) / 4;
    sound.writeStretched(io, .fromMilliseconds(44), 0.25, &slow);
    try testing.expect(!sound.startAt(io, .fromMilliseconds(50), null));
    const after = sound.read(io, &out);
    try testing.expectEqual(8, after.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(50), after.place);
    try testing.expectEqual(50, out[0]);
}

test "a ring that is full, or holds more runs than it keeps apart, drops its oldest sound run by run" {
    const io = testing.io;
    const sound = try create(testing.allocator, .{ .sample_rate = 8, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    // Two seconds of eight moments each.
    try testing.expectEqual(16, sound.samples.len);
    _ = sound.sync(io, true);
    var twelve: [12]f32 = undefined;
    for (&twelve, 0..) |*sample, moment| sample.* = @floatFromInt(moment);
    sound.write(io, .zero, &twelve);
    // Eight moments at twice the rate, where four have room: the oldest
    // four of the plain sound go, half a second of the file.
    sound.writeStretched(io, .fromMilliseconds(1500), 2, &.{ 20, 21, 22, 23, 24, 25, 26, 27 });
    try testing.expectEqual(4, sound.dropped);
    var out: [16]f32 = undefined;
    var taken = sound.read(io, out[0..8]);
    try testing.expectEqual(Io.Duration.fromMilliseconds(500), taken.place);
    try testing.expectEqualSlices(f32, &.{ 4, 5, 6, 7, 8, 9, 10, 11 }, out[0..8]);
    // Sixteen more push the whole first run of the stretched sound out.
    var sixteen: [16]f32 = undefined;
    for (&sixteen, 0..) |*sample, moment| sample.* = @floatFromInt(40 + moment);
    sound.write(io, .fromMilliseconds(3500), &sixteen);
    try testing.expectEqual(12, sound.dropped);
    taken = sound.read(io, &out);
    try testing.expectEqual(16, taken.moments);
    try testing.expectEqual(Io.Duration.fromMilliseconds(3500), taken.place);
    try testing.expectEqual(40, out[0]);

    // A ninth run takes the place of the first.
    for (0..max_runs + 1) |run| {
        const rate: f32 = if (run % 2 == 0) 2 else 1;
        sound.writeStretched(io, .fromSeconds(@intCast(10 + run)), rate, &.{@floatFromInt(run)});
    }
    try testing.expectEqual(13, sound.dropped);
    taken = sound.read(io, &out);
    try testing.expectEqual(max_runs, taken.moments);
    try testing.expectEqual(Io.Duration.fromSeconds(11), taken.place);
    try testing.expectEqual(1, out[0]);
}
