//! A PNG encoder that exists so a frame can be saved and opened. It writes
//! 8-bit RGBA with no filtering and no compression, so a file is a little
//! larger than its pixels.
//!
//! The image data is a zlib stream of stored deflate blocks, the blocks that
//! `std.compress.flate.Compress.Raw` writes. This file writes them itself
//! because a PNG chunk states its length before its data, and `Raw` chooses
//! its block boundaries from its buffer, so the length of its output is not
//! known until all of it is written. Here every row starts a block, and the
//! length follows from the image's size. The zlib header, the Adler-32
//! checksum and the CRC-32 of each chunk come from std.

const std = @import("std");
const Writer = std.Io.Writer;
const assert = std.debug.assert;
const flate = std.compress.flate;

/// The eight bytes that start every PNG file.
pub const signature = "\x89PNG\r\n\x1a\n";

/// The most bytes one stored deflate block holds.
const max_block_len = std.math.maxInt(u16);

/// A stored block starts with a byte of flags, its length, and the
/// complement of its length.
const block_header_len = 5;

/// The length of the Adler-32 checksum that ends a zlib stream.
const zlib_footer_len = 4;

/// Encodes an image as a PNG. `rgba` holds `width` times `height` pixels row
/// by row, four bytes a pixel, with straight alpha.
///
/// Asserts that the image has at least one pixel, which the format requires,
/// and that its data fits in one chunk, which holds 2 GiB.
pub fn write(writer: *Writer, width: u32, height: u32, rgba: []const u8) Writer.Error!void {
    assert(width != 0);
    assert(height != 0);
    assert(rgba.len == @as(usize, width) * height * 4);

    try writer.writeAll(signature);

    var header: [13]u8 = undefined;
    std.mem.writeInt(u32, header[0..4], width, .big);
    std.mem.writeInt(u32, header[4..8], height, .big);
    header[8] = 8; // bits for each channel
    header[9] = 6; // color type: red, green, blue and alpha
    header[10] = 0; // compression method: deflate
    header[11] = 0; // filter method: one filter type for each row
    header[12] = 0; // not interlaced
    try writeChunk(writer, "IHDR", &header);

    try writeImageData(writer, width, height, rgba);

    try writeChunk(writer, "IEND", "");
}

/// A chunk is its length, its type, its data, and the CRC-32 of the type and
/// the data.
fn writeChunk(writer: *Writer, kind: *const [4]u8, data: []const u8) Writer.Error!void {
    try writer.writeInt(u32, @intCast(data.len), .big);
    var chunk = writer.hashed(std.hash.Crc32.init(), &.{});
    try chunk.writer.writeAll(kind);
    try chunk.writer.writeAll(data);
    try writer.writeInt(u32, chunk.hasher.final(), .big);
}

/// Writes the `IDAT` chunk: every row as a filter type and its pixels, in a
/// zlib stream of stored blocks.
fn writeImageData(writer: *Writer, width: u32, height: u32, rgba: []const u8) Writer.Error!void {
    const pixels_len = @as(usize, width) * 4;
    const row_len = 1 + pixels_len;
    const blocks_in_row = std.math.divCeil(usize, row_len, max_block_len) catch unreachable;
    const zlib_header = flate.Container.header(.zlib);
    const data_len = zlib_header.len + height * (blocks_in_row * block_header_len + row_len) + zlib_footer_len;
    try writer.writeInt(u32, @intCast(data_len), .big);

    // The chunk's CRC-32 covers the compressed bytes, and the stream's
    // Adler-32 covers the bytes before compression.
    var chunk = writer.hashed(std.hash.Crc32.init(), &.{});
    const out = &chunk.writer;
    var checksum: flate.Container.Hasher = .init(.zlib);

    try out.writeAll("IDAT");
    try out.writeAll(zlib_header);
    for (0..height) |y| {
        // Filter type 0 leaves the row's bytes as they are.
        var prefix: []const u8 = &.{0};
        var rest = rgba[y * pixels_len ..][0..pixels_len];
        while (prefix.len + rest.len != 0) {
            const taken = @min(rest.len, max_block_len - prefix.len);
            const is_last = y == height - 1 and taken == rest.len;
            try writeBlockHeader(out, @intCast(prefix.len + taken), is_last);
            try out.writeAll(prefix);
            try out.writeAll(rest[0..taken]);
            checksum.update(prefix);
            checksum.update(rest[0..taken]);
            prefix = &.{};
            rest = rest[taken..];
        }
    }
    try checksum.writeFooter(out);

    try writer.writeInt(u32, chunk.hasher.final(), .big);
}

/// Starts a stored deflate block of `len` bytes. The first bit says whether
/// the block is the stream's last, and the next two are zero for "stored".
fn writeBlockHeader(out: *Writer, len: u16, is_last: bool) Writer.Error!void {
    try out.writeByte(@intFromBool(is_last));
    try out.writeInt(u16, len, .little);
    try out.writeInt(u16, ~len, .little);
}

/// What a test reads back from an encoded image.
const Decoded = struct {
    width: u32,
    height: u32,
    /// Every row as its filter type and its pixels.
    rows: []u8,

    fn deinit(decoded: *Decoded, gpa: std.mem.Allocator) void {
        gpa.free(decoded.rows);
        decoded.* = undefined;
    }
};

/// Reads an encoded image back with std's inflate, checking each chunk's
/// CRC-32 on the way.
fn decode(gpa: std.mem.Allocator, bytes: []const u8) !Decoded {
    try std.testing.expectEqualStrings(signature, bytes[0..signature.len]);

    var width: u32 = 0;
    var height: u32 = 0;
    var compressed: std.ArrayList(u8) = .empty;
    defer compressed.deinit(gpa);

    var rest = bytes[signature.len..];
    while (rest.len != 0) {
        const len = std.mem.readInt(u32, rest[0..4], .big);
        const kind = rest[4..8];
        const data = rest[8..][0..len];
        const crc = std.mem.readInt(u32, rest[8 + len ..][0..4], .big);
        try std.testing.expectEqual(std.hash.Crc32.hash(rest[4..][0 .. 4 + len]), crc);
        rest = rest[12 + len ..];

        if (std.mem.eql(u8, kind, "IHDR")) {
            width = std.mem.readInt(u32, data[0..4], .big);
            height = std.mem.readInt(u32, data[4..8], .big);
            try std.testing.expectEqualSlices(u8, &.{ 8, 6, 0, 0, 0 }, data[8..]);
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            try compressed.appendSlice(gpa, data);
        } else {
            try std.testing.expectEqualStrings("IEND", kind);
            try std.testing.expectEqual(0, rest.len);
        }
    }

    var input: std.Io.Reader = .fixed(compressed.items);
    var window: [flate.max_window_len]u8 = undefined;
    var inflate: flate.Decompress = .init(&input, .zlib, &window);
    const rows = try inflate.reader.allocRemaining(gpa, .unlimited);
    return .{ .width = width, .height = height, .rows = rows };
}

test "a small image encodes to the bytes another encoder gives" {
    // Python's `zlib.crc32` and `zlib.adler32` gave the checksums.
    const expected = signature ++
        "\x00\x00\x00\x0dIHDR\x00\x00\x00\x02\x00\x00\x00\x01\x08\x06\x00\x00\x00\xf4\x22\x7f\x8a" ++
        "\x00\x00\x00\x14IDAT\x78\x9c\x01\x09\x00\xf6\xff\x00\xff\x00\x00\xff\x00\x80\xff\x40\x10\xba\x03\xbe\x97\xa4\x12\x79" ++
        "\x00\x00\x00\x00IEND\xae\x42\x60\x82";

    var buffer: [expected.len]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try write(&writer, 2, 1, &.{ 0xff, 0x00, 0x00, 0xff, 0x00, 0x80, 0xff, 0x40 });
    try std.testing.expectEqualSlices(u8, expected, writer.buffered());
}

test "an encoded image inflates to its rows" {
    const gpa = std.testing.allocator;
    const width = 3;
    const height = 2;
    var rgba: [width * height * 4]u8 = undefined;
    for (&rgba, 0..) |*byte, i| byte.* = @truncate(i * 7);

    var encoded: Writer.Allocating = .init(gpa);
    defer encoded.deinit();
    try write(&encoded.writer, width, height, &rgba);

    var decoded = try decode(gpa, encoded.written());
    defer decoded.deinit(gpa);
    try std.testing.expectEqual(width, decoded.width);
    try std.testing.expectEqual(height, decoded.height);
    const filter: [1]u8 = .{0};
    try std.testing.expectEqualSlices(u8, &(filter ++ rgba[0..12].* ++ filter ++ rgba[12..24].*), decoded.rows);
}

test "a row longer than one stored block is split and reads back whole" {
    const gpa = std.testing.allocator;
    // A row of 16,384 pixels is 65,537 bytes with its filter type, two more
    // than a block holds.
    const width = 16384;
    const height = 2;
    const rgba = try gpa.alloc(u8, width * height * 4);
    defer gpa.free(rgba);
    for (rgba, 0..) |*byte, i| byte.* = @truncate(i *% 31);

    var encoded: Writer.Allocating = .init(gpa);
    defer encoded.deinit();
    try write(&encoded.writer, width, height, rgba);

    var decoded = try decode(gpa, encoded.written());
    defer decoded.deinit(gpa);
    const row_len = 1 + width * 4;
    try std.testing.expectEqual(height * row_len, decoded.rows.len);
    for (0..height) |y| {
        const row = decoded.rows[y * row_len ..][0..row_len];
        try std.testing.expectEqual(0, row[0]);
        try std.testing.expectEqualSlices(u8, rgba[y * width * 4 ..][0 .. width * 4], row[1..]);
    }
}
