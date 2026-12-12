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

test "an MP4, an MKV and a WebM each decode to their hundred pictures in order" {
    for ([_][]const u8{ "clip.mp4", "clip.mkv", "clip.webm" }) |name| {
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
