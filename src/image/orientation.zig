//! The orientation that a camera notes in an image file (Exif 2.32 §4.6.5,
//! `Orientation`), by which css-images-3 §the-image-orientation turns the
//! picture. JPEG keeps it in an APP1 segment, PNG in an `eXIf` chunk and WebP
//! in an `EXIF` one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Reader = std.Io.Reader;

/// Which side of the scene the file's first row and first column are, by the
/// numbers Exif gives them.
pub const Orientation = enum(u4) {
    top_left = 1,
    top_right,
    bottom_right,
    bottom_left,
    left_top,
    right_top,
    right_bottom,
    left_bottom,

    /// The orientation that the bytes of an image file give, or `top_left`,
    /// which turns nothing, for a file that gives none.
    pub fn of(file: []const u8) Orientation {
        const exif = find(file) catch return .top_left;
        return read(exif orelse return .top_left) catch .top_left;
    }

    /// Whether the turned picture is as wide as the file's is tall.
    pub fn swapsSides(orientation: Orientation) bool {
        return @backingInt(orientation) >= @backingInt(Orientation.left_top);
    }

    /// Where the texel at `x`, `y` of the turned picture lies in the file's,
    /// which is `width` by `height`.
    fn source(orientation: Orientation, x: u32, y: u32, width: u32, height: u32) [2]u32 {
        return switch (orientation) {
            .top_left => .{ x, y },
            .top_right => .{ width - 1 - x, y },
            .bottom_right => .{ width - 1 - x, height - 1 - y },
            .bottom_left => .{ x, height - 1 - y },
            .left_top => .{ y, x },
            .right_top => .{ y, height - 1 - x },
            .right_bottom => .{ width - 1 - y, height - 1 - x },
            .left_bottom => .{ width - 1 - y, x },
        };
    }

    /// The RGBA8 texels of a picture `width` by `height`, turned. The caller
    /// owns the result.
    pub fn turn(orientation: Orientation, gpa: Allocator, pixels: []const u8, width: u32, height: u32) Allocator.Error![]u8 {
        const from = std.mem.bytesAsSlice([4]u8, pixels);
        const turned = try gpa.alloc(u8, pixels.len);
        const to = std.mem.bytesAsSlice([4]u8, turned);
        const columns, const rows = if (orientation.swapsSides()) .{ height, width } else .{ width, height };
        for (0..rows) |y| for (0..columns) |x| {
            const sx, const sy = orientation.source(@intCast(x), @intCast(y), width, height);
            to[y * columns + x] = from[@as(usize, sy) * width + sx];
        };
        return turned;
    }
};

/// The Exif data of an image file, or null when it holds none.
fn find(file: []const u8) Reader.Error!?[]const u8 {
    var reader: Reader = .fixed(file);
    if (std.mem.startsWith(u8, file, "\xff\xd8")) {
        try reader.discardAll(2);
        while (true) {
            if (try reader.takeByte() != 0xff) return null;
            var marker = try reader.takeByte();
            // A marker may follow any number of fill bytes.
            while (marker == 0xff) marker = try reader.takeByte();
            // The scan's data follow the start of a scan.
            if (marker == 0xda) return null;
            const len = try reader.takeInt(u16, .big);
            if (len < 2) return null;
            const segment = try reader.take(len - 2);
            if (marker == 0xe1 and std.mem.startsWith(u8, segment, "Exif\x00\x00")) return segment["Exif\x00\x00".len..];
        }
    }
    if (std.mem.startsWith(u8, file, "\x89PNG\r\n\x1a\n")) {
        try reader.discardAll(8);
        while (true) {
            const len = try reader.takeInt(u32, .big);
            const name = (try reader.takeArray(4)).*;
            const data = try reader.take(len);
            if (std.mem.eql(u8, &name, "eXIf")) return data;
            // A chunk of data after the first of the pixels comes too late to
            // turn them (css-images-3 §url-metadata).
            if (std.mem.eql(u8, &name, "IDAT")) return null;
            try reader.discardAll(4);
        }
    }
    if (std.mem.startsWith(u8, file, "RIFF") and file.len >= 12 and std.mem.eql(u8, file[8..12], "WEBP")) {
        try reader.discardAll(12);
        while (true) {
            const name = (try reader.takeArray(4)).*;
            const len = try reader.takeInt(u32, .little);
            const data = try reader.take(len);
            if (std.mem.eql(u8, &name, "EXIF")) return std.mem.cutPrefix(u8, data, "Exif\x00\x00") orelse data;
            try reader.discardAll(len % 2);
        }
    }
    return null;
}

/// The orientation in Exif data, a TIFF header and its directories.
fn read(exif: []const u8) Reader.Error!Orientation {
    var reader: Reader = .fixed(exif);
    const mark = (try reader.takeArray(4)).*;
    const endian: std.lang.Endian = if (std.mem.eql(u8, &mark, "II*\x00")) .little else if (std.mem.eql(u8, &mark, "MM\x00*")) .big else return .top_left;
    const start = try reader.takeInt(u32, endian);
    if (start < reader.seek) return .top_left;
    try reader.discardAll(start - reader.seek);
    for (0..try reader.takeInt(u16, endian)) |_| {
        const tag = try reader.takeInt(u16, endian);
        const kind = try reader.takeInt(u16, endian);
        const count = try reader.takeInt(u32, endian);
        const value = try reader.takeInt(u16, endian);
        try reader.discardAll(2);
        // A `SHORT`, kept in the entry itself.
        if (tag == 0x0112 and kind == 3 and count == 1) return std.enums.fromInt(Orientation, value) orelse .top_left;
    }
    return .top_left;
}

const testing = std.testing;

/// The Exif data of a picture that `value` turns.
fn exifOf(comptime endian: std.lang.Endian, comptime value: u16) *const [26]u8 {
    return comptime data: {
        var bytes: [26]u8 = @splat(0);
        bytes[0..4].* = if (endian == .little) "II*\x00".* else "MM\x00*".*;
        std.mem.writeInt(u32, bytes[4..8], 8, endian);
        std.mem.writeInt(u16, bytes[8..10], 1, endian);
        std.mem.writeInt(u16, bytes[10..12], 0x0112, endian);
        std.mem.writeInt(u16, bytes[12..14], 3, endian);
        std.mem.writeInt(u32, bytes[14..18], 1, endian);
        std.mem.writeInt(u16, bytes[18..20], value, endian);
        const final = bytes;
        break :data &final;
    };
}

test "a JPEG, a PNG and a WebP give the orientation of their Exif data, and other files and one after the pixels none" {
    const jpeg = "\xff\xd8\xff\xe0\x00\x04ab\xff\xe1\x00\x22Exif\x00\x00" ++ exifOf(.big, 6) ++ "\xff\xda";
    try testing.expectEqual(.right_top, Orientation.of(jpeg));
    const png = "\x89PNG\r\n\x1a\n\x00\x00\x00\x00IHDRcrc.\x00\x00\x00\x1aeXIf" ++ exifOf(.little, 3) ++ "crc.";
    try testing.expectEqual(.bottom_right, Orientation.of(png));
    try testing.expectEqual(.top_left, Orientation.of("\x89PNG\r\n\x1a\n\x00\x00\x00\x00IDATcrc.\x00\x00\x00\x1aeXIf" ++ exifOf(.little, 3) ++ "crc."));
    const webp = "RIFF\x00\x00\x00\x00WEBPVP8 \x01\x00\x00\x00a\x00EXIF\x1a\x00\x00\x00" ++ exifOf(.little, 8);
    try testing.expectEqual(.left_bottom, Orientation.of(webp));
    for ([_][]const u8{ "", "GIF89a", "\xff\xd8\xff", "\x89PNG\r\n\x1a\n", jpeg[0..20], "\xff\xd8\xff\xe1\x00\x22Exif\x00\x00" ++ exifOf(.big, 9) }) |file| {
        try testing.expectEqual(.top_left, Orientation.of(file));
    }
}

test "each orientation turns the texels to the scene's upright" {
    // A picture whose rows, upright, are "abc" and "def", as each
    // orientation keeps it in its file.
    const cases = [_]struct { Orientation, u32, *const [6]u8 }{
        .{ .top_left, 3, "abcdef" }, .{ .top_right, 3, "cbafed" }, .{ .bottom_right, 3, "fedcba" }, .{ .bottom_left, 3, "defabc" },
        .{ .left_top, 2, "adbecf" }, .{ .right_top, 2, "cfbead" }, .{ .right_bottom, 2, "fcebda" }, .{ .left_bottom, 2, "daebfc" },
    };
    for (cases) |case| {
        const orientation, const width, const kept = case;
        var pixels: [6][4]u8 = undefined;
        for (&pixels, kept) |*pixel, letter| pixel.* = @splat(letter);
        const turned = try orientation.turn(testing.allocator, std.mem.sliceAsBytes(&pixels), width, 6 / width);
        defer testing.allocator.free(turned);
        for (std.mem.bytesAsSlice([4]u8, turned), "abcdef") |pixel, letter| try testing.expectEqual(letter, pixel[0]);
    }
}
