//! The alpha of a picture's texels, which the atlas holds multiplied into their
//! colors, so that a sample between a clear texel and its neighbor takes none
//! of the color that the clear one is stored with.

const std = @import("std");
const assert = std.safety.assert;

/// Multiplies red, green and blue of each texel of `pixels`, RGBA8, by its
/// alpha, and rounds to the nearest. An opaque texel stays as it is.
pub fn multiply(pixels: []u8) void {
    assert(pixels.len % 4 == 0);
    const block_len = (std.simd.suggestVectorLength(u8) orelse 16) / 4 * 4;
    var i: usize = 0;
    while (i + block_len <= pixels.len) : (i += block_len) multiplyBlock(block_len, pixels[i..][0..block_len]);
    while (i < pixels.len) : (i += 4) multiplyBlock(4, pixels[i..][0..4]);
}

inline fn multiplyBlock(comptime len: comptime_int, bytes: *[len]u8) void {
    // Each byte's factor: the alpha of its texel, and 255 for an alpha.
    const mask = comptime mask: {
        var from: [len]i32 = undefined;
        for (&from, 0..) |*at, i| at.* = if (i % 4 == 3) ~@as(i32, 0) else i / 4 * 4 + 3;
        break :mask from;
    };
    const block: @Vector(len, u8) = bytes.*;
    const factors = @shuffle(u8, block, @as(@Vector(1, u8), @splat(255)), mask);
    if (@reduce(.And, factors == @as(@Vector(len, u8), @splat(255)))) return;
    // Exact for every product of two bytes, with no division.
    const Wide = @Vector(len, u16);
    const product = @as(Wide, block) * @as(Wide, factors) + @as(Wide, @splat(128));
    const eight: @Vector(len, u4) = @splat(8);
    bytes.* = @as(@Vector(len, u8), @truncate((product + (product >> eight)) >> eight));
}

test multiply {
    // Every color at every alpha, past a whole number of blocks.
    var pixels: [(256 * 256 + 1) * 4]u8 = undefined;
    for (0..pixels.len / 4) |i| {
        const color: u8 = @truncate(i);
        pixels[i * 4 ..][0..4].* = .{ color, 255 - color, 255, @truncate(i / 256) };
    }
    multiply(&pixels);
    for (0..pixels.len / 4) |i| {
        const color: u32 = @intCast(i % 256);
        const alpha: u32 = @intCast((i / 256) % 256);
        const texel = pixels[i * 4 ..][0..4];
        try std.testing.expectEqual((color * alpha + 127) / 255, texel[0]);
        try std.testing.expectEqual(((255 - color) * alpha + 127) / 255, texel[1]);
        try std.testing.expectEqual(alpha, texel[2]);
        try std.testing.expectEqual(alpha, texel[3]);
    }
}
