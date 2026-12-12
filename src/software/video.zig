//! How the software renderer draws a video: the color of the player's
//! picture under a point of the record that stands for it.
//!
//! `Renderer.zig` walks the pixels of the record and blends what `colorAt`
//! returns, as it blends an image's texels. The picture is read where the
//! player keeps it, so the software renderer copies no picture: each pixel
//! it draws is read from the decoder's own bytes.
//!
//! It draws a picture stored as RGBA, which is what it asks a player for
//! when it first draws one. A picture stored another way, which a player
//! that another renderer started first may hold, draws nothing.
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

    /// What draws `record`, which stands for entry `index` of the videos
    /// of `target`, or null when it draws nothing: the player is gone, or
    /// it has no picture yet. A player that no renderer drew before starts
    /// to decode.
    pub fn init(target: *const scene.Scene, record: scene.Record, index: u32) ?Sampler {
        const player = target.videos.playerAt(index) orelse return null;
        player.begin(.{ .format = .rgba });
        const picture = player.showing() orelse return null;
        if (picture.format != .rgba or picture.width == 0 or picture.height == 0) return null;
        const part = record.b;
        const origin: Vec2 = .{ fraction(part[0]), fraction(part[1]) };
        return .{
            .picture = picture,
            .turns = player.info.turns,
            .origin = origin,
            .extent = Vec2{ fraction(part[2]), fraction(part[3]) } - origin,
            .alpha = @as(f32, @floatFromInt(record.end_color.a)) / 255,
        };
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
    var sampler: Sampler = .{ .picture = &picture, .turns = 0, .origin = .{ 0, 0 }, .extent = .{ 1, 1 }, .alpha = 1 };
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
