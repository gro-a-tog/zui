//! Tests of a player that decodes the sample files of `examples/video/`,
//! which only a build with `-Dvideo` runs. `examples/video/make.sh` says
//! how each file was made and how a picture says which one it is.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const testing = std.testing;

/// Where the samples are, from the build root, which a test runs in.
const samples_dir = "examples/video";
const Player = @import("Player.zig");
const File = @import("File.zig");
const Sound = @import("Sound.zig");

/// The number of the picture that `picture` holds, which its left half
/// says in two gray patches: the ones above the tens.
fn numberOf(picture: *const Player.Picture) !u32 {
    try testing.expectEqual(.rgba, picture.format);
    return try digitAt(picture, 40, 135) * 10 + try digitAt(picture, 40, 45);
}

/// The digit that the gray at a texel says: luma 20 for 0, and 20 more for
/// each one above.
fn digitAt(picture: *const Player.Picture, x: usize, y: usize) !u32 {
    const texel = picture.bytes[(y * picture.width + x) * 4 ..][0..4];
    // A gray has no color, whatever matrix turned it into red, green and
    // blue.
    try testing.expectApproxEqAbs(@as(f32, @floatFromInt(texel[0])), @as(f32, @floatFromInt(texel[1])), 3);
    try testing.expectApproxEqAbs(@as(f32, @floatFromInt(texel[0])), @as(f32, @floatFromInt(texel[2])), 3);
    const luma = @as(f32, @floatFromInt(texel[1])) * 219 / 255 + 16;
    const digit = @round((luma - 20) / 20);
    try testing.expectApproxEqAbs(digit * 20 + 20, luma, 4);
    return @intFromFloat(digit);
}

fn at(milliseconds: i64) Io.Timestamp {
    return .fromNanoseconds(milliseconds * std.time.ns_per_ms);
}

fn openSample(name: []const u8, file_options: File.Options) !*Player {
    var dir = try Io.Dir.cwd().openDir(testing.io, samples_dir, .{});
    defer dir.close(testing.io);
    return Player.openPath(testing.allocator, testing.io, dir, name, file_options);
}

test "an MP4, an MKV, a WebM and an MKV of HEVC each decode to their hundred pictures in order" {
    for ([_][]const u8{ "clip.mp4", "clip.mkv", "clip.webm", "hevc.mkv" }) |name| {
        var dir = try Io.Dir.cwd().openDir(testing.io, samples_dir, .{});
        defer dir.close(testing.io);
        var file = try File.openPath(testing.allocator, testing.io, dir, name, .{});
        defer file.deinit(testing.allocator);
        const info = file.info();
        try testing.expectEqual(320, info.width);
        try testing.expectEqual(180, info.height);
        try testing.expectEqual(0, info.turns);
        try testing.expectEqual(Io.Duration.fromMilliseconds(40), info.frame_duration);
        try testing.expect(info.has_sound);
        // A container rounds its length to its own clock.
        try testing.expectApproxEqAbs(4.0, @as(f64, @floatFromInt(info.duration.?.nanoseconds)) / std.time.ns_per_s, 0.05);

        try file.begin(testing.allocator, .{});
        try testing.expectEqual(.software, file.acceleration().?);
        var picture: Player.Picture = .{};
        defer picture.deinit(testing.allocator);
        var count: u32 = 0;
        while (try file.next(testing.allocator, &picture, .{})) : (count += 1) {
            try testing.expectEqual(count, try numberOf(&picture));
            try testing.expectEqual(Io.Duration.fromMilliseconds(40 * @as(i64, count)), picture.time);
        }
        try testing.expectEqual(100, count);
    }
}

test "a file converts to NV12 with the luma its pictures were made with" {
    var dir = try Io.Dir.cwd().openDir(testing.io, samples_dir, .{});
    defer dir.close(testing.io);
    var file = try File.openPath(testing.allocator, testing.io, dir, "clip.mp4", .{});
    defer file.deinit(testing.allocator);
    const target: Player.Target = .{ .format = .planes };
    try file.begin(testing.allocator, target);
    var picture: Player.Picture = .{};
    defer picture.deinit(testing.allocator);
    for (0..24) |_| try testing.expect(try file.next(testing.allocator, &picture, target));
    // Picture 23: the ones patch is luma 80 and the tens patch luma 60.
    try testing.expectEqual(.planes, picture.format);
    try testing.expectEqual(Player.Color{ .space = .bt601, .is_full_range = false }, picture.color);
    try testing.expectEqual(320 * 180 + 320 * 90, picture.bytes.len);
    try testing.expectApproxEqAbs(80, @as(f32, @floatFromInt(picture.luma()[45 * 320 + 40])), 2);
    try testing.expectApproxEqAbs(60, @as(f32, @floatFromInt(picture.luma()[135 * 320 + 40])), 2);
    try testing.expectApproxEqAbs(128, @as(f32, @floatFromInt(picture.chroma()[22 * 320 + 40])), 2);
}

test "a seek in a file shows the picture at the place sought" {
    for ([_][]const u8{ "clip.mp4", "clip.mkv", "clip.webm" }) |name| {
        const player = try openSample(name, .{});
        defer player.destroy();
        player.begin(.{});
        player.waitQueued(1);
        try testing.expect(player.step(at(0)));
        try testing.expectEqual(0, try numberOf(player.showing().?));

        // 2.5 seconds is the middle of picture 62, whose key frame is 50.
        player.seek(.fromMilliseconds(2500));
        player.waitQueued(1);
        try testing.expect(player.step(at(10)));
        try testing.expectEqual(62, try numberOf(player.showing().?));
        try testing.expectEqual(Io.Duration.fromMilliseconds(2480), player.showing().?.time);

        // And back, before the picture it shows.
        player.seek(.fromMilliseconds(400));
        player.waitQueued(1);
        try testing.expect(player.step(at(20)));
        try testing.expectEqual(10, try numberOf(player.showing().?));
        try testing.expectEqual(null, player.failed());
    }
}

test "a file plays to its end and its player ends once" {
    const player = try openSample("clip.webm", .{});
    defer player.destroy();
    player.begin(.{});
    player.play();
    var now: i64 = 0;
    var last: u32 = 0;
    while (now <= 4200) : (now += 20) {
        player.waitQueued(1);
        if (player.step(at(now))) last = try numberOf(player.showing().?);
    }
    try testing.expectEqual(99, last);
    try testing.expectEqual(.ended, player.state);
    try testing.expectEqual(1, player.stats.ends);
    try testing.expectEqual(100, player.stats.shown);
    try testing.expectEqual(0, player.stats.dropped);
}

test "a phone's file says the quarter turn that shows it upright" {
    const player = try openSample("phone.mp4", .{});
    defer player.destroy();
    try testing.expectEqual(1, player.info.turns);
    try testing.expectEqual([2]u32{ 180, 320 }, player.size());
}

/// Reads what `sound` holds onto the end of `heard`, and checks that it
/// goes on where the sound read before it stopped.
fn readSound(sound: *Sound, heard: *std.ArrayList(f32), first: *?Io.Duration) !void {
    const channels = sound.format.channel_count;
    var out: [4096]f32 = undefined;
    while (true) {
        const taken = sound.read(testing.io, &out);
        if (taken.moments == 0) return;
        if (first.* == null) first.* = taken.place;
        const expected = first.*.?.nanoseconds + sound.durationOf(heard.items.len / channels).nanoseconds;
        // A place is a count of moments, rounded down to a nanosecond at
        // each read.
        try testing.expectApproxEqAbs(@as(f64, @floatFromInt(expected)), @as(f64, @floatFromInt(taken.place.nanoseconds)), 1000);
        try heard.appendSlice(testing.allocator, out[0 .. taken.moments * channels]);
    }
}

/// How many moments of `format` an output takes at `rate` while a picture
/// of the samples shows, which is for a twenty-fifth of a second of the
/// file.
fn momentsBeside(format: Sound.Format, rate: f64) usize {
    return @intFromFloat(@round(@as(f64, @floatFromInt(format.sample_rate)) / 25 / rate));
}

/// How often the samples' tone rises through zero between `from` and `to`
/// seconds of the file: 440 times a second in the first second, and 110
/// more in each second after it, as `examples/video/make.sh` makes it.
fn tonesBetween(from: f64, to: f64) f64 {
    var rises: f64 = 0;
    for (0..4) |second| {
        const start: f64 = @floatFromInt(second);
        const span = @min(to, start + 1) - @max(from, start);
        if (span > 0) rises += span * (440 + 110 * start);
    }
    return rises;
}

/// How often the left channel of `samples` rises through zero.
fn risesOf(samples: []const f32, channels: usize) usize {
    var rises: usize = 0;
    var index = channels;
    while (index < samples.len) : (index += channels) {
        if (samples[index - channels] < 0 and samples[index] >= 0) rises += 1;
    }
    return rises;
}

test "a file's sound comes out as its tones, resampled, in order and as far as its pictures" {
    const io = testing.io;
    const gpa = testing.allocator;
    const format: Sound.Format = .{ .sample_rate = 44_100, .channel_count = 2 };
    for ([_][]const u8{ "clip.mp4", "clip.mkv", "clip.webm", "hevc.mkv" }) |name| {
        var dir = try Io.Dir.cwd().openDir(io, samples_dir, .{});
        defer dir.close(io);
        var file = try File.openPath(gpa, io, dir, name, .{ .sound = format });
        defer file.deinit(gpa);
        const sound = file.sound.?;
        _ = sound.sync(io, true);
        try file.begin(gpa, .{});

        var picture: Player.Picture = .{};
        defer picture.deinit(gpa);
        var heard: std.ArrayList(f32) = .empty;
        defer heard.deinit(gpa);
        var first: ?Io.Duration = null;
        // Two seconds of pictures.
        for (0..50) |_| {
            try testing.expect(try file.next(gpa, &picture, .{}));
            try readSound(sound, &heard, &first);
        }
        try testing.expectEqual(0, sound.dropped);
        // A file keeps its sound near its pictures, here within a second
        // ahead, and the sound is decoded as it comes.
        const ahead = first.?.nanoseconds + sound.durationOf(heard.items.len / format.channel_count).nanoseconds - picture.time.nanoseconds;
        try testing.expect(ahead > 0 and ahead < std.time.ns_per_s);
        // A codec starts its sound a few milliseconds off the file's start.
        try testing.expectApproxEqAbs(0.0, @as(f64, @floatFromInt(first.?.toMilliseconds())), 30);
        const moments = heard.items.len / format.channel_count;
        const seconds = @as(f64, @floatFromInt(moments)) / @as(f64, @floatFromInt(format.sample_rate));
        // The tone of each second of the file, the same in both channels.
        // A codec smears the step from one tone to the next over a wave
        // or two.
        const rises: f64 = @floatFromInt(risesOf(heard.items, format.channel_count));
        const starts = @as(f64, @floatFromInt(first.?.nanoseconds)) / std.time.ns_per_s;
        try testing.expectApproxEqAbs(tonesBetween(starts, starts + seconds), rises, 6);
        var loudest: f32 = 0;
        for (0..moments) |moment| {
            try testing.expectEqual(heard.items[moment * 2], heard.items[moment * 2 + 1]);
            loudest = @max(loudest, @abs(heard.items[moment * 2]));
        }
        try testing.expect(loudest > 0.05);

        // After a seek the sound starts at the place sought.
        try file.seek(.fromMilliseconds(3000));
        _ = sound.sync(io, true);
        heard.clearRetainingCapacity();
        first = null;
        while (try file.next(gpa, &picture, .{})) try readSound(sound, &heard, &first);
        try readSound(sound, &heard, &first);
        // The first sound at or after the place. A WebM seeks to the
        // cluster of a key frame, and its sound goes on with the packet
        // after that, some milliseconds in.
        const late = first.?.nanoseconds - 3000 * std.time.ns_per_ms;
        try testing.expect(late >= 0 and late <= 30 * std.time.ns_per_ms);
        const rest = @as(f64, @floatFromInt(heard.items.len / format.channel_count)) / @as(f64, @floatFromInt(format.sample_rate));
        try testing.expectApproxEqAbs(1.0, rest, 0.06);
        // The tone of the fourth second.
        try testing.expectApproxEqAbs(770.0 * rest, @as(f64, @floatFromInt(risesOf(heard.items, format.channel_count))), 6);
        try testing.expectEqual(0, sound.dropped);
    }
}

test "a file's sound is titled with the file's name unless its label says a title" {
    const named = try openSample("clip.mkv", .{ .sound = .{}, .label = .{ .app_id = "dev.zui.test" } });
    defer named.destroy();
    try testing.expectEqualStrings("clip.mkv", named.sound.?.label.title.?);
    try testing.expectEqualStrings("dev.zui.test", named.sound.?.label.app_id.?);
    const titled = try openSample("clip.mkv", .{ .sound = .{}, .label = .{ .title = "A film" } });
    defer titled.destroy();
    try testing.expectEqualStrings("A film", titled.sound.?.label.title.?);
    try testing.expectEqual(null, titled.sound.?.label.app_id);
}

test "a player opened with no sound format decodes no sound" {
    const player = try openSample("clip.mp4", .{});
    defer player.destroy();
    try testing.expect(player.info.has_sound);
    try testing.expectEqual(null, player.sound);
    try testing.expectEqual(null, player.source.file.sound_decoder);
}

test "a player of a file gives its output the sound of the place it plays, and follows it" {
    const io = testing.io;
    const player = try openSample("clip.mkv", .{ .sound = .{} });
    defer player.destroy();
    const sound = player.sound.?;
    player.begin(.{});
    player.play();
    player.waitQueued(Player.queue_len);
    try testing.expect(player.step(at(0)));
    _ = player.nextDue(at(0));

    // Ten milliseconds of two channels at 48 kHz, which the output says
    // the speaker plays 25 ms into the window's clock.
    var out: [960]f32 = undefined;
    const taken = sound.read(io, &out);
    try testing.expectEqual(480, taken.moments);
    try testing.expectApproxEqAbs(0.0, @as(f64, @floatFromInt(taken.place.toMilliseconds())), 30);
    sound.noteHeard(io, taken.serial, taken.place, at(25));
    _ = player.step(at(40));
    try testing.expectEqual(taken.place.toMilliseconds() + 15, player.position().toMilliseconds());

    // A seek gives no sound until the picture of the place shows, and then
    // the sound of that place.
    player.seek(.fromMilliseconds(2000));
    try testing.expectEqual(0, sound.read(io, &out).moments);
    player.waitQueued(Player.queue_len);
    try testing.expect(player.step(at(80)));
    try testing.expectEqual(50, try numberOf(player.showing().?));
    _ = player.nextDue(at(80));
    const after = sound.read(io, &out);
    try testing.expectEqual(480, after.moments);
    const late = after.place.nanoseconds - 2000 * std.time.ns_per_ms;
    try testing.expect(late >= 0 and late <= 30 * std.time.ns_per_ms);
}

/// Reads what `sound` holds onto the end of `heard`, `limit` moments at
/// most, and checks that each read starts at the place in the file that
/// the sound read before it reached, when all of it was stretched to play
/// at `rate`.
fn readStretched(sound: *Sound, heard: *std.ArrayList(f32), first: *?Io.Duration, rate: f64, limit: ?usize) !void {
    const channels = sound.format.channel_count;
    const sample_rate: f64 = @floatFromInt(sound.format.sample_rate);
    var out: [4096]f32 = undefined;
    var left = limit orelse std.math.maxInt(usize);
    while (left != 0) {
        const taken = sound.read(testing.io, out[0 .. @min(left, out.len / channels) * channels]);
        left -= taken.moments;
        if (taken.moments == 0) return;
        if (first.* == null) first.* = taken.place;
        const moments: f64 = @floatFromInt(heard.items.len / channels);
        const expected = @as(f64, @floatFromInt(first.*.?.nanoseconds)) + moments * rate / sample_rate * std.time.ns_per_s;
        try testing.expectApproxEqAbs(expected, @as(f64, @floatFromInt(taken.place.nanoseconds)), 1000);
        try heard.appendSlice(testing.allocator, out[0 .. taken.moments * channels]);
    }
}

test "a file's sound at another rate comes out as its tones at their own pitch, each for its second divided by the rate" {
    const io = testing.io;
    const gpa = testing.allocator;
    const format: Sound.Format = .{ .sample_rate = 44_100, .channel_count = 2 };
    const sample_rate: f64 = @floatFromInt(format.sample_rate);
    for ([_][]const u8{ "clip.mp4", "clip.webm" }) |name| {
        for ([_]f32{ 2, 0.5, 4, 0.25 }) |rate| {
            errdefer std.debug.print("{s} at a rate of {d}\n", .{ name, rate });
            var dir = try Io.Dir.cwd().openDir(io, samples_dir, .{});
            defer dir.close(io);
            var file = try File.openPath(gpa, io, dir, name, .{ .sound = format });
            defer file.deinit(gpa);
            const sound = file.sound.?;
            _ = sound.sync(io, true);
            try file.setRate(gpa, rate);
            try file.begin(gpa, .{});

            var picture: Player.Picture = .{};
            defer picture.deinit(gpa);
            var heard: std.ArrayList(f32) = .empty;
            defer heard.deinit(gpa);
            var first: ?Io.Duration = null;
            const ahead = File.sound_ahead.nanoseconds;
            while (try file.next(gpa, &picture, .{})) {
                // With each picture the sound has a fifth of a second to
                // play, though the filter holds some back, and not much
                // more, though the file keeps a second of sound in one
                // piece. The last of the file has no more.
                const held = sound.waiting(io).nanoseconds;
                errdefer std.debug.print("{d} ns of sound beside the picture of {d} ms\n", .{ held, picture.time.toMilliseconds() });
                if (!file.has_read_all) try testing.expect(held >= ahead);
                if (!file.is_sound_ended) try testing.expect(held <= ahead * 2);
                // An output takes the sound beside the picture.
                try readStretched(sound, &heard, &first, rate, momentsBeside(format, rate));
            }
            // What waits after the last picture comes as the sound empties.
            while (try file.topUp(gpa)) try readStretched(sound, &heard, &first, rate, null);
            try readStretched(sound, &heard, &first, rate, null);
            try testing.expectEqual(0, sound.dropped);
            try testing.expectApproxEqAbs(0.0, @as(f64, @floatFromInt(first.?.toMilliseconds())), 30);

            // Four seconds of the file, in four seconds divided by the
            // rate. The filter gives the last of a sound as it is, so the
            // whole is off by some hundredths of a second.
            const moments = heard.items.len / format.channel_count;
            const seconds = @as(f64, @floatFromInt(moments)) / sample_rate;
            const starts = @as(f64, @floatFromInt(first.?.nanoseconds)) / std.time.ns_per_s;
            try testing.expectApproxEqAbs(4.0 - starts, seconds * rate, 0.08);

            // The tone of each second of the file, at its own pitch: as
            // many waves in a second of the output as in a second of the
            // file, from a tenth of the file's second in to nine tenths.
            for (0..4) |second| {
                const from = (@as(f64, @floatFromInt(second)) + 0.1 - starts) / rate;
                const to = (@as(f64, @floatFromInt(second)) + 0.9 - starts) / rate;
                const start: usize = @intFromFloat(from * sample_rate);
                const end: usize = @min(moments, @as(usize, @intFromFloat(to * sample_rate)));
                const rises: f64 = @floatFromInt(risesOf(heard.items[start * format.channel_count .. end * format.channel_count], format.channel_count));
                const pitch = 440 + 110 * @as(f64, @floatFromInt(second));
                errdefer std.debug.print("second {d}: {d} rises in {d} s\n", .{ second, rises, to - from });
                try testing.expectApproxEqAbs(pitch * (to - from), rises, 3);
            }
            var loudest: f32 = 0;
            for (0..moments) |moment| {
                try testing.expectApproxEqAbs(heard.items[moment * 2], heard.items[moment * 2 + 1], 1e-4);
                loudest = @max(loudest, @abs(heard.items[moment * 2]));
            }
            try testing.expect(loudest > 0.05);
        }
    }
}

test "a seek in a file at another rate starts its sound anew at the place sought" {
    const io = testing.io;
    const gpa = testing.allocator;
    const format: Sound.Format = .{ .sample_rate = 44_100, .channel_count = 2 };
    for ([_]f32{ 2, 0.5 }) |rate| {
        errdefer std.debug.print("at a rate of {d}\n", .{rate});
        var dir = try Io.Dir.cwd().openDir(io, samples_dir, .{});
        defer dir.close(io);
        var file = try File.openPath(gpa, io, dir, "clip.mkv", .{ .sound = format });
        defer file.deinit(gpa);
        const sound = file.sound.?;
        _ = sound.sync(io, true);
        try file.setRate(gpa, rate);
        try file.begin(gpa, .{});
        var picture: Player.Picture = .{};
        defer picture.deinit(gpa);
        // Some pictures of the first second, whose sound the filter holds
        // a part of.
        for (0..10) |_| try testing.expect(try file.next(gpa, &picture, .{}));
        try testing.expect(file.stretch != null);

        try file.seek(.fromMilliseconds(3000));
        try testing.expectEqual(null, file.stretch);
        sound.reset(io, .fromMilliseconds(3000));
        _ = sound.sync(io, true);
        var heard: std.ArrayList(f32) = .empty;
        defer heard.deinit(gpa);
        var first: ?Io.Duration = null;
        while (try file.next(gpa, &picture, .{})) try readStretched(sound, &heard, &first, rate, momentsBeside(format, rate));
        while (try file.topUp(gpa)) try readStretched(sound, &heard, &first, rate, null);
        try readStretched(sound, &heard, &first, rate, null);
        const late = first.?.nanoseconds - 3000 * std.time.ns_per_ms;
        try testing.expect(late >= 0 and late <= 30 * std.time.ns_per_ms);
        // The fourth second and nothing of the first: its tone alone, for
        // a second divided by the rate.
        const rest = @as(f64, @floatFromInt(heard.items.len / format.channel_count)) / @as(f64, @floatFromInt(format.sample_rate));
        try testing.expectApproxEqAbs(1.0, rest * rate, 0.08);
        try testing.expectApproxEqAbs(770.0 * rest, @as(f64, @floatFromInt(risesOf(heard.items, format.channel_count))), 8);
        try testing.expectEqual(0, sound.dropped);
    }
}

test "a file whose rate changes ends the stretched sound where the sound of the new rate starts, with no step between them" {
    const io = testing.io;
    const gpa = testing.allocator;
    const format: Sound.Format = .{ .sample_rate = 44_100, .channel_count = 2 };
    const sample_rate: f64 = @floatFromInt(format.sample_rate);
    var dir = try Io.Dir.cwd().openDir(io, samples_dir, .{});
    defer dir.close(io);
    var file = try File.openPath(gpa, io, dir, "clip.mkv", .{ .sound = format });
    defer file.deinit(gpa);
    const sound = file.sound.?;
    _ = sound.sync(io, true);
    try file.begin(gpa, .{});
    var picture: Player.Picture = .{};
    defer picture.deinit(gpa);
    var heard: std.ArrayList(f32) = .empty;
    defer heard.deinit(gpa);

    // Each part of the file at a rate of its own. A part's sound starts
    // at the place where the part before it ended.
    var ends: f64 = 0;
    var last: f32 = 0;
    var step: f32 = 0;
    const rates = [_]f32{ 1, 2, 0.5, 4, 0.25 };
    for (rates, 0..) |rate, part| {
        errdefer std.debug.print("part {d} at a rate of {d}\n", .{ part, rate });
        var of_part: std.ArrayList(f32) = .empty;
        defer of_part.deinit(gpa);
        var first: ?Io.Duration = null;
        for (0..12) |_| {
            try testing.expect(try file.next(gpa, &picture, .{}));
            try readStretched(sound, &of_part, &first, rate, momentsBeside(format, rate));
        }
        // The next rate ends the stretch, which gives all it held back
        // at once, as the last of this part. The sound decoded that it
        // has not had waits for the stretch of the next rate.
        if (part + 1 < rates.len) {
            try file.setRate(gpa, rates[part + 1]);
            try testing.expectEqual(null, file.stretch);
            // Of the sound decoded ahead at the file's own rate, the
            // output keeps a fifth of a second, and the rest waits for
            // the stretch.
            if (rate == 1) {
                try testing.expect(sound.waiting(io).nanoseconds <= File.sound_ahead.nanoseconds + std.time.ns_per_ms);
                try testing.expect(file.waiting.items.len != 0);
            }
            try readStretched(sound, &of_part, &first, rate, null);
        }
        const starts = @as(f64, @floatFromInt(first.?.nanoseconds)) / std.time.ns_per_s;
        if (part != 0) {
            // The filter gives the last of its sound as it is, not
            // stretched, so the place counted from what came out is off
            // by some milliseconds at the end of a stretch, the more the
            // further the rate is from one.
            try testing.expectApproxEqAbs(ends, starts, 0.04);
            // The tone goes on in its wave: no sample is further from the
            // one before it than the tone ever steps.
            try testing.expect(@abs(of_part.items[0] - last) <= step * 1.5);
        }
        for (0..of_part.items.len / 2 - 1) |moment| step = @max(step, @abs(of_part.items[moment * 2 + 2] - of_part.items[moment * 2]));
        try heard.appendSlice(gpa, of_part.items);
        ends = starts + @as(f64, @floatFromInt(of_part.items.len / 2)) * rate / sample_rate;
        last = of_part.items[of_part.items.len - 2];
    }
    // At the file's own rate again the sound that waited for the stretch
    // goes on as it is, after the last of the stretch, to the file's end.
    try file.setRate(gpa, 1);
    try testing.expectEqual(null, file.stretch);
    try testing.expectEqual(0, file.waiting.items.len);
    var out: [4096]f32 = undefined;
    var has_more = true;
    while (true) {
        const taken = sound.read(io, &out);
        try heard.appendSlice(gpa, out[0 .. taken.moments * 2]);
        if (taken.moments != 0) continue;
        if (!has_more) break;
        has_more = try file.next(gpa, &picture, .{});
    }
    try testing.expectEqual(0, sound.dropped);
    // The file went by at one rate and another, and its last tone is
    // heard at the end: here in the tenth of a second before the last,
    // since a codec's last sound trails off.
    const tenth = format.sample_rate / 10 * 2;
    try testing.expectApproxEqAbs(77.0, @as(f64, @floatFromInt(risesOf(heard.items[heard.items.len - 2 * tenth ..][0..tenth], 2))), 2);
    // And none inside the whole.
    for (0..heard.items.len / 2 - 1) |moment| {
        try testing.expect(@abs(heard.items[moment * 2 + 2] - heard.items[moment * 2]) <= step * 1.5);
    }
}

/// What an output does with `player`'s sound for `spans` hundredths of a
/// second of the window's clock from `from` on: it takes a hundredth of a
/// second of sound, says that the speaker plays it 20 ms later, and the
/// window shows a frame. Returns the time it came to.
fn playFor(player: *Player, from: i64, spans: usize) !i64 {
    const io = testing.io;
    const sound = player.sound.?;
    var out: [960]f32 = undefined;
    var now = from;
    for (0..spans) |_| {
        player.waitQueued(Player.queue_len);
        _ = player.step(at(now));
        const taken = sound.read(io, &out);
        if (taken.moments != 0) sound.noteHeard(io, taken.serial, taken.place, at(now + 20));
        now += 10;
    }
    return now;
}

test "a player of a file plays its sound at the rate set, and at a rate set while it plays once the sound before it is out" {
    const player = try openSample("clip.mkv", .{ .sound = .{} });
    defer player.destroy();
    const sound = player.sound.?;
    player.setRate(2);
    player.begin(.{});
    player.play();
    player.waitQueued(Player.queue_len);
    try testing.expect(player.step(at(0)));
    _ = player.nextDue(at(0));

    // Half a second at twice the rate is a second of the file.
    var now = try playFor(player, 0, 50);
    try testing.expectEqual(2, player.clock.rate);
    try testing.expectApproxEqAbs(1000.0, @as(f64, @floatFromInt(player.position().toMilliseconds())), 60);
    try testing.expectEqual(0, player.stats.turns);
    const starved = sound.starved;

    // At half the rate the sound that was decoded for twice the rate
    // plays out first, and then the clock turns with the sound.
    player.setRate(0.5);
    const before = player.position().toMilliseconds();
    now = try playFor(player, now, 60);
    try testing.expectEqual(0.5, player.clock.rate);
    try testing.expectEqual(1, player.stats.turns);
    // The filter gives the last of the sound it ends as it is.
    try testing.expect(player.stats.turned_max.toMilliseconds() <= 20);
    // Six tenths of a second went by: some at twice the rate and the rest
    // at half of it, so the file went on by more than three tenths of a
    // second and by less than twelve.
    const went = player.position().toMilliseconds() - before;
    try testing.expect(went > 300 and went < 1200);

    // And back at the file's own rate, where no filter runs.
    player.setRate(1);
    now = try playFor(player, now, 60);
    try testing.expectEqual(1, player.clock.rate);
    try testing.expectEqual(2, player.stats.turns);
    try testing.expectEqual(null, player.source.file.stretch);
    // The output never ran dry, and nothing of the sound was left out.
    try testing.expectEqual(starved, sound.starved);
    try testing.expectEqual(0, sound.dropped);
    try testing.expectEqual(0, player.stats.stalls);
}

/// Where the files of `examples/video/compat.sh` are, which hold what
/// people's files hold beyond the samples.
const compat_dir = "examples/video/compat";

fn openCompat(name: []const u8, file_options: File.Options) !File {
    var dir = try Io.Dir.cwd().openDir(testing.io, compat_dir, .{});
    defer dir.close(testing.io);
    return File.openPath(testing.allocator, testing.io, dir, name, file_options);
}

/// The number of a picture in planes of `examples/video/compat.sh`, whose
/// left half says its ones above its tens in grays of luma 20 and 20 more
/// for each one.
fn numberInPlanes(picture: *const Player.Picture) !u32 {
    try testing.expectEqual(.planes, picture.format);
    var digits: [2]u32 = undefined;
    for (&digits, [2]usize{ picture.height / 4, picture.height * 3 / 4 }) |*digit, y| {
        const index = y * picture.width + picture.width / 4;
        // A sample of more than 8 bits has them at the top of 16.
        const luma: f32 = if (picture.sampleLen() == 2)
            @as(f32, @floatFromInt(std.mem.readInt(u16, picture.luma()[index * 2 ..][0..2], .little))) / 256
        else
            @floatFromInt(picture.luma()[index]);
        digit.* = @intFromFloat(@round((luma - 20) / 20));
        try testing.expectApproxEqAbs(@as(f32, @floatFromInt(digit.*)) * 20 + 20, luma, 4);
    }
    return digits[1] * 10 + digits[0];
}

test "a file whose texels are not square shows as wide and as high as mpv shows it" {
    const cases = [_]struct { name: []const u8, stored: [2]u32, shown: [2]u32 }{
        // A wide DVD, 32:27, grows across, and a narrow one, 8:9, down.
        .{ .name = "sar-dvd-wide.mp4", .stored = .{ 180, 120 }, .shown = .{ 213, 120 } },
        .{ .name = "sar-dvd-narrow.mp4", .stored = .{ 180, 120 }, .shown = .{ 180, 135 } },
        // HDV, 4:3 in the stream, and a shape only the container says.
        .{ .name = "sar-hdv.mp4", .stored = .{ 240, 180 }, .shown = .{ 320, 180 } },
        .{ .name = "sar-container.mkv", .stored = .{ 160, 120 }, .shown = .{ 320, 120 } },
        // The shape is of the stored picture, which then turns.
        .{ .name = "sar-turned.mp4", .stored = .{ 180, 120 }, .shown = .{ 120, 213 } },
        .{ .name = "h264.mov", .stored = .{ 160, 120 }, .shown = .{ 160, 120 } },
    };
    for (cases) |case| {
        var dir = try Io.Dir.cwd().openDir(testing.io, compat_dir, .{});
        defer dir.close(testing.io);
        const player = try Player.openPath(testing.allocator, testing.io, dir, case.name, .{});
        defer player.destroy();
        try testing.expectEqual(case.stored, [2]u32{ player.info.width, player.info.height });
        try testing.expectEqual(case.shown, player.size());
    }
}

test "a file deeper than 8 bits keeps its bits in planes for a renderer that draws them" {
    const cases = [_]struct { name: []const u8, depth: u8, chroma_shift: [2]u1 }{
        .{ .name = "h264-10.mp4", .depth = 10, .chroma_shift = .{ 1, 1 } },
        .{ .name = "hevc-10.mkv", .depth = 10, .chroma_shift = .{ 1, 1 } },
        .{ .name = "vp9-12.webm", .depth = 12, .chroma_shift = .{ 1, 1 } },
        .{ .name = "h264-422-10.mkv", .depth = 10, .chroma_shift = .{ 1, 0 } },
        .{ .name = "h264-444-10.mkv", .depth = 10, .chroma_shift = .{ 0, 0 } },
        .{ .name = "prores.mov", .depth = 10, .chroma_shift = .{ 1, 0 } },
    };
    for (cases) |case| {
        var file = try openCompat(case.name, .{ .decodes_on_gpu = false });
        defer file.deinit(testing.allocator);
        const deep: Player.Target = .{ .format = .planes, .is_deep = true };
        try file.begin(testing.allocator, deep);
        var picture: Player.Picture = .{};
        defer picture.deinit(testing.allocator);
        var count: u32 = 0;
        // Whether a sample has a bit under its top eight, which a picture
        // rounded to 8 bits has not.
        var has_low_bits = false;
        while (try file.next(testing.allocator, &picture, deep)) : (count += 1) {
            try testing.expectEqual(case.depth, picture.color.depth);
            try testing.expectEqual(2, picture.sampleLen());
            try testing.expectEqual(case.chroma_shift, picture.chroma_shift);
            const pairs = picture.chromaSize();
            try testing.expectEqual([2]u32{ @as(u32, 160) >> case.chroma_shift[0], @as(u32, 120) >> case.chroma_shift[1] }, pairs);
            try testing.expectEqual((160 * 120 + 2 * @as(usize, pairs[0]) * pairs[1]) * 2, picture.bytes.len);
            try testing.expectEqual(count, try numberInPlanes(&picture));
            var at_sample: usize = 0;
            while (at_sample < picture.bytes.len) : (at_sample += 2) {
                const sample = std.mem.readInt(u16, picture.bytes[at_sample..][0..2], .little);
                if (sample & 0x00c0 != 0) has_low_bits = true;
                // Nothing is under the file's own bits.
                try testing.expectEqual(0, sample & ((@as(u16, 1) << @intCast(16 - case.depth)) - 1));
            }
        }
        try testing.expectEqual(50, count);
        try testing.expect(has_low_bits);
    }
    // A renderer that draws only bytes gets bytes.
    var file = try openCompat("h264-10.mp4", .{ .decodes_on_gpu = false });
    defer file.deinit(testing.allocator);
    const shallow: Player.Target = .{ .format = .planes };
    try file.begin(testing.allocator, shallow);
    var picture: Player.Picture = .{};
    defer picture.deinit(testing.allocator);
    try testing.expect(try file.next(testing.allocator, &picture, shallow));
    try testing.expectEqual(8, picture.color.depth);
    try testing.expectEqual(1, picture.sampleLen());
    try testing.expectEqual(160 * 120 + 2 * 80 * 60, picture.bytes.len);
}

test "a file of red, green and blue reaches a renderer of planes as it is" {
    for ([_][]const u8{ "h264-rgb.mkv", "anim.gif" }) |name| {
        var file = try openCompat(name, .{ .decodes_on_gpu = false });
        defer file.deinit(testing.allocator);
        const target: Player.Target = .{ .format = .planes, .is_deep = true };
        try file.begin(testing.allocator, target);
        var picture: Player.Picture = .{};
        defer picture.deinit(testing.allocator);
        try testing.expect(try file.next(testing.allocator, &picture, target));
        try testing.expectEqual(.rgba, picture.format);
        try testing.expectEqual(160 * 120 * 4, picture.bytes.len);
        // The top bar of the right half is white, which red, green and
        // blue say with no matrix between.
        const white = picture.bytes[(10 * 160 + 85) * 4 ..][0..4];
        for (white[0..3]) |channel| try testing.expect(channel >= 250);
    }
}

test "a file takes the matrix and the range it names, and mpv's for its size where it names none" {
    const cases = [_]struct { name: []const u8, space: Player.Color.Space, is_full_range: bool = false }{
        .{ .name = "matrix-601.mp4", .space = .bt601 },
        .{ .name = "matrix-709.mp4", .space = .bt709 },
        .{ .name = "matrix-2020.mp4", .space = .bt2020 },
        .{ .name = "range-full.mp4", .space = .bt601, .is_full_range = true },
        .{ .name = "mjpeg.mov", .space = .bt601, .is_full_range = true },
        // No matrix named: BT.709 from 1280 across or over 576 rows.
        .{ .name = "unnamed-480.mp4", .space = .bt601 },
        .{ .name = "unnamed-720.mp4", .space = .bt709 },
        .{ .name = "unnamed-scope.mp4", .space = .bt709 },
    };
    for (cases) |case| {
        var file = try openCompat(case.name, .{ .decodes_on_gpu = false });
        defer file.deinit(testing.allocator);
        const target: Player.Target = .{ .format = .planes };
        try file.begin(testing.allocator, target);
        var picture: Player.Picture = .{};
        defer picture.deinit(testing.allocator);
        try testing.expect(try file.next(testing.allocator, &picture, target));
        try testing.expectEqual(case.space, picture.color.space);
        try testing.expectEqual(case.is_full_range, picture.color.is_full_range);
        // JPEG has its color differences in the middle of their texels,
        // and the others level with the left one.
        try testing.expectEqual(@as(Player.Picture.Siting, if (case.is_full_range and std.mem.eql(u8, case.name, "mjpeg.mov")) .center else .left), picture.siting);
    }
}

test "a picture decoded as RGBA has the colors of its matrix, with its color differences where they lie" {
    // The bars of the right half are white, yellow, cyan, green, magenta,
    // red, blue and black at full strength, ten texels each, in every
    // matrix and range the set has.
    const bars = [_][3]u8{ .{ 255, 255, 255 }, .{ 255, 255, 0 }, .{ 0, 255, 255 }, .{ 0, 255, 0 }, .{ 255, 0, 255 }, .{ 255, 0, 0 }, .{ 0, 0, 255 }, .{ 0, 0, 0 } };
    for ([_][]const u8{ "matrix-601.mp4", "matrix-709.mp4", "matrix-2020.mp4", "range-full.mp4", "h264-10.mp4", "h264-444.mp4", "vp9-12.webm", "unnamed-480.mp4", "unnamed-720.mp4", "unnamed-scope.mp4" }) |name| {
        var file = try openCompat(name, .{ .decodes_on_gpu = false });
        defer file.deinit(testing.allocator);
        try file.begin(testing.allocator, .{});
        var picture: Player.Picture = .{};
        defer picture.deinit(testing.allocator);
        try testing.expect(try file.next(testing.allocator, &picture, .{}));
        try testing.expectEqual(.rgba, picture.format);
        const width: usize = picture.width;
        for (bars, 0..) |bar, index| {
            // The middle of a bar, where the color is flat.
            const x = width / 2 + index * (width / 16) + width / 32;
            const texel = picture.bytes[(picture.height / 2 * width + x) * 4 ..][0..4];
            errdefer std.debug.print("{s}: bar {d} is {any}\n", .{ name, index, texel[0..3].* });
            for (bar, texel[0..3]) |expected, got| try testing.expectApproxEqAbs(@as(f32, @floatFromInt(expected)), @as(f32, @floatFromInt(got)), 6);
        }
    }
}

test "a picture decoded as RGBA takes each texel's color differences from where the file has them" {
    // H.264 has a pair of color differences level with the left texel of
    // its two, so a texel of an even column has the pair of its column
    // unmixed across, at every edge between two bars.
    for ([_][]const u8{ "h264.mov", "h264-422.mp4" }) |name| {
        var planes: Player.Picture = .{};
        defer planes.deinit(testing.allocator);
        var rgba: Player.Picture = .{};
        defer rgba.deinit(testing.allocator);
        for ([2]*Player.Picture{ &planes, &rgba }, [2]Player.Target{ .{ .format = .planes }, .{} }) |picture, target| {
            var file = try openCompat(name, .{ .decodes_on_gpu = false });
            defer file.deinit(testing.allocator);
            try file.begin(testing.allocator, target);
            try testing.expect(try file.next(testing.allocator, picture, target));
        }
        try testing.expectEqual(Player.Picture.Siting.left, planes.siting);
        const matrix = planes.color.matrix();
        const pairs = planes.chromaSize();
        var column: usize = 80;
        var largest: f32 = 0;
        while (column < 160) : (column += 2) {
            // A row in the middle of its pair of rows has the pair's own
            // color differences where they are halved down too, since the
            // bars are the same on every row.
            const row: usize = 60;
            const luma: f32 = @as(f32, @floatFromInt(planes.luma()[row * 160 + column])) / 255;
            const pair = planes.chroma()[((row >> planes.chroma_shift[1]) * pairs[0] + column / 2) * 2 ..][0..2];
            const blue: f32 = @as(f32, @floatFromInt(pair[0])) / 255;
            const red: f32 = @as(f32, @floatFromInt(pair[1])) / 255;
            const texel = rgba.bytes[(row * 160 + column) * 4 ..][0..4];
            for (0..3) |channel| {
                const sum = matrix.columns[0][channel] * luma + matrix.columns[1][channel] * blue + matrix.columns[2][channel] * red + matrix.offset[channel];
                const expected = std.math.clamp(sum, 0, 1) * 255;
                largest = @max(largest, @abs(expected - @as(f32, @floatFromInt(texel[channel]))));
            }
        }
        errdefer std.debug.print("{s}: a texel is {d} from its own color differences\n", .{ name, largest });
        try testing.expect(largest <= 3);
    }
}

test "the streams of a file share its clock: late sound is heard late, and late pictures show late" {
    const format: Sound.Format = .{};
    {
        var file = try openCompat("late-sound.mkv", .{ .sound = format });
        defer file.deinit(testing.allocator);
        const sound = file.sound.?;
        _ = sound.sync(testing.io, true);
        try file.begin(testing.allocator, .{});
        var picture: Player.Picture = .{};
        defer picture.deinit(testing.allocator);
        var heard: std.ArrayList(f32) = .empty;
        defer heard.deinit(testing.allocator);
        var first: ?Io.Duration = null;
        var first_picture: ?Io.Duration = null;
        while (try file.next(testing.allocator, &picture, .{})) {
            if (first_picture == null) first_picture = picture.time;
            try readSound(sound, &heard, &first);
        }
        try testing.expectEqual(Io.Duration.zero, first_picture.?);
        // The sound starts half a second into the file.
        try testing.expectApproxEqAbs(500.0, @as(f64, @floatFromInt(first.?.toMilliseconds())), 30);
    }
    for ([_][]const u8{ "late-pictures.mkv", "late-pictures.mp4" }) |name| {
        var file = try openCompat(name, .{ .sound = format });
        defer file.deinit(testing.allocator);
        const sound = file.sound.?;
        _ = sound.sync(testing.io, true);
        try file.begin(testing.allocator, .{});
        var picture: Player.Picture = .{};
        defer picture.deinit(testing.allocator);
        var heard: std.ArrayList(f32) = .empty;
        defer heard.deinit(testing.allocator);
        var first: ?Io.Duration = null;
        try testing.expect(try file.next(testing.allocator, &picture, .{}));
        try readSound(sound, &heard, &first);
        // The first picture shows about half a second after the sound
        // starts.
        try testing.expectApproxEqAbs(520.0, @as(f64, @floatFromInt(picture.time.toMilliseconds())), 30);
        try testing.expectApproxEqAbs(0.0, @as(f64, @floatFromInt(first.?.toMilliseconds())), 30);
    }
}

test "a damaged file plays on from the next picture its decoder reads" {
    for ([_][]const u8{ "damaged.mp4", "damaged.mkv" }) |name| {
        var file = try openCompat(name, .{ .decodes_on_gpu = false });
        defer file.deinit(testing.allocator);
        try file.begin(testing.allocator, .{});
        var picture: Player.Picture = .{};
        defer picture.deinit(testing.allocator);
        var count: u32 = 0;
        var last: Io.Duration = .zero;
        while (try file.next(testing.allocator, &picture, .{})) : (count += 1) last = picture.time;
        // The damage starts in the middle, and pictures follow it.
        try testing.expect(count >= 30 and count < 50);
        try testing.expect(last.toMilliseconds() >= 1500);
    }
}

test "a file that is no video, is empty or lacks its index fails to open and says so" {
    for ([_][]const u8{ "not-video.mp4", "empty.mp4", "cut-index.mp4" }) |name| {
        try testing.expectError(error.InvalidData, openCompat(name, .{}));
    }
}

test "a file cut off in its middle plays what it has" {
    for ([_][]const u8{ "cut.mkv", "cut.mp4", "cut.ts" }) |name| {
        var file = try openCompat(name, .{ .decodes_on_gpu = false });
        defer file.deinit(testing.allocator);
        try file.begin(testing.allocator, .{});
        var picture: Player.Picture = .{};
        defer picture.deinit(testing.allocator);
        var count: u32 = 0;
        while (try file.next(testing.allocator, &picture, .{})) : (count += 1) {}
        try testing.expect(count >= 25);
    }
}

/// Brings the sound of a file with no picture left up until it ends,
/// reading it as an output would.
fn readToEnd(file: *File, heard: *std.ArrayList(f32), first: *?Io.Duration) !void {
    while (file.topsUp()) {
        const has_more = try file.topUp(testing.allocator);
        try readSound(file.sound.?, heard, first);
        if (!has_more) break;
    }
}

test "a file with only sound has no picture and plays its sound" {
    for ([_][]const u8{ "only-sound.mp3", "only-sound.m4a", "only-sound.opus", "only-sound.flac", "only-sound.wav" }) |name| {
        // Opened for no sound, it has nothing to play.
        try testing.expectError(error.NoVideo, openCompat(name, .{}));
        var file = try openCompat(name, .{ .sound = .{} });
        defer file.deinit(testing.allocator);
        const info = file.info();
        try testing.expectEqual([2]u32{ 0, 0 }, info.shownSize());
        try testing.expect(info.has_sound);
        try testing.expectApproxEqAbs(2.0, @as(f64, @floatFromInt(info.duration.?.nanoseconds)) / std.time.ns_per_s, 0.06);
        const sound = file.sound.?;
        _ = sound.sync(testing.io, true);
        try file.begin(testing.allocator, .{});
        var picture: Player.Picture = .{};
        defer picture.deinit(testing.allocator);
        try testing.expect(!try file.next(testing.allocator, &picture, .{}));
        // It keeps no more than a second ahead of what an output took.
        try testing.expect(sound.waiting(testing.io).nanoseconds <= File.sound_lead.nanoseconds + 200 * std.time.ns_per_ms);
        var heard: std.ArrayList(f32) = .empty;
        defer heard.deinit(testing.allocator);
        var first: ?Io.Duration = null;
        try readToEnd(&file, &heard, &first);
        // Two seconds of two channels: 440 rises in the first second and
        // 550 in the second.
        try testing.expectApproxEqAbs(2.0, @as(f64, @floatFromInt(heard.items.len / 2)) / 48_000, 0.06);
        try testing.expectApproxEqAbs(990.0, @as(f64, @floatFromInt(risesOf(heard.items, 2))), 12);
    }
}

test "a song with a cover shows the cover once each time it moves, and plays on" {
    // The song is four seconds, longer than the two that the sound's ring
    // holds, so a file that read past its one picture to its end before
    // the sound was taken would keep only the last two.
    var file = try openCompat("cover.mp3", .{ .sound = .{} });
    defer file.deinit(testing.allocator);
    try testing.expectEqual([2]u32{ 160, 120 }, file.info().shownSize());
    const sound = file.sound.?;
    _ = sound.sync(testing.io, true);
    try file.begin(testing.allocator, .{});
    var picture: Player.Picture = .{};
    defer picture.deinit(testing.allocator);
    try testing.expect(try file.next(testing.allocator, &picture, .{}));
    try testing.expectEqual(.rgba, picture.format);
    try testing.expectEqual(160, picture.width);
    try testing.expectEqual(Io.Duration.zero, picture.time);
    try testing.expect(!try file.next(testing.allocator, &picture, .{}));
    var heard: std.ArrayList(f32) = .empty;
    defer heard.deinit(testing.allocator);
    var first: ?Io.Duration = null;
    try readToEnd(&file, &heard, &first);
    try testing.expectApproxEqAbs(4.0, @as(f64, @floatFromInt(heard.items.len / 2)) / 48_000, 0.06);
    try testing.expectApproxEqAbs(0.0, @as(f64, @floatFromInt(first.?.nanoseconds)) / std.time.ns_per_s, 0.06);

    // From a second in, the cover shows from there, with the last three
    // seconds of the sound.
    try file.seek(.fromSeconds(1));
    _ = sound.sync(testing.io, true);
    try testing.expect(try file.next(testing.allocator, &picture, .{}));
    try testing.expectEqual(Io.Duration.fromSeconds(1), picture.time);
    try testing.expect(!try file.next(testing.allocator, &picture, .{}));
    heard.clearRetainingCapacity();
    first = null;
    try readToEnd(&file, &heard, &first);
    try testing.expectApproxEqAbs(3.0, @as(f64, @floatFromInt(heard.items.len / 2)) / 48_000, 0.06);
    try testing.expectApproxEqAbs(1.0, @as(f64, @floatFromInt(first.?.nanoseconds)) / std.time.ns_per_s, 0.06);
}

test "a player of a file with only sound plays to the file's end with nothing to show" {
    var dir = try Io.Dir.cwd().openDir(testing.io, compat_dir, .{});
    defer dir.close(testing.io);
    const player = try Player.openPath(testing.allocator, testing.io, dir, "only-sound.opus", .{ .sound = .{} });
    defer player.destroy();
    try testing.expectEqual([2]u32{ 0, 0 }, player.size());
    player.play();
    player.begin(.{});
    player.waitQueued(1);
    try testing.expect(!player.step(at(0)));
    try testing.expectEqual(null, player.showing());
    // The sound starts to flow at the next frame. The output of a test
    // says nothing of where the sound is, so the clock waits the hold
    // out, a fifth of a second, and then runs by itself to the end of the
    // file, which is the end of its sound.
    _ = player.step(at(100));
    _ = player.step(at(400));
    _ = player.step(at(1400));
    try testing.expectEqual(.playing, player.state);
    try testing.expectApproxEqAbs(1000.0, @as(f64, @floatFromInt(player.position().toMilliseconds())), 110);
    _ = player.step(at(2300));
    try testing.expectEqual(.playing, player.state);
    _ = player.step(at(2700));
    try testing.expectEqual(.ended, player.state);
    try testing.expectEqual(null, player.failed());
}

test "a file lists its sound tracks, and its options choose the one that plays" {
    for ([_][]const u8{ "two-tracks.mkv", "two-tracks.mp4" }) |name| {
        var dir = try Io.Dir.cwd().openDir(testing.io, compat_dir, .{});
        defer dir.close(testing.io);
        const player = try Player.openPath(testing.allocator, testing.io, dir, name, .{ .sound = .{} });
        defer player.destroy();
        try testing.expectEqual(2, player.trackCount());
        const first = player.track(0);
        const second = player.track(1);
        try testing.expectEqualStrings("eng", first.language.?);
        try testing.expectEqualStrings("deu", second.language.?);
        try testing.expectEqual(48_000, first.sample_rate);
        try testing.expect(first.channel_count >= 1);
        try testing.expect(first.codec.len != 0);
        if (std.mem.endsWith(u8, name, ".mkv")) {
            try testing.expectEqualStrings("Main", first.title.?);
            try testing.expectEqualStrings("Kommentar", second.title.?);
        }
        // With nothing chosen, the one the file marks plays, and the
        // first where it marks none above the other.
        const chosen = player.chosenTrack().?;
        if (std.mem.endsWith(u8, name, ".mkv")) {
            try testing.expectEqual(1, chosen);
            try testing.expect(second.is_default and !first.is_default);
        } else try testing.expectEqual(0, chosen);

        for (0..2) |wanted| {
            var file = try openCompat(name, .{ .sound = .{}, .track = wanted });
            defer file.deinit(testing.allocator);
            try testing.expectEqual(wanted, file.chosenTrack().?);
            const sound = file.sound.?;
            _ = sound.sync(testing.io, true);
            try file.begin(testing.allocator, .{});
            var picture: Player.Picture = .{};
            defer picture.deinit(testing.allocator);
            var heard: std.ArrayList(f32) = .empty;
            defer heard.deinit(testing.allocator);
            var first_heard: ?Io.Duration = null;
            while (try file.next(testing.allocator, &picture, .{})) try readSound(sound, &heard, &first_heard);
            try readSound(sound, &heard, &first_heard);
            // The first track is the tone of the set, 440 and 550 rises
            // in its two seconds, and the second one an octave higher.
            const rises: f64 = @floatFromInt(risesOf(heard.items, 2));
            try testing.expectApproxEqAbs(@as(f64, if (wanted == 0) 990 else 1980), rises, 30);
        }
        // A track the file has not plays no sound, as `--aid` of mpv.
        var file = try openCompat(name, .{ .sound = .{}, .track = 2 });
        defer file.deinit(testing.allocator);
        try testing.expectEqual(null, file.sound);
        try testing.expectEqual(null, file.chosenTrack());
    }
}

test "a file whose pictures change their size gives each picture its own" {
    var file = try openCompat("size-change.ts", .{ .decodes_on_gpu = false });
    defer file.deinit(testing.allocator);
    const target: Player.Target = .{ .format = .planes };
    try file.begin(testing.allocator, target);
    var picture: Player.Picture = .{};
    defer picture.deinit(testing.allocator);
    var small: u32 = 0;
    var large: u32 = 0;
    while (try file.next(testing.allocator, &picture, target)) {
        try testing.expectEqual(@as(usize, picture.width) * picture.height * 3 / 2, picture.bytes.len);
        if (picture.width == 160 and picture.height == 120) small += 1;
        if (picture.width == 240 and picture.height == 180) large += 1;
    }
    try testing.expect(small >= 20);
    try testing.expect(large >= 20);
}

const Ui = @import("../Ui.zig");
const TestWindow = @import("../testing.zig").Window;

/// A body that shows one player at its own size, which is nothing for a
/// file with only sound.
const Shown = struct {
    pub const Props = struct { player: *Player };

    pub fn render(_: *Shown, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.video(props.player, .{}, .{});
    }
};

test "a window plays a file with only sound through its output, and its clock stops at the file's end" {
    const gpa = testing.allocator;
    const io = testing.io;
    var dir = try Io.Dir.cwd().openDir(io, compat_dir, .{});
    defer dir.close(io);
    for ([_][]const u8{ "only-sound.opus", "only-sound.mp3" }) |name| {
        const player = try Player.openPath(gpa, io, dir, name, .{ .sound = .{} });
        defer player.destroy();
        var window: TestWindow = try .init(gpa, io, Shown, .{ .player = player }, .{ .size = .{ .w = 100, .h = 60 } });
        defer window.deinit();
        player.play();
        // What the platform does at each frame it takes: the clock, the
        // frame timers, and a frame when the window needs one. The
        // decoding task, once it runs, is given the time to decode.
        var now: i64 = 0;
        var flowed_at: ?i64 = null;
        var ended_at: ?i64 = null;
        while (now <= 3000) : (now += 50) {
            try window.runTimers(at(now));
            try window.runFrameTimers();
            if (window.needsFrame()) try window.frame();
            if (player.task != null) player.waitQueued(1);
            _ = window.nextDeadline();
            if (flowed_at == null and player.stats.flows != 0) flowed_at = now;
            if (ended_at == null and player.state == .ended) ended_at = now;
        }
        errdefer std.debug.print("{s}: the sound flowed at {?d} ms and the player ended at {?d} ms, at {d} ms\n", .{ name, flowed_at, ended_at, player.position().toMilliseconds() });
        // The sound flows into the output from the first frames on.
        try testing.expect((flowed_at orelse 3000) <= 200);
        try testing.expectEqual(.ending, player.flow);
        try testing.expectEqual(.ending, (player.output orelse return error.TestUnexpectedResult).mode);
        // The file is two seconds long, and the clock stops there.
        try testing.expect(ended_at != null and ended_at.? >= 2000 and ended_at.? <= 2400);
        try testing.expectApproxEqAbs(2000.0, @as(f64, @floatFromInt(player.position().toMilliseconds())), 60);
        try testing.expectEqual(1, player.stats.ends);
    }
}

test "a player of a video in memory seeks to its middle and back to its start" {
    const gpa = testing.allocator;
    const io = testing.io;
    for ([_][]const u8{ "clip.mp4", "clip.mkv", "clip.webm" }) |name| {
        var dir = try Io.Dir.cwd().openDir(io, samples_dir, .{});
        defer dir.close(io);
        const bytes = try dir.readFileAlloc(io, name, gpa, .unlimited);
        defer gpa.free(bytes);
        const player = try Player.openBytes(gpa, io, bytes, .{ .sound = .{} });
        defer player.destroy();
        try testing.expectApproxEqAbs(4.0, @as(f64, @floatFromInt(player.duration().?.nanoseconds)) / std.time.ns_per_s, 0.05);
        player.begin(.{});
        player.waitQueued(1);
        try testing.expect(player.step(at(0)));
        try testing.expectEqual(0, try numberOf(player.showing().?));

        // The middle, 2 seconds, is picture 50, a key frame.
        player.seek(.fromSeconds(2));
        player.waitQueued(1);
        try testing.expect(player.step(at(10)));
        errdefer std.debug.print("{s}: sought to 2 s, it shows picture {d} at {d} ms\n", .{ name, numberOf(player.showing().?) catch 0, player.showing().?.time.toMilliseconds() });
        try testing.expectEqual(50, try numberOf(player.showing().?));

        // And back to the start.
        player.seek(.zero);
        player.waitQueued(1);
        try testing.expect(player.step(at(20)));
        try testing.expectEqual(0, try numberOf(player.showing().?));
        try testing.expectEqual(null, player.failed());
    }
}

const Wake = @import("../input/Wake.zig");

/// A window's queue of wakes that counts the posts made after `destroy`
/// returned, which only a task that still ran could make.
const Watch = struct {
    queue: Wake = .init(note),
    is_destroyed: std.atomic.Value(bool) = .init(false),
    late_posts: std.atomic.Value(u32) = .init(0),

    fn note(queue: *Wake, _: Io) void {
        const watch: *Watch = @fieldParentPtr("queue", queue);
        if (watch.is_destroyed.load(.acquire)) _ = watch.late_posts.fetchAdd(1, .monotonic);
    }
};

/// How many threads of this process belong to an FFmpeg decoder, which
/// names each of its threads `av:<codec>:df<n>`, or null where the system
/// lists no threads by name.
fn decoderThreads(io: Io) !?usize {
    if (builtin.os.tag != .linux) return null;
    var tasks = try Io.Dir.openDirAbsolute(io, "/proc/self/task", .{ .iterate = true });
    defer tasks.close(io);
    var count: usize = 0;
    var entries = tasks.iterate();
    while (try entries.next(io)) |entry| {
        var path: [64]u8 = undefined;
        var name: [32]u8 = undefined;
        const comm = tasks.readFile(io, try std.mem.print(&path, "{s}/comm", .{entry.name}), &name) catch |err| switch (err) {
            // The thread ended since the directory was read.
            error.FileNotFound => continue,
            else => |e| return e,
        };
        if (std.mem.startsWith(u8, comm, "av:")) count += 1;
    }
    return count;
}

/// How many decoder threads are left once those that are ending have
/// ended. A thread that FFmpeg has joined may still be listed for a moment,
/// as the kernel wakes the join before it takes the thread away.
fn decoderThreadsLeft(io: Io) !?usize {
    var left = try decoderThreads(io) orelse return null;
    var tries: usize = 0;
    while (left != 0 and tries < 100) : (tries += 1) {
        io.sleep(.fromMilliseconds(1), .awake) catch {};
        left = (try decoderThreads(io)).?;
    }
    return left;
}

test "a player of bytes destroyed while a frame holds its picture reads none of them and decodes nothing once destroy returns, and the held picture stays until the frame lets it go" {
    const gpa = testing.allocator;
    const io = testing.io;
    var dir = try Io.Dir.cwd().openDir(io, samples_dir, .{});
    defer dir.close(io);
    const bytes = try dir.readFileAlloc(io, "hd.mp4", gpa, .unlimited);
    defer gpa.free(bytes);
    const player = try Player.openBytes(gpa, io, bytes, .{ .thread_count = 2 });
    var watch: Watch = .{};
    player.wake = &watch.queue;
    player.begin(.{});
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));
    const threads = try decoderThreads(io);
    // The decoder works on threads of its own while the video plays.
    if (threads) |count| try testing.expect(count >= 1);

    // A seek to a picture 59 after its key frame, at 8 s, gives the task
    // that much to decode before it has a picture to show, and the window
    // waits for it.
    player.seek(.fromMilliseconds(9950));
    try testing.expect(!player.step(at(10)));
    var tokens: [Wake.capacity]Wake.Token = undefined;
    _ = watch.queue.drain(io, &tokens);
    // A frame in flight holds the picture that shows, as the Vulkan
    // renderer holds one the GPU decoded.
    const slot = player.hold().?;
    const held = player.pictureAt(slot);
    const seen = std.hash.Wyhash.hash(0, held.bytes);

    player.destroy();
    watch.is_destroyed.store(true, .release);
    // As `std.testing.allocator` leaves memory it freed, so that a read of
    // the bytes decodes nothing they held.
    @memset(bytes, 0xaa);
    const threads_left = try decoderThreadsLeft(io);
    const is_kept = std.hash.Wyhash.hash(0, held.bytes) == seen;
    // The frame is done with the picture. On master the task still ran,
    // and the release waited for it to read the poisoned bytes to their
    // end and wake the window.
    player.release(slot);

    const late_posts = watch.late_posts.load(.acquire);
    errdefer std.debug.print("after destroy returned, the decoding task woke the window {d} times, and {?d} threads of the decoder were left\n", .{ late_posts, threads_left });
    try testing.expectEqual(0, late_posts);
    if (threads_left) |count| try testing.expectEqual(0, count);
    try testing.expect(is_kept);
}

const glibc = @import("ffi/glibc.zig");

/// The memory that glibc's arenas other than the main one keep resident,
/// in KiB: the mappings of `/proc/self/smaps` that are anonymous, writable
/// and private and start at a multiple of 64 MiB, the size glibc reserves
/// for each heap of such an arena. The decoder's threads each take one.
fn arenasResident(io: Io) !u64 {
    var file = try Io.Dir.openFileAbsolute(io, "/proc/self/smaps", .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.readerStreaming(io, &buffer);
    var total: u64 = 0;
    var is_arena = false;
    while (try reader.interface.takeDelimiter('\n')) |line| {
        var fields = std.mem.tokenizeScalar(u8, line, ' ');
        const first = fields.next() orelse continue;
        if (std.mem.eql(u8, first, "Rss:")) {
            if (is_arena) total += try std.fmt.parseInt(u64, fields.next() orelse continue, 10);
            continue;
        }
        // Another line of a mapping's, which ends its key with a colon.
        if (std.mem.endsWith(u8, first, ":")) continue;
        const dash = std.mem.findScalar(u8, first, '-') orelse continue;
        const start = try std.fmt.parseInt(u64, first[0..dash], 16);
        const perms = fields.next() orelse continue;
        // The offset, the device and the inode, and no path after them.
        for (0..3) |_| _ = fields.next();
        is_arena = std.mem.eql(u8, perms, "rw-p") and fields.next() == null and start % (64 << 20) == 0;
    }
    return total;
}

test "destroying the last player gives back to the system what the threads of its decoder left in glibc's arenas" {
    if (!glibc.is_linked or builtin.os.tag != .linux) return error.SkipZigTest;
    const gpa = testing.allocator;
    const io = testing.io;
    var dir = try Io.Dir.cwd().openDir(io, samples_dir, .{});
    defer dir.close(io);
    const bytes = try dir.readFileAlloc(io, "hd.mp4", gpa, .unlimited);
    defer gpa.free(bytes);
    // In software each of the decoder's threads keeps a copy of its state
    // in an arena of its own.
    const player = try Player.openBytes(gpa, io, bytes, .{ .decodes_on_gpu = false, .thread_count = 8 });
    player.begin(.{});
    player.waitQueued(Player.queue_len);
    const playing = try arenasResident(io);
    // The player is no window's, so no other player shows beside it.
    player.destroy();
    const closed = try arenasResident(io);
    // glibc shrinks an arena by itself when it frees a large block at the
    // arena's top, so the arenas may hold less after a close without a
    // trim. What destroy leaves is to be nothing a trim still gives back.
    _ = glibc.trim();
    const trimmed = try arenasResident(io);
    errdefer std.debug.print("glibc's arenas kept {d} KiB resident while the video played, {d} KiB once its player was destroyed, and {d} KiB after a trim\n", .{ playing, closed, trimmed });
    try testing.expect(closed <= trimmed + 1024);
}
