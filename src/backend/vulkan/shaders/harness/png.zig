//! Writes what a test drew as a PNG file, for a person to look at.
//!
//! Modelled on `std/tar/Writer.zig`, which writes a container format to a
//! `*std.Io.Writer`, and on `std.compress.flate`, which supplies the zlib
//! stream a PNG holds.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;
const flate = std.compress.flate;

pub const Image = struct {
    width: u32,
    height: u32,
    /// Four bytes for each pixel, red first, row by row from the top, with
    /// premultiplied alpha, as a renderer's target holds them.
    pixels: []const u8,
};

pub const Options = struct {
    /// Each pixel becomes a square with this many pixels on a side, so that
    /// a small image shows its pixels when opened.
    magnify: u32 = 1,
};

pub const Error = Io.Writer.Error || Allocator.Error;

const signature = "\x89PNG\r\n\x1a\n";

pub fn write(gpa: Allocator, writer: *Io.Writer, image: Image, options: Options) Error!void {
    assert(image.pixels.len == @as(usize, image.width) * image.height * 4);
    assert(options.magnify >= 1);

    try writer.writeAll(signature);

    var header: [13]u8 = undefined;
    std.mem.writeInt(u32, header[0..4], image.width * options.magnify, .big);
    std.mem.writeInt(u32, header[4..8], image.height * options.magnify, .big);
    // Eight bits a channel, red green blue alpha, deflate, a filter byte
    // before each row, no interlacing.
    header[8..13].* = .{ 8, 6, 0, 0, 0 };
    try writeChunk(writer, "IHDR", &header);

    // A chunk starts with its length, so the whole stream is compressed
    // before any of it is written.
    var data: Io.Writer.Allocating = try .initCapacity(gpa, 4096);
    defer data.deinit();
    const window = try gpa.alloc(u8, flate.max_window_len);
    defer gpa.free(window);
    var compress: flate.Compress = try .init(&data.writer, window, .zlib, .default);

    for (0..image.height) |y| {
        const row = image.pixels[y * image.width * 4 ..][0 .. image.width * 4];
        for (0..options.magnify) |_| {
            const filter_none = 0;
            try compress.writer.writeByte(filter_none);
            for (0..image.width) |x| {
                const pixel = straight(row[x * 4 ..][0..4].*);
                for (0..options.magnify) |_| try compress.writer.writeAll(&pixel);
            }
        }
    }
    try compress.finish();

    try writeChunk(writer, "IDAT", data.written());
    try writeChunk(writer, "IEND", "");
}

fn writeChunk(writer: *Io.Writer, tag: *const [4]u8, data: []const u8) Io.Writer.Error!void {
    var crc: std.hash.Crc32 = .init();
    crc.update(tag);
    crc.update(data);
    try writer.writeInt(u32, @intCast(data.len), .big);
    try writer.writeAll(tag);
    try writer.writeAll(data);
    try writer.writeInt(u32, crc.final(), .big);
}

/// A PNG holds straight alpha.
fn straight(premultiplied: [4]u8) [4]u8 {
    const alpha: u32 = premultiplied[3];
    if (alpha == 0) return @splat(0);
    var result = premultiplied;
    for (result[0..3]) |*channel| {
        channel.* = @intCast(@min(255, (@as(u32, channel.*) * 255 + alpha / 2) / alpha));
    }
    return result;
}

test write {
    const gpa = std.testing.allocator;
    var file: Io.Writer.Allocating = .init(gpa);
    defer file.deinit();

    // One opaque red pixel beside one that is half covered by green.
    const pixels = [_]u8{ 255, 0, 0, 255, 0, 128, 0, 128 };
    try write(gpa, &file.writer, .{ .width = 2, .height = 1, .pixels = &pixels }, .{ .magnify = 3 });
    const bytes = file.written();

    try std.testing.expectEqualStrings(signature, bytes[0..8]);
    try std.testing.expectEqualStrings("IHDR", bytes[12..16]);
    try std.testing.expectEqual(6, std.mem.readInt(u32, bytes[16..20], .big));
    try std.testing.expectEqual(3, std.mem.readInt(u32, bytes[20..24], .big));
    try std.testing.expectEqualStrings("IDAT", bytes[37..41]);
    try std.testing.expectEqualStrings("IEND", bytes[bytes.len - 8 ..][0..4]);

    const length = std.mem.readInt(u32, bytes[33..37], .big);
    var compressed: Io.Reader = .fixed(bytes[41..][0..length]);
    var window: [flate.max_window_len]u8 = undefined;
    var decompress: flate.Decompress = .init(&compressed, .zlib, &window);
    const red = [4]u8{ 255, 0, 0, 255 };
    const green = [4]u8{ 0, 255, 0, 128 };
    const row = [1]u8{0} ++ red ++ red ++ red ++ green ++ green ++ green;
    var rows: [3 * row.len]u8 = undefined;
    try decompress.reader.readSliceAll(&rows);
    for (0..3) |y| try std.testing.expectEqualSlices(u8, &row, rows[y * row.len ..][0..row.len]);
}
