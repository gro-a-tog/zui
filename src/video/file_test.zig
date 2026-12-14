//! Tests of a player that decodes the sample files of `examples/video/`,
//! which only a build with `-Dvideo` runs. `examples/video/make.sh` says
//! how each file was made and how a picture says which one it is.

const std = @import("std");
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
    const target: Player.Target = .{ .format = .nv12 };
    try file.begin(testing.allocator, target);
    var picture: Player.Picture = .{};
    defer picture.deinit(testing.allocator);
    for (0..24) |_| try testing.expect(try file.next(testing.allocator, &picture, target));
    // Picture 23: the ones patch is luma 80 and the tens patch luma 60.
    try testing.expectEqual(.nv12, picture.format);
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
