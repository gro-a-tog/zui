//! The colors of an image file that holds an ICC profile, which
//! css-color-4 §tagged-images has shown as the profile says. It reads the
//! profiles of a screen or a camera: three primaries and a curve for each
//! (ICC.1:2022 §8.3.3).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Reader = Io.Reader;
const metadata = @import("metadata.zig");

const Profile = @This();

const Vector = @Vector(4, f32);

/// The linear light of each byte of red, green and blue.
curves: [3][256]f32,
/// The linear light in sRGB of each whole primary.
primaries: [3]Vector,

/// The most bytes a profile takes. A larger one is not read.
const limit: Io.Limit = .limited(4 << 20);

/// The profile that the bytes of an image file hold, or null where the colors
/// are sRGB's already, or the profile is broken or of another kind.
pub fn of(gpa: Allocator, file: []const u8) Allocator.Error!?Profile {
    const icc = find(gpa, file) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    defer gpa.free(icc);
    if (icc.len == 0) return null;
    const profile = read(icc) catch return null;
    return if (profile == null or profile.?.isSrgb()) null else profile;
}

/// The ICC profile of an image file, empty where it holds none. The caller
/// owns it.
fn find(gpa: Allocator, file: []const u8) Reader.LimitedAllocError![]u8 {
    // A JPEG cuts a profile into the segments it needs.
    var pieces: std.ArrayList(u8) = .empty;
    defer pieces.deinit(gpa);
    var parts: metadata.Iterator = .init(file);
    while (parts.next() catch null) |part| {
        if (std.mem.eql(u8, part.name, "\xe2")) {
            const data = std.mem.cutPrefix(u8, part.data, "ICC_PROFILE\x00") orelse continue;
            // Which piece it is, and of how many.
            if (data.len > 2) try pieces.appendSlice(gpa, data[2..]);
        } else if (std.mem.eql(u8, part.name, "ICCP")) {
            return gpa.dupe(u8, part.data);
        } else if (std.mem.eql(u8, part.name, "iCCP")) {
            // Its name and how it is packed stand before the packed bytes.
            _, const rest = std.mem.cutScalar(u8, part.data, 0) orelse break;
            if (rest.len == 0 or rest[0] != 0) break;
            var packed_bytes: Reader = .fixed(rest[1..]);
            var inflate: std.compress.flate.Decompress = .init(&packed_bytes, .zlib, &.{});
            return inflate.reader.allocRemaining(gpa, limit);
        }
    }
    return pieces.toOwnedSlice(gpa);
}

/// The profile in the bytes of an ICC profile, or null for one of another kind.
fn read(icc: []const u8) Reader.Error!?Profile {
    var header: Reader = .fixed(icc);
    try header.discardAll(16);
    if (!std.mem.eql(u8, try header.take(8), "RGB XYZ ")) return null;
    var profile: Profile = undefined;
    for (&profile.primaries, [_]*const [4]u8{ "rXYZ", "gXYZ", "bXYZ" }) |*primary, name| {
        var tag = try tagOf(icc, name) orelse return null;
        try tag.discardAll(8);
        primary.* = @splat(0);
        inline for (0..3) |row| {
            const share: Vector = @splat(try takeFixed(&tag));
            primary.* += share * Vector{ xyz_to_srgb[0][row], xyz_to_srgb[1][row], xyz_to_srgb[2][row], 0 };
        }
    }
    for (&profile.curves, [_]*const [4]u8{ "rTRC", "gTRC", "bTRC" }) |*curve, name| {
        var tag = try tagOf(icc, name) orelse return null;
        if (!try readCurve(&tag, curve)) return null;
    }
    return profile;
}

/// From XYZ as a profile holds it, by the white of D50, to linear sRGB.
const xyz_to_srgb: [3][3]f32 = .{
    .{ 3.1338564, -1.6168668, -0.4906148 },
    .{ -0.9787686, 1.9161416, 0.0334541 },
    .{ 0.0719452, -0.2289913, 1.4052427 },
};

/// Reads the tag `name` of a profile, or null where it holds none.
fn tagOf(icc: []const u8, name: *const [4]u8) Reader.Error!?Reader {
    var tags: Reader = .fixed(icc);
    try tags.discardAll(128);
    for (0..try tags.takeInt(u32, .big)) |_| {
        const is_named = std.mem.eql(u8, try tags.take(4), name);
        const start = try tags.takeInt(u32, .big);
        const len = try tags.takeInt(u32, .big);
        if (!is_named) continue;
        if (start > icc.len or len > icc.len - start) return error.EndOfStream;
        return .fixed(icc[start..][0..len]);
    }
    return null;
}

/// A number of 16 bits and a fraction of 16.
fn takeFixed(reader: *Reader) Reader.Error!f32 {
    return @as(f32, @floatFromInt(try reader.takeInt(i32, .big))) / 65536;
}

/// Reads the curve of a tag, or returns false for a kind it does not know.
fn readCurve(tag: *Reader, curve: *[256]f32) Reader.Error!bool {
    const kind = try tag.take(4);
    try tag.discardAll(4);
    if (std.mem.eql(u8, kind, "curv")) {
        const count = try tag.takeInt(u32, .big);
        if (count > 1) {
            const points = std.mem.bytesAsSlice([2]u8, try tag.take(std.math.mul(u32, count, 2) catch return error.EndOfStream));
            for (curve, 0..) |*light, byte| {
                const at = unit(byte) * @as(f32, @floatFromInt(count - 1));
                const below: u32 = @min(@as(u32, @intFromFloat(at)), count - 2);
                const ends = .{ std.mem.readInt(u16, &points[below], .big), std.mem.readInt(u16, &points[below + 1], .big) };
                light.* = std.math.lerp(@as(f32, @floatFromInt(ends[0])), @as(f32, @floatFromInt(ends[1])), at - @as(f32, @floatFromInt(below))) / 65535;
            }
            return true;
        }
        const power = if (count == 0) 1 else @as(f32, @floatFromInt(try tag.takeInt(u16, .big))) / 256;
        for (curve, 0..) |*light, byte| light.* = std.math.pow(f32, unit(byte), power);
        return true;
    }
    if (!std.mem.eql(u8, kind, "para")) return false;
    const form = try tag.takeInt(u16, .big);
    try tag.discardAll(2);
    // The power, then what the light is multiplied by and what is added, by
    // the letters of ICC.1:2022 §10.18.
    var g: f32, var a: f32, var b: f32, var c: f32, var d: f32, var e: f32, var f: f32 = .{ 1, 1, 0, 0, 0, 0, 0 };
    const counts = [_]u8{ 1, 3, 4, 5, 7 };
    if (form >= counts.len) return false;
    const numbers = [_]*f32{ &g, &a, &b, &c, &d, &e, &f };
    for (numbers[0..counts[form]]) |number| number.* = try takeFixed(tag);
    if (form == 1 or form == 2) {
        // The line below the power is flat.
        if (a == 0) return false;
        e = c;
        f = c;
        c = 0;
        d = -b / a;
    }
    for (curve, 0..) |*light, byte| {
        const x = unit(byte);
        const value = if (x >= d) std.math.pow(f32, @max(a * x + b, 0), g) + e else c * x + f;
        light.* = std.math.clamp(value, 0, 1);
    }
    return true;
}

fn unit(byte: usize) f32 {
    return @as(f32, @floatFromInt(byte)) / 255;
}

/// The byte of an sRGB channel whose linear light is `light`, with a fraction.
fn encode(light: f32) f32 {
    return 255 * if (light <= 0.0031308) light * 12.92 else 1.055 * std.math.pow(f32, light, 1.0 / 2.4) - 0.055;
}

/// Whether no color of a picture changes by a level, but for what the profile
/// rounds.
fn isSrgb(profile: *const Profile) bool {
    for (profile.primaries, 0..) |primary, channel| {
        inline for (0..3) |row| {
            const whole: f32 = if (row == channel) 1 else 0;
            if (@abs(primary[row] - whole) > 0.002) return false;
        }
    }
    for (profile.curves) |curve| for (curve, 0..) |light, byte| {
        if (@abs(encode(light) - @as(f32, @floatFromInt(byte))) > 0.5) return false;
    };
    return true;
}

/// Turns the colors of `pixels`, RGBA8 with straight alpha, into sRGB's. One
/// that sRGB has not takes the nearest of each channel.
pub fn convert(profile: *const Profile, pixels: []u8) void {
    // Fine enough that a level is never off by more than a tenth, also where
    // the curve is steepest.
    var levels: [1 << 14]u8 = undefined;
    const last: f32 = levels.len - 1;
    for (&levels, 0..) |*level, at| level.* = @intFromFloat(@round(encode(@as(f32, @floatFromInt(at)) / last)));
    for (std.mem.bytesAsSlice([4]u8, pixels)) |*pixel| {
        var light: Vector = @splat(0);
        inline for (0..3) |channel| light += profile.primaries[channel] * @as(Vector, @splat(profile.curves[channel][pixel[channel]]));
        const at = @min(@max(light, @as(Vector, @splat(0))), @as(Vector, @splat(1))) * @as(Vector, @splat(last)) + @as(Vector, @splat(0.5));
        inline for (0..3) |channel| pixel[channel] = levels[@intFromFloat(at[channel])];
    }
}

const testing = std.testing;
const image = @import("../image.zig");

/// A profile of `primaries`, each in XYZ, and of the tag `curve`.
fn profileOf(comptime primaries: [3][3]f32, comptime curve: []const u8) []const u8 {
    comptime {
        const names = [_]*const [4]u8{ "rXYZ", "gXYZ", "bXYZ", "rTRC", "gTRC", "bTRC" };
        var icc: []const u8 = &(@as([16]u8, @splat(0)) ++ "RGB XYZ ".* ++ @as([104]u8, @splat(0)) ++ [_]u8{ 0, 0, 0, names.len });
        const start = icc.len + names.len * 12;
        for (names, 0..) |name, i| {
            const at = start + if (i < 3) i * 20 else 60;
            icc = icc ++ name ++ bigOf(u32, at) ++ bigOf(u32, if (i < 3) 20 else curve.len);
        }
        for (primaries) |primary| {
            icc = icc ++ "XYZ \x00\x00\x00\x00";
            for (primary) |value| icc = icc ++ bigOf(i32, @intFromFloat(@round(value * 65536)));
        }
        return icc ++ curve;
    }
}

fn bigOf(comptime T: type, comptime value: T) *const [@sizeOf(T)]u8 {
    return comptime &std.mem.toBytes(std.mem.nativeToBig(T, value));
}

/// The curve of sRGB, whose two parts meet at a number of ICC's own.
const srgb_curve = "para\x00\x00\x00\x00\x00\x03\x00\x00" ++ bigOf(i32, 157286) ++ bigOf(i32, 62119) ++ bigOf(i32, 3417) ++ bigOf(i32, 5072) ++ bigOf(i32, 2651);
const srgb = profileOf(.{ .{ 0.4361, 0.2225, 0.0139 }, .{ 0.3851, 0.7169, 0.0971 }, .{ 0.1431, 0.0606, 0.7141 } }, srgb_curve);
const display_p3 = profileOf(.{ .{ 0.5151, 0.2412, -0.0011 }, .{ 0.2919, 0.6922, 0.0419 }, .{ 0.1572, 0.0666, 0.7841 } }, srgb_curve);

test "a picture in the colors of a wider screen shows them as sRGB has them, and one in sRGB's stays" {
    const jpeg = "\xff\xd8\xff\xe2" ++ bigOf(u16, 2 + 14 + 100) ++ "ICC_PROFILE\x00\x01\x02" ++ display_p3[0..100] ++
        "\xff\xe2" ++ bigOf(u16, 2 + 14 + display_p3.len - 100) ++ "ICC_PROFILE\x00\x02\x02" ++ display_p3[100..] ++ "\xff\xda";
    const webp = "RIFF\x00\x00\x00\x00WEBPICCP" ++ std.mem.toBytes(std.mem.nativeToLittle(u32, display_p3.len)) ++ display_p3;
    const pixels = [_]u8{ 255, 0, 0, 255, 200, 100, 50, 7, 128, 128, 128, 0 };
    const untouched = "\xff\xd8\xff\xe2" ++ bigOf(u16, 2 + 14 + srgb.len) ++ "ICC_PROFILE\x00\x01\x01" ++ srgb ++ "\xff\xda";
    for ([_][]const u8{ jpeg, webp }) |file| {
        var copy = pixels;
        const profile = try of(testing.allocator, file) orelse return error.NoProfile;
        profile.convert(&copy);
        try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 215, 93, 31, 7, 128, 128, 128, 0 }, &copy);
    }
    try testing.expectEqual(null, try of(testing.allocator, untouched));
    try testing.expectEqual(null, try of(testing.allocator, "\xff\xd8\xff\xda"));
}

test "a PNG holds its profile packed, and decodes to the colors that it gives" {
    var chunk: std.Io.Writer.Allocating = .init(testing.allocator);
    defer chunk.deinit();
    // A name, then one block that is kept as it is, and its checksum.
    try chunk.writer.writeAll("iCCPa\x00\x00\x78\x01\x01");
    try chunk.writer.writeInt(u16, display_p3.len, .little);
    try chunk.writer.writeInt(u16, ~@as(u16, display_p3.len), .little);
    try chunk.writer.writeAll(display_p3);
    try chunk.writer.writeInt(u32, std.hash.Adler32.hash(display_p3), .big);

    const plain = try image.encodePng(testing.allocator, 1, 1, &.{ 200, 100, 50, 255 });
    defer testing.allocator.free(plain);
    const header_len = 8 + 12 + 13;
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    try file.writer.writeAll(plain[0..header_len]);
    try file.writer.writeInt(u32, @intCast(chunk.written().len - 4), .big);
    try file.writer.writeAll(chunk.written());
    try file.writer.writeInt(u32, std.hash.Crc32.hash(chunk.written()), .big);
    try file.writer.writeAll(plain[header_len..]);

    var decoded = try image.decode(testing.allocator, file.written());
    defer decoded.deinit(testing.allocator);
    try testing.expectEqualSlices(u8, &.{ 215, 93, 31, 255 }, decoded.pixels);
}

test "a curve is a power, a table or a power with a line below it" {
    var curve: [256]f32 = undefined;
    const cases = [_]struct { []const u8, f32, f32 }{
        .{ "curv\x00\x00\x00\x00\x00\x00\x00\x00", 0.2, 0.2 },
        .{ "curv\x00\x00\x00\x00\x00\x00\x00\x01\x02\x00", 0.2, 0.04 },
        .{ "curv\x00\x00\x00\x00\x00\x00\x00\x03\x00\x00\x80\x00\xff\xff", 0.2, 0.2 },
        .{ "curv\x00\x00\x00\x00\x00\x00\x00\x03\x00\x00\x00\x00\xff\xff", 0.6, 0.2 },
        .{ "para\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x00", 0.6, 0.36 },
        .{ "para\x00\x00\x00\x00\x00\x02\x00\x00\x00\x01\x00\x00\x00\x02\x00\x00\xff\xff\x00\x00\x00\x00\x40\x00", 0.6, 0.45 },
        .{ "para\x00\x00\x00\x00\x00\x02\x00\x00\x00\x01\x00\x00\x00\x02\x00\x00\xff\xff\x00\x00\x00\x00\x40\x00", 0.4, 0.25 },
        .{ srgb_curve, 0.02, 0.02 / 12.92 },
    };
    for (cases) |case| {
        const bytes, const x, const expected = case;
        var tag: Reader = .fixed(bytes);
        try testing.expect(try readCurve(&tag, &curve));
        try testing.expectApproxEqAbs(expected, curve[@intFromFloat(@round(x * 255))], 0.0003);
    }
}

test "a broken profile is none" {
    for (0..display_p3.len) |len| try testing.expectError(error.EndOfStream, read(display_p3[0..len]));
    var tag: Reader = .fixed("curv\x00\x00\x00\x00\xff\xff\xff\xff\x00\x00");
    var curve: [256]f32 = undefined;
    try testing.expectError(error.EndOfStream, readCurve(&tag, &curve));
}
