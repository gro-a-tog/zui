//! Values as vectors of numbers, so that one piece of math moves an `f32`, a
//! rectangle and a color alike.
//!
//! A value that can be animated is an `f32`, a `geometry.Color`, or a struct
//! whose fields can all be animated: `Point`, `Size`, `Rect`, `Edges` and
//! `Corners` of `geometry`, and any struct built from them.
//!
//! Modelled on `std.mem.toBytes` and `std.mem.bytesToValue`, which turn a
//! value into the bytes it is made of and back by walking its type, and on
//! `std.math.lerp`, which takes floats and vectors of floats.
//!
//! A color's vector is not its four bytes. It holds the color in linear
//! light with the alpha multiplied in. Mixing two colors there mixes the
//! light they give off, weighted by how much of each is there, so a fade to
//! transparent keeps its hue and brightness all the way down, whatever
//! color the transparent end names.

const std = @import("std");
const geometry = @import("../geometry.zig");
const Color = geometry.Color;

/// How many numbers a value of `T` is made of.
pub fn length(comptime T: type) comptime_int {
    if (T == f32) return 1;
    if (T == Color) return 4;
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            var sum = 0;
            for (info.field_types) |Field| sum += length(Field);
            return sum;
        },
        else => @compileError("a " ++ @typeName(T) ++ " cannot be interpolated"),
    }
}

/// The numbers of a `T`, in the order of its fields.
pub fn Vector(comptime T: type) type {
    return @Vector(length(T), f32);
}

pub fn toVector(comptime T: type, value: T) Vector(T) {
    var numbers: [length(T)]f32 = undefined;
    write(T, value, &numbers);
    return numbers;
}

/// The value nearest to `vector`. A color's channels and alpha are held
/// within their range, and a color with no alpha left is `Color.transparent`.
pub fn fromVector(comptime T: type, vector: Vector(T)) T {
    const numbers: [length(T)]f32 = vector;
    return read(T, &numbers);
}

/// The value that lies `t` of the way from `a` to `b`. It is `a` at 0 and
/// `b` at 1, and `t` may lie outside them.
///
/// This is not `std.math.lerp`, which rounds once through `@mulAdd` and so
/// may miss `b` at 1, and which calls into a library for each number on a
/// CPU without fused multiply-add. Weighing both ends is exact at both.
pub fn lerp(comptime T: type, a: T, b: T, t: f32) T {
    const V = Vector(T);
    return fromVector(T, toVector(T, a) * @as(V, @splat(1 - t)) + toVector(T, b) * @as(V, @splat(t)));
}

fn write(comptime T: type, value: T, numbers: *[length(T)]f32) void {
    if (T == f32) {
        numbers[0] = value;
    } else if (T == Color) {
        const alpha = @as(f32, value.a) / 255;
        numbers.* = .{
            decoded[value.r] * alpha,
            decoded[value.g] * alpha,
            decoded[value.b] * alpha,
            alpha,
        };
    } else {
        const info = @typeInfo(T).@"struct";
        comptime var offset = 0;
        inline for (info.field_names, info.field_types) |name, Field| {
            write(Field, @field(value, name), numbers[offset..][0..length(Field)]);
            offset += length(Field);
        }
    }
}

fn read(comptime T: type, numbers: *const [length(T)]f32) T {
    if (T == f32) return numbers[0];
    if (T == Color) {
        const alpha = std.math.clamp(numbers[3], 0, 1);
        const a: u8 = @round(alpha * 255);
        if (a == 0) return .transparent;
        return .{
            .r = encode(numbers[0] / alpha),
            .g = encode(numbers[1] / alpha),
            .b = encode(numbers[2] / alpha),
            .a = a,
        };
    }
    const info = @typeInfo(T).@"struct";
    var value: T = undefined;
    comptime var offset = 0;
    inline for (info.field_names, info.field_types) |name, Field| {
        @field(value, name) = read(Field, numbers[offset..][0..length(Field)]);
        offset += length(Field);
    }
    return value;
}

/// The light each 8-bit sRGB level stands for, from 0 to 1.
const decoded: [256]f32 = table: {
    @setEvalBranchQuota(100_000);
    var levels: [256]f32 = undefined;
    for (&levels, 0..) |*level, i| level.* = @floatCast(decode(@floatFromInt(i)));
    break :table levels;
};

/// The light at which the nearest level stops being `i` and becomes `i + 1`.
const boundaries: [255]f32 = table: {
    @setEvalBranchQuota(100_000);
    var lights: [255]f32 = undefined;
    for (&lights, 0..) |*light, i| light.* = @floatCast(decode(@as(f64, @floatFromInt(i)) + 0.5));
    break :table lights;
};

/// The transfer function of sRGB, for a level from 0 to 255 that need not be
/// whole.
fn decode(level: f64) f64 {
    const encoded = level / 255;
    return if (encoded <= 0.04045)
        encoded / 12.92
    else
        std.math.pow(f64, (encoded + 0.055) / 1.055, 2.4);
}

/// The 8-bit sRGB level nearest to an amount of light. Light outside 0 to 1
/// gives the nearest end.
///
/// Searching the boundaries between levels takes eight comparisons, where
/// the inverse of the transfer function takes a `pow`. It also returns
/// exactly the level a color was decoded from.
fn encode(light: f32) u8 {
    var level: u8 = 0;
    comptime var step = 128;
    inline while (step > 0) : (step /= 2) {
        if (light >= boundaries[level + step - 1]) level += step;
    }
    return level;
}

test lerp {
    try std.testing.expectEqual(@as(f32, 25), lerp(f32, 10, 30, 0.75));
    try std.testing.expectEqual(@as(f32, 50), lerp(f32, 10, 30, 2));
    try std.testing.expectEqual(geometry.Point{ .x = 5, .y = -5 }, lerp(geometry.Point, .{}, .{ .x = 10, .y = -10 }, 0.5));
    try std.testing.expectEqual(geometry.Size{ .w = 15, .h = 30 }, lerp(geometry.Size, .{ .w = 10, .h = 20 }, .{ .w = 20, .h = 40 }, 0.5));
    try std.testing.expectEqual(
        geometry.Rect{ .x = 1, .y = 2, .w = 30, .h = 40 },
        lerp(geometry.Rect, .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .{ .x = 4, .y = 8, .w = 60, .h = 100 }, 0.25),
    );
    try std.testing.expectEqual(
        geometry.Edges{ .top = 1, .right = 2, .bottom = 3, .left = 4 },
        lerp(geometry.Edges, .{}, .{ .top = 2, .right = 4, .bottom = 6, .left = 8 }, 0.5),
    );
    try std.testing.expectEqual(
        geometry.Corners{ .top_left = 1, .top_right = 2, .bottom_right = 3, .bottom_left = 4 },
        lerp(geometry.Corners, .all(0), .{ .top_left = 2, .top_right = 4, .bottom_right = 6, .bottom_left = 8 }, 0.5),
    );
}

test "the ends are exact" {
    const a: geometry.Rect = .{ .x = 0.1, .y = 1e7, .w = -3.3, .h = 1e-7 };
    const b: geometry.Rect = .{ .x = 0.7, .y = 0.3, .w = 1e9, .h = -0.9 };
    try std.testing.expectEqual(a, lerp(geometry.Rect, a, b, 0));
    try std.testing.expectEqual(b, lerp(geometry.Rect, a, b, 1));
}

test "a struct of values that can be animated can be animated" {
    const Border = struct { widths: geometry.Edges, color: Color };
    try std.testing.expectEqual(8, length(Border));
    const thin: Border = .{ .widths = .all(1), .color = .rgb(0x000000) };
    const thick: Border = .{ .widths = .all(3), .color = .rgb(0xffffff) };
    try std.testing.expectEqual(thin, lerp(Border, thin, thick, 0));
    try std.testing.expectEqual(thick, lerp(Border, thin, thick, 1));
    try std.testing.expectEqual(
        Border{ .widths = .all(2), .color = .rgb(0xbcbcbc) },
        lerp(Border, thin, thick, 0.5),
    );
}

test "colors mix in linear light" {
    // Half the light of white is level 188, and half its level is 128.
    try std.testing.expectEqual(Color.rgb(0xbcbcbc), lerp(Color, .rgb(0x000000), .rgb(0xffffff), 0.5));
    // Red and green pass through a yellow as bright as either, and not
    // through the dim one that averaging the bytes gives.
    try std.testing.expectEqual(Color.rgb(0xbcbc00), lerp(Color, .rgb(0xff0000), .rgb(0x00ff00), 0.5));
}

test "a fade to transparent does not darken" {
    // `Color.transparent` names black. Averaging the bytes would pass
    // through a dark red at half alpha.
    try std.testing.expectEqual(Color.rgba(0xff000080), lerp(Color, .rgb(0xff0000), .transparent, 0.5));
    try std.testing.expectEqual(Color.rgba(0xffffff40), lerp(Color, .transparent, .rgb(0xffffff), 0.25));
    // The transparent end may name any color, and it makes no difference.
    try std.testing.expectEqual(Color.rgba(0x3366cc80), lerp(Color, .rgb(0x3366cc), .rgba(0xffffff00), 0.5));
}

test "a color with more alpha weighs more" {
    // One part of opaque red and one part of blue at a third of the alpha.
    const mixed = lerp(Color, .rgb(0xff0000), .rgba(0x0000ff55), 0.5);
    try std.testing.expectEqual(@as(u8, 170), mixed.a);
    try std.testing.expect(mixed.r > mixed.b);
    try std.testing.expectEqual(@as(u8, 0), mixed.g);
}

test "every color with any alpha survives the trip through its vector" {
    for ([_]u8{ 1, 2, 17, 128, 254, 255 }) |alpha| {
        for (0..256) |level| {
            const color: Color = .{ .r = @intCast(level), .g = @intCast(255 - level), .b = @intCast(level / 2), .a = alpha };
            try std.testing.expectEqual(color, fromVector(Color, toVector(Color, color)));
            try std.testing.expectEqual(color, lerp(Color, color, .rgb(0x123456), 0));
            try std.testing.expectEqual(color, lerp(Color, .rgb(0x123456), color, 1));
        }
    }
}

test "a color past either end stays a color" {
    try std.testing.expectEqual(Color.rgb(0xffffff), lerp(Color, .rgb(0x000000), .rgb(0xffffff), 1.5));
    try std.testing.expectEqual(Color.rgb(0x000000), lerp(Color, .rgb(0x000000), .rgb(0xffffff), -0.5));
    try std.testing.expectEqual(Color.transparent, lerp(Color, .rgb(0xff0000), .transparent, 1.5));
}
