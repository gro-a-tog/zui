//! How the software renderer draws a video: the color of the player's
//! picture under a point of the record that stands for it.
//!
//! `Renderer.zig` walks the pixels of the record and blends what `colorAt`
//! returns, as it blends an image's texels. The picture is read where the
//! player keeps it, so the software renderer copies no picture: each pixel
//! it draws is read from the decoder's own bytes.
//!
//! It asks a player for pictures stored as RGBA when it first draws one,
//! since the decoder turns a whole picture's colors faster than this
//! turns them for each pixel. A picture in planes, which a player that
//! another renderer started first holds, it draws as that renderer does:
//! it mixes the luma of the four texels around the point, mixes the color
//! differences of the four pairs around it where the picture says they
//! lie, and turns the three by the picture's matrix. A picture on a GPU
//! draws nothing.
//!
//! It samples as `Renderer.sample` beside it does, and its shape, a small
//! struct made once for a record and asked once a pixel, follows the
//! `Source` there.

const std = @import("std");
const scene = @import("../scene.zig");
const Player = @import("../video/Player.zig");

const Vec2 = @Vector(2, f32);

pub const Sampler = struct {
    picture: *const Player.Picture,
    turns: u2,
    /// The left and top of the part of the video that the record shows,
    /// and its width and height, each as a fraction of the video.
    origin: Vec2,
    extent: Vec2,
    /// How opaque the video draws, from 0 to 1.
    alpha: f32,
    /// What turns the samples of a picture in planes into colors.
    matrix: Player.Color.Matrix,

    /// What draws the whole of `picture`, which is stored as RGBA or in
    /// planes and has a texel, upright after `turns` quarter turns
    /// clockwise.
    pub fn whole(picture: *const Player.Picture, turns: u2) Sampler {
        std.lang.assert(picture.format != .gpu);
        std.lang.assert(picture.width != 0);
        std.lang.assert(picture.height != 0);
        return .{
            .picture = picture,
            .turns = turns,
            .origin = .{ 0, 0 },
            .extent = .{ 1, 1 },
            .alpha = 1,
            .matrix = picture.color.matrix(),
        };
    }

    /// What draws `record`, which stands for entry `index` of the videos
    /// of `target`, or null when it draws nothing: the player is gone, or
    /// it has no picture yet. A player that no renderer drew before starts
    /// to decode.
    pub fn init(target: *const scene.Scene, record: scene.Record, index: u32) ?Sampler {
        const player = target.videos.playerAt(index) orelse return null;
        player.begin(.{ .format = .rgba });
        const picture = player.showing() orelse return null;
        if (picture.format == .gpu or picture.width == 0 or picture.height == 0) return null;
        const part = record.b;
        var sampler: Sampler = .whole(picture, player.info.turns);
        sampler.origin = .{ fraction(part[0]), fraction(part[1]) };
        sampler.extent = Vec2{ fraction(part[2]), fraction(part[3]) } - sampler.origin;
        sampler.alpha = @as(f32, @floatFromInt(record.end_color.a)) / 255;
        return sampler;
    }

    /// The color under `at`, a point of the record from 0 at its left and
    /// top to 1 at its right and bottom: red, green, blue and alpha, each
    /// from 0 to 1, with straight alpha.
    pub fn colorAt(sampler: Sampler, at: Vec2) @Vector(4, f32) {
        const shown = sampler.origin + at * sampler.extent;
        // Where the point is in the picture as it is stored, which shows
        // upright after `turns` quarter turns clockwise.
        const stored: Vec2 = switch (sampler.turns) {
            0 => shown,
            1 => .{ shown[1], 1 - shown[0] },
            2 => .{ 1 - shown[0], 1 - shown[1] },
            3 => .{ 1 - shown[1], shown[0] },
        };
        if (sampler.picture.format == .planes) return sampler.turned(stored);
        const size: Vec2 = .{ @floatFromInt(sampler.picture.width), @floatFromInt(sampler.picture.height) };
        // Texel `i` has its center at `i + 0.5`.
        const from_center = stored * size - @as(Vec2, @splat(0.5));
        const first = @floor(from_center);
        const toward_next = from_center - first;
        var mixed: @Vector(4, f32) = @splat(0);
        for ([2]f32{ 0, 1 }) |down| {
            for ([2]f32{ 0, 1 }) |across| {
                const share_x = if (across == 0) 1 - toward_next[0] else toward_next[0];
                const share_y = if (down == 0) 1 - toward_next[1] else toward_next[1];
                const bytes = sampler.texel(first + Vec2{ across, down });
                const color: @Vector(4, f32) = .{ @floatFromInt(bytes[0]), @floatFromInt(bytes[1]), @floatFromInt(bytes[2]), @floatFromInt(bytes[3]) };
                mixed += color * @as(@Vector(4, f32), @splat(share_x * share_y / 255));
            }
        }
        return mixed;
    }

    /// The color of a picture in planes at `stored`, a point of the
    /// picture as it is stored, from 0 to 1 across and down.
    fn turned(sampler: Sampler, stored: Vec2) @Vector(4, f32) {
        const picture = sampler.picture;
        const pairs = picture.chromaSize();
        const lies = picture.siting.offset(picture.chroma_shift);
        const sample_len = picture.sampleLen();
        const luma = planeAt(1, picture.luma(), sample_len, .{ picture.width, picture.height }, stored, .{ 0, 0 })[0];
        const chroma = planeAt(2, picture.chroma(), sample_len, pairs, stored, lies);
        const matrix = &sampler.matrix;
        var color: @Vector(4, f32) = .{ 0, 0, 0, 1 };
        inline for (0..3) |channel| {
            const sum = matrix.columns[0][channel] * luma + matrix.columns[1][channel] * chroma[0] + matrix.columns[2][channel] * chroma[1] + matrix.offset[channel];
            color[channel] = if (sum < 0) 0 else if (sum > 1) 1 else sum;
        }
        return color;
    }

    /// The samples of a plane at `stored`, mixed from the four around it,
    /// each from 0 to 1 as a texture samples it. The plane has `count`
    /// samples of `sample_len` bytes for each of its `size` places, and
    /// each place lies `lies` of a place before the middle of the texels
    /// it stands for.
    fn planeAt(comptime count: usize, plane: []const u8, sample_len: usize, size: [2]u32, stored: Vec2, lies: [2]f32) [count]f32 {
        const from_center: Vec2 = .{
            stored[0] * @as(f32, @floatFromInt(size[0])) + lies[0] - 0.5,
            stored[1] * @as(f32, @floatFromInt(size[1])) + lies[1] - 0.5,
        };
        const first = @floor(from_center);
        const toward_next = from_center - first;
        const top: f32 = if (sample_len == 2) 65535 else 255;
        var sums: [count]f32 = @splat(0);
        for ([2]f32{ 0, 1 }) |down| {
            for ([2]f32{ 0, 1 }) |across| {
                const share_x = if (across == 0) 1 - toward_next[0] else toward_next[0];
                const share_y = if (down == 0) 1 - toward_next[1] else toward_next[1];
                const column: usize = @intFromFloat(std.math.clamp(first[0] + across, 0, @as(f32, @floatFromInt(size[0] - 1))));
                const row: usize = @intFromFloat(std.math.clamp(first[1] + down, 0, @as(f32, @floatFromInt(size[1] - 1))));
                const place = plane[(row * size[0] + column) * count * sample_len ..];
                inline for (0..count) |index| {
                    const sample: f32 = if (sample_len == 2)
                        @floatFromInt(std.mem.readInt(u16, place[index * 2 ..][0..2], .little))
                    else
                        @floatFromInt(place[index]);
                    sums[index] += sample * (share_x * share_y / top);
                }
            }
        }
        return sums;
    }

    /// The texel at a column and a row of the picture, and past an edge
    /// the texel at that edge.
    fn texel(sampler: Sampler, position: Vec2) [4]u8 {
        const picture = sampler.picture;
        const column: usize = @intFromFloat(std.math.clamp(position[0], 0, @as(f32, @floatFromInt(picture.width - 1))));
        const row: usize = @intFromFloat(std.math.clamp(position[1], 0, @as(f32, @floatFromInt(picture.height - 1))));
        return picture.bytes[(row * picture.width + column) * 4 ..][0..4].*;
    }
};

fn fraction(part: u16) f32 {
    return @as(f32, @floatFromInt(part)) / 65535;
}

test "a sampler reads the stored picture turned upright" {
    // Two texels across and one down: red, then green.
    var bytes = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 255 };
    const picture: Player.Picture = .{ .width = 2, .height = 1, .bytes = &bytes };
    var sampler: Sampler = .whole(&picture, 0);
    try std.testing.expectEqual(@Vector(4, f32){ 1, 0, 0, 1 }, sampler.colorAt(.{ 0.25, 0.5 }));
    try std.testing.expectEqual(@Vector(4, f32){ 0, 1, 0, 1 }, sampler.colorAt(.{ 0.75, 0.5 }));
    // A quarter turn clockwise puts the stored left at the top.
    sampler.turns = 1;
    try std.testing.expectEqual(@Vector(4, f32){ 1, 0, 0, 1 }, sampler.colorAt(.{ 0.5, 0.25 }));
    try std.testing.expectEqual(@Vector(4, f32){ 0, 1, 0, 1 }, sampler.colorAt(.{ 0.5, 0.75 }));
    // The right half of the video alone.
    sampler.turns = 0;
    sampler.origin = .{ 0.5, 0 };
    sampler.extent = .{ 0.5, 1 };
    try std.testing.expectEqual(@Vector(4, f32){ 0, 1, 0, 1 }, sampler.colorAt(.{ 0.5, 0.5 }));
}

test "a sampler turns the planes of a picture as its matrix says, at the depth of its samples" {
    // One texel of the narrow range of BT.709, white: luma 235 and both
    // color differences 128, and the same in ten bits at the top of
    // sixteen.
    var shallow = [_]u8{ 235, 128, 128 };
    var picture: Player.Picture = .{ .width = 1, .height = 1, .format = .planes, .bytes = &shallow };
    var color: [4]f32 = Sampler.whole(&picture, 0).colorAt(.{ 0.5, 0.5 });
    for (color[0..3]) |channel| try std.testing.expectApproxEqAbs(1, channel, 1e-5);
    var deep: [6]u8 = undefined;
    for ([3]u16{ 940 << 6, 512 << 6, 512 << 6 }, 0..) |sample, index| std.mem.writeInt(u16, deep[index * 2 ..][0..2], sample, .little);
    picture.bytes = &deep;
    picture.color.depth = 10;
    color = Sampler.whole(&picture, 0).colorAt(.{ 0.5, 0.5 });
    for (color[0..3]) |channel| try std.testing.expectApproxEqAbs(1, channel, 1e-5);
    // One step of ten bits under white is a quarter of a step of eight
    // darker, which eight bits could not say.
    std.mem.writeInt(u16, deep[0..2], 939 << 6, .little);
    color = Sampler.whole(&picture, 0).colorAt(.{ 0.5, 0.5 });
    try std.testing.expectApproxEqAbs(1 - 1.0 / (219.0 * 4.0), color[1], 1e-5);
}

test "a sampler reads the color differences where the picture says they lie" {
    // Four texels across of one dark luma, with two pairs: the left pair
    // neutral, the right one red.
    var bytes = [_]u8{ 60, 60, 60, 60, 128, 128, 128, 255 };
    var picture: Player.Picture = .{ .width = 4, .height = 1, .format = .planes, .chroma_shift = .{ 1, 0 }, .siting = .center, .bytes = &bytes };
    const centered: [4]f32 = Sampler.whole(&picture, 0).colorAt(.{ 0.5, 0.5 });
    // Level with its left texel, each pair lies a quarter of a pair
    // further left, so the same point has more of the second pair.
    picture.siting = .left;
    const left: [4]f32 = Sampler.whole(&picture, 0).colorAt(.{ 0.5, 0.5 });
    try std.testing.expect(left[0] > centered[0] + 0.1);
}
