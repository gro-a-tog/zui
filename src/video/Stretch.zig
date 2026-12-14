//! The time stretch of a video's sound: what a file's decoding task runs
//! its resampled sound through when the player plays faster or slower than
//! the file says, so that the sound lasts as long as the pictures do and
//! keeps the pitch it has.
//!
//! A stretch is FFmpeg's filter `atempo`, through `Tempo` of the Zig
//! bindings, which only a build with `-Dvideo` has. One filter plays from
//! half the file's rate to twice it. Over twice the rate a filter skips
//! part of its input, and under a half it plays nothing, so a rate outside
//! takes two filters in a row, each at the square root of the rate. Two
//! cover a quarter to four times the file's rate, which are the rates
//! `Sound.isPlayable` names.
//!
//! A stretch is made for one rate and for sound that starts at one place
//! of the file, `Options.origin`. A moment that comes out of it stands for
//! the rate's worth of the file, so the place of what `read` gives next,
//! `place`, is counted from what came out. It is not the place of what was
//! written last: a filter holds a few hundredths of a second of its input
//! back, and two in a row up to a quarter of a second
//! (`.audit/probes/sound-rate/README.md`).
//!
//! The first samples a stretch gives are the first written to it and the
//! last it gives after `finish` are the last written, so sound that goes
//! from one stretch into another at the place the first ended, or into
//! sound that was never stretched, has no step in its wave. A player
//! therefore makes a new stretch for each rate, and for the sound after
//! each seek.
//!
//! Its shape follows std/compress/flate/Compress.zig: a struct that is
//! made with its options, takes what is written to it, and gives the last
//! of what it holds after `finish`.

const std = @import("std");
const Io = std.Io;
const ffmpeg = @import("ffmpeg");
const Sound = @import("Sound.zig");
const Stretch = @This();

/// The filters, each reading the one before it.
tempos: [2]ffmpeg.Tempo,
tempo_count: u8,
/// The seconds of the file that each second of what `read` gives stands
/// for.
rate: f32,
format: Sound.Format,
origin: Io.Duration,
/// How many moments `read` gave.
given: u64 = 0,

pub const Options = struct {
    /// The format of the samples written, which those read keep.
    format: Sound.Format,
    /// The seconds of the file that play in each second, which
    /// `Sound.isPlayable` allows.
    rate: f32,
    /// The place in the file of the first moment that will be written.
    origin: Io.Duration,
};

/// Makes the filters. Fails with `InvalidArgument` for a rate that does
/// not play, and with `Unsupported` where FFmpeg was built without the
/// filter.
pub fn init(options: Options) ffmpeg.Error!Stretch {
    if (!Sound.isPlayable(options.rate)) return error.InvalidArgument;
    const is_single = ffmpeg.Tempo.isPlayable(options.rate) and options.rate <= single_max;
    const each: f32 = if (is_single) options.rate else @sqrt(options.rate);
    var stretch: Stretch = .{
        .tempos = undefined,
        .tempo_count = 0,
        .rate = options.rate,
        .format = options.format,
        .origin = options.origin,
    };
    errdefer stretch.deinit();
    const wanted: u8 = if (is_single) 1 else 2;
    while (stretch.tempo_count < wanted) : (stretch.tempo_count += 1) {
        stretch.tempos[stretch.tempo_count] = try .init(.{
            .sample_rate = options.format.sample_rate,
            .channel_count = options.format.channel_count,
            .rate = each,
        });
    }
    return stretch;
}

/// The fastest that one filter plays without skipping part of its input,
/// as FFmpeg's documentation of `atempo` says.
const single_max: f32 = 2;

pub fn deinit(stretch: *Stretch) void {
    for (stretch.tempos[0..stretch.tempo_count]) |*tempo| tempo.deinit();
    stretch.* = undefined;
}

/// Hands whole moments to the stretch, which follow those written before
/// in the file. `read` then gives what it makes of them.
pub fn write(stretch: *Stretch, samples: []const f32) ffmpeg.Error!void {
    try stretch.tempos[0].write(samples);
    try stretch.pour();
}

/// Ends the sound. `read` then gives what the filters held back.
pub fn finish(stretch: *Stretch) ffmpeg.Error!void {
    try stretch.tempos[0].finish();
    if (stretch.tempo_count == 1) return;
    try stretch.pour();
    try stretch.tempos[1].finish();
}

/// Copies sound that the stretch has ready into `out`, and returns how
/// many moments it wrote. Zero means that it has none ready: it waits for
/// more to be written, or the sound is finished and all of it was read.
pub fn read(stretch: *Stretch, out: []f32) ffmpeg.Error!usize {
    const moments = try stretch.tempos[stretch.tempo_count - 1].read(out);
    stretch.given += moments;
    return moments;
}

/// The place in the file of the moment that `read` gives next.
pub fn place(stretch: *const Stretch) Io.Duration {
    return .fromNanoseconds(stretch.origin.nanoseconds + Sound.spanOf(stretch.given, stretch.rate, stretch.format.sample_rate).nanoseconds);
}

/// Moves what the first of two filters has ready into the second.
fn pour(stretch: *Stretch) ffmpeg.Error!void {
    if (stretch.tempo_count == 1) return;
    var buffer: [4096]f32 = undefined;
    const channels = stretch.format.channel_count;
    while (true) {
        const moments = try stretch.tempos[0].read(buffer[0 .. buffer.len - buffer.len % channels]);
        if (moments == 0) return;
        try stretch.tempos[1].write(buffer[0 .. moments * channels]);
    }
}

const testing = std.testing;

const sample_rate = 48_000;

/// A second of 440 Hz and then a second of 550 Hz in one channel, with no
/// step where the pitch turns, as the samples of `examples/video/` sound.
fn makeTone(gpa: std.mem.Allocator) ![]f32 {
    const samples = try gpa.alloc(f32, 2 * sample_rate);
    var phase: f64 = 0;
    for (samples, 0..) |*sample, moment| {
        sample.* = @floatCast(0.125 * @sin(phase));
        const pitch: f64 = if (moment < sample_rate) 440 else 550;
        phase += 2 * std.math.pi * pitch / sample_rate;
    }
    return samples;
}

/// What a stretch at `rate` makes of `input`, written a frame of a codec
/// at a time, with the place it named for each read checked against the
/// count of what it gave.
fn stretched(gpa: std.mem.Allocator, input: []const f32, rate: f32, origin: Io.Duration) ![]f32 {
    var stretch: Stretch = try .init(.{ .format = .{ .sample_rate = sample_rate, .channel_count = 1 }, .rate = rate, .origin = origin });
    defer stretch.deinit();
    var result: std.ArrayList(f32) = .empty;
    errdefer result.deinit(gpa);
    var buffer: [1000]f32 = undefined;
    var written: usize = 0;
    var is_finished = false;
    while (true) {
        while (true) {
            const expected = @as(f64, @floatFromInt(origin.nanoseconds)) + @as(f64, @floatFromInt(result.items.len)) * rate * std.time.ns_per_s / sample_rate;
            try testing.expectApproxEqAbs(expected, @as(f64, @floatFromInt(stretch.place().nanoseconds)), 1);
            const count = try stretch.read(&buffer);
            if (count == 0) break;
            try result.appendSlice(gpa, buffer[0..count]);
        }
        if (is_finished) break;
        if (written == input.len) {
            try stretch.finish();
            is_finished = true;
            continue;
        }
        const end = @min(written + 1024, input.len);
        try stretch.write(input[written..end]);
        written = end;
    }
    return result.toOwnedSlice(gpa);
}

/// The moment of `samples` at which its waves turn from those of 440 Hz
/// to those of 550 Hz: the rise through zero that starts the first wave
/// nearer to the second pitch in length.
fn turnOf(samples: []const f32) ?usize {
    const moments: f64 = sample_rate;
    const between = (moments / 440 + moments / 550) / 2;
    var last: ?usize = null;
    for (samples[0 .. samples.len - 1], samples[1..], 1..) |before, after, moment| {
        if (!(before < 0 and after >= 0)) continue;
        if (last) |rise| {
            if (@as(f64, @floatFromInt(moment - rise)) < between) return rise;
        }
        last = moment;
    }
    return null;
}

/// How often `samples` rises through zero.
fn risesOf(samples: []const f32) f64 {
    var rises: f64 = 0;
    for (samples[0 .. samples.len - 1], samples[1..]) |before, after| {
        if (before < 0 and after >= 0) rises += 1;
    }
    return rises;
}

test "a stretch plays sound for as long as its rate says, at the pitch it has, and counts its place in the file" {
    const gpa = testing.allocator;
    const tone = try makeTone(gpa);
    defer gpa.free(tone);
    for ([_]f32{ 0.25, 0.5, 0.75, 1.5, 2, 4 }) |rate| {
        const out = try stretched(gpa, tone, rate, .fromSeconds(7));
        defer gpa.free(out);
        errdefer std.debug.print("at a rate of {d}\n", .{rate});
        // Two seconds of the file last two seconds over the rate, give or
        // take the stretch a finished filter leaves as it was.
        const lasted = @as(f64, @floatFromInt(out.len)) / sample_rate;
        try testing.expectApproxEqAbs(2 / @as(f64, rate), lasted, 0.06);
        // The turn of the pitch, a second into the file, comes out where
        // the count of what came out says a second is, within the room a
        // filter takes to join two stretches.
        const turn = @as(f64, @floatFromInt(turnOf(out).?)) * rate / sample_rate;
        try testing.expectApproxEqAbs(1.0, turn, 0.025);
        // Each tone keeps its pitch: 440 waves for each second of the
        // first and 550 of the second, however long a second of the file
        // lasts. A sound played faster by dropping samples would have as
        // many waves in less time, and so a higher pitch.
        const middle = turnOf(out).?;
        const first = risesOf(out[0..middle]) * sample_rate / @as(f64, @floatFromInt(middle));
        const second = risesOf(out[middle..]) * sample_rate / @as(f64, @floatFromInt(out.len - middle));
        try testing.expectApproxEqAbs(440.0, first, 4);
        try testing.expectApproxEqAbs(550.0, second, 5);
    }
}

test "a stretch starts and ends on the samples it was given, so that it joins the sound around it" {
    const gpa = testing.allocator;
    const tone = try makeTone(gpa);
    defer gpa.free(tone);
    // The most a wave of the tone steps from one sample to the next.
    var step: f32 = 0;
    for (tone[0 .. tone.len - 1], tone[1..]) |before, after| step = @max(step, @abs(after - before));
    const half = sample_rate / 2;
    for ([_]f32{ 0.25, 0.5, 2, 4 }) |rate| {
        errdefer std.debug.print("at a rate of {d}\n", .{rate});
        // Plain sound, then a stretch that starts where it ends.
        const after = try stretched(gpa, tone[half..], rate, .zero);
        defer gpa.free(after);
        // The filter weighs its first samples with a window, whose sum is
        // one but for the rounding of a float.
        try testing.expectApproxEqAbs(tone[half], after[0], 1e-6);
        // A stretch, then plain sound that starts where it ends.
        const before = try stretched(gpa, tone[0..half], rate, .zero);
        defer gpa.free(before);
        try testing.expect(@abs(tone[half] - before[before.len - 1]) <= step * 1.5);
        // And no step inside.
        for (after[0 .. after.len - 1], after[1..]) |one, next| try testing.expect(@abs(next - one) <= step * 1.5);
    }
}

test "a stretch is refused for a rate that does not play" {
    for ([_]f32{ 0, 0.2, 4.5, std.math.nan(f32) }) |rate| {
        try testing.expectError(error.InvalidArgument, Stretch.init(.{ .format = .{}, .rate = rate, .origin = .zero }));
    }
}
