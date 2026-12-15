//! A source of pictures that are made up and not decoded: so many pictures
//! of one size, one each `frame_duration`, each of two colors that say
//! which picture it is.
//!
//! It gives a player something to play where there is no file and no
//! decoder: in the tests of `zui.video`, which then run in a build with no
//! FFmpeg, and in a program that tries its layout before it has a file.
//!
//! Its shape follows the readers of std (std/Io/Reader.zig): a struct of
//! plain fields that the caller fills in, and a call that takes the next
//! piece.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Player = @import("Player.zig");
const Made = @This();

width: u32,
height: u32,
/// How many pictures it has.
count: u32,
frame_duration: Io.Duration = .fromMilliseconds(40),
/// Quarter turns clockwise that show its pictures upright, as a phone's
/// file says them.
turns: u2 = 0,
/// The picture `next` makes.
at: u32 = 0,

pub fn info(made: *const Made) Player.Info {
    return .{
        .width = made.width,
        .height = made.height,
        .turns = made.turns,
        .duration = .fromNanoseconds(made.frame_duration.nanoseconds * made.count),
        .frame_duration = made.frame_duration,
    };
}

/// Makes the picture that shows at `place` the next one.
pub fn seek(made: *Made, place: Io.Duration) void {
    const index = @divFloor(@max(place.nanoseconds, 0), made.frame_duration.nanoseconds);
    made.at = @intCast(@min(index, made.count));
}

/// Makes the next picture in `picture`, in `format`, and returns whether
/// there was one.
pub fn next(made: *Made, gpa: Allocator, picture: *Player.Picture, format: Player.Format) Allocator.Error!bool {
    if (made.at >= made.count) return false;
    const index = made.at;
    made.at += 1;
    picture.time = .fromNanoseconds(made.frame_duration.nanoseconds * index);
    picture.width = made.width;
    picture.height = made.height;
    picture.color = .{ .space = .bt601, .is_full_range = true };
    const left, const right = colorsOf(index);
    switch (format) {
        .rgba, .gpu => {
            picture.format = .rgba;
            const bytes = try picture.reserve(gpa, @as(usize, made.width) * made.height * 4);
            for (0..made.height) |y| {
                const row = bytes[y * made.width * 4 ..][0 .. made.width * 4];
                for (0..made.width) |x| row[x * 4 ..][0..4].* = if (x < made.width / 2) left else right;
            }
        },
        .planes => {
            picture.format = .planes;
            picture.chroma_shift = .{ 1, 1 };
            picture.siting = .left;
            const pairs = (made.width + 1) / 2;
            const rows = (made.height + 1) / 2;
            const luma_len = @as(usize, made.width) * made.height;
            const bytes = try picture.reserve(gpa, luma_len + @as(usize, pairs) * 2 * rows);
            const left_yuv = yuvOf(left);
            const right_yuv = yuvOf(right);
            for (0..made.height) |y| {
                const row = bytes[y * made.width ..][0..made.width];
                @memset(row[0 .. made.width / 2], left_yuv[0]);
                @memset(row[made.width / 2 ..], right_yuv[0]);
            }
            for (0..rows) |y| {
                const row = bytes[luma_len + y * pairs * 2 ..][0 .. pairs * 2];
                for (0..pairs) |x| row[x * 2 ..][0..2].* = if (x * 2 < made.width / 2) left_yuv[1..3].* else right_yuv[1..3].*;
            }
        },
    }
    return true;
}

/// The colors of picture `index`, as RGBA: of its left half, and of its
/// right half. No two pictures of the first twenty-five share a left
/// color, and the right half is the left with green added, so that a test
/// reads from one pixel which picture shows and which half of it.
pub fn colorsOf(index: u32) [2][4]u8 {
    const step: u8 = @intCast((index % 25) * 10 + 10);
    return .{ .{ step, 0, 255 - step, 255 }, .{ step, 255, 255 - step, 255 } };
}

/// `rgba` as full-range BT.601 luma, blue difference and red difference.
fn yuvOf(rgba: [4]u8) [3]u8 {
    const r: f32 = @floatFromInt(rgba[0]);
    const g: f32 = @floatFromInt(rgba[1]);
    const b: f32 = @floatFromInt(rgba[2]);
    const y = 0.299 * r + 0.587 * g + 0.114 * b;
    return .{
        @intFromFloat(@round(y)),
        @intFromFloat(std.math.clamp(@round((b - y) / 1.772 + 128), 0, 255)),
        @intFromFloat(std.math.clamp(@round((r - y) / 1.402 + 128), 0, 255)),
    };
}

test "each picture has its time and its colors, and a seek goes to the picture at a place" {
    const gpa = std.testing.allocator;
    var made: Made = .{ .width = 4, .height = 2, .count = 3 };
    var picture: Player.Picture = .{};
    defer picture.deinit(gpa);

    try std.testing.expect(try made.next(gpa, &picture, .rgba));
    try std.testing.expectEqual(Io.Duration.zero, picture.time);
    try std.testing.expectEqualSlices(u8, &colorsOf(0)[0], picture.bytes[0..4]);
    try std.testing.expectEqualSlices(u8, &colorsOf(0)[1], picture.bytes[12..16]);

    made.seek(.fromMilliseconds(95));
    try std.testing.expect(try made.next(gpa, &picture, .rgba));
    try std.testing.expectEqual(Io.Duration.fromMilliseconds(80), picture.time);
    try std.testing.expectEqualSlices(u8, &colorsOf(2)[0], picture.bytes[0..4]);
    try std.testing.expect(!try made.next(gpa, &picture, .rgba));

    made.seek(.zero);
    try std.testing.expect(try made.next(gpa, &picture, .planes));
    try std.testing.expectEqual(4 * 2 + 4, picture.bytes.len);
}
