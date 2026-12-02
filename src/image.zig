//! Pictures to and from the bytes of a file, and how a view shows one.
//! `decode` turns an image file into pixels, and `encodePng` and
//! `writePngFile` turn pixels into a PNG. A window keeps its pictures in a
//! `Store`, and `Ui.image` draws one in a box.
//!
//! The codecs are zigimg's. This is the one file of zui that imports it, so
//! the rest of zui sees pixels and never a codec.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const assert = std.debug.assert;
const zigimg = @import("zigimg");
const geometry = @import("geometry.zig");
const fit = @import("image/fit.zig");
const trace = @import("trace.zig");

pub const Store = @import("image/Store.zig");
pub const Handle = Store.Handle;
pub const Fit = fit.Fit;
pub const Offset = fit.Offset;
pub const Position = fit.Position;
pub const place = fit.place;

/// What `Ui.image` shows.
pub const Source = union(enum) {
    /// A picture the window holds.
    handle: Handle,
    /// An image file's bytes, which outlive the window, as those an
    /// `@embedFile` returns do. The window decodes them the first time a
    /// body names them, off the frame when it has a wake queue and on it
    /// when it has none, and keeps the picture for as long as it lives.
    bytes: []const u8,
};

/// How `Ui.image` draws a picture in its box.
pub const Look = struct {
    fit: Fit = .fill,
    position: Position = .center,
    /// Multiplies every texel, so that white leaves the picture as it is.
    tint: geometry.Color = .rgb(0xffffff),
};

/// What `Ui.image` did.
pub const Shown = enum {
    /// It declared the element that draws the picture.
    shown,
    /// The picture is loading. It declared nothing, and the view's body
    /// runs again when the picture arrives.
    loading,
    /// The picture could not be read or decoded, or the app removed it. It
    /// declared nothing.
    failed,
};

/// The pixels of a decoded picture.
pub const Image = struct {
    width: u32,
    height: u32,
    /// Row by row, RGBA8 with straight alpha.
    pixels: []u8,

    pub fn deinit(image: *Image, gpa: Allocator) void {
        gpa.free(image.pixels);
        image.* = undefined;
    }
};

pub const DecodeError = error{
    /// The bytes are in no format the decoders know, or they use a part of
    /// their format that its decoder lacks.
    Unsupported,
    /// The bytes break the rules of their format, or they end early.
    InvalidData,
} || Allocator.Error;

/// Decodes an image file that is held in memory. The bytes say which format
/// they are in: BMP, farbfeld, GIF, IFF, JPEG, JPEG XL, PAM, PBM, PCX, PGM,
/// PNG, PPM, QOI, Sun raster, SGI, TGA, TIFF, WebP or XBM.
///
/// An animated image decodes to its first frame.
///
/// The caller owns the result and frees it with `Image.deinit`.
pub fn decode(gpa: Allocator, bytes: []const u8) DecodeError!Image {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "image decode" });
    defer zone.end();
    zone.value(bytes.len);
    var decoded = zigimg.Image.fromMemory(gpa, bytes) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Unsupported => error.Unsupported,
        // The decoders read from memory, so each of their other errors,
        // such as a seek past the end, comes from the bytes.
        else => error.InvalidData,
    };
    defer decoded.deinit(gpa);

    const width = std.math.cast(u32, decoded.width) orelse return error.Unsupported;
    const height = std.math.cast(u32, decoded.height) orelse return error.Unsupported;
    decoded.convert(gpa, .rgba32) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Unsupported,
        error.NoConversionAvailable,
        error.NoConversionNeeded,
        error.QuantizeError,
        => error.Unsupported,
    };
    const pixels = decoded.pixels.rgba32;
    if (pixels.len != @as(u64, width) * height) return error.InvalidData;

    // The result takes the pixels, and `decoded` keeps the other frames of
    // an animation to free.
    decoded.pixels = .invalid;
    return .{ .width = width, .height = height, .pixels = std.mem.sliceAsBytes(pixels) };
}

/// Encodes pixels as a PNG file and returns its bytes. `rgba` holds `width`
/// times `height` pixels row by row, four bytes a pixel, with straight alpha.
///
/// Asserts that neither side is zero or longer than 2^31 - 1, as the format
/// requires.
///
/// Caller owns returned memory.
pub fn encodePng(gpa: Allocator, width: u32, height: u32, rgba: []const u8) Allocator.Error![]u8 {
    const image = borrow(width, height, rgba);
    // zigimg encodes into a buffer that does not grow. A PNG is seldom
    // larger than its pixels, so the first buffer holds them and the headers,
    // and pixels that do not compress get another turn with twice the room.
    var capacity = rgba.len + 1024;
    while (true) : (capacity *= 2) {
        const buffer = try gpa.alloc(u8, capacity);
        errdefer gpa.free(buffer);
        const encoded = image.writeToMemory(gpa, buffer, .{ .png = .{} }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.WriteFailed => {
                gpa.free(buffer);
                continue;
            },
            else => unreachable, // `borrow` asserted what the encoder refuses.
        };
        return gpa.realloc(buffer, encoded.len);
    }
}

pub const WriteFileError = Io.File.OpenError || Io.File.Writer.Error || Allocator.Error;

/// Encodes pixels as a PNG and writes it to the file at `sub_path` in `dir`,
/// which it makes or truncates. `rgba` holds `width` times `height` pixels
/// row by row, four bytes a pixel, with straight alpha.
///
/// Asserts that neither side is zero or longer than 2^31 - 1, as the format
/// requires.
pub fn writePngFile(
    /// Holds the encoder's buffers until the call returns.
    gpa: Allocator,
    io: Io,
    dir: Io.Dir,
    sub_path: []const u8,
    width: u32,
    height: u32,
    rgba: []const u8,
) WriteFileError!void {
    const image = borrow(width, height, rgba);
    var file = try dir.createFile(io, sub_path, .{});
    defer file.close(io);

    // `zigimg.Image.writeToFile` keeps its file writer to itself, and the
    // writer holds the reason that a write failed.
    var buffer: [4096]u8 = undefined;
    var stream: zigimg.io.WriteStream = .initFile(io, file, &buffer);
    zigimg.formats.png.PNG.writeImage(gpa, &stream, image, .{ .png = .{} }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.WriteFailed => return stream.file.err.?,
        else => unreachable, // `borrow` asserted what the encoder refuses.
    };
}

/// Returns `rgba` as an image of zigimg's that does not own it.
fn borrow(width: u32, height: u32, rgba: []const u8) zigimg.Image {
    assert(width != 0);
    assert(width <= std.math.maxInt(u31));
    assert(height != 0);
    assert(height <= std.math.maxInt(u31));
    assert(rgba.len == @as(u64, width) * height * 4);
    return zigimg.Image.fromRawPixelsOwned(width, height, rgba, .rgba32) catch unreachable;
}

const testing = std.testing;

/// The pixels of the fixtures that keep alpha: red, green and blue above
/// white, black and a yellow that is half transparent.
const pattern = [_]u8{
    0xff, 0x00, 0x00, 0xff, 0x00, 0xff, 0x00, 0xff, 0x00, 0x00, 0xff, 0xff,
    0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0x00, 0x80,
};

/// The same pixels with an opaque yellow, for a format with no alpha.
const opaque_pattern = pattern[0..23].* ++ [_]u8{0xff};

fn expectDecoded(bytes: []const u8, width: u32, height: u32, pixels: []const u8) !void {
    var image = try decode(testing.allocator, bytes);
    defer image.deinit(testing.allocator);
    try testing.expectEqual(width, image.width);
    try testing.expectEqual(height, image.height);
    try testing.expectEqualSlices(u8, pixels, image.pixels);
}

test "decode reads a PNG" {
    try expectDecoded(fixtures.png, 3, 2, &pattern);
}

test "decode reads a QOI" {
    try expectDecoded(fixtures.qoi, 3, 2, &pattern);
}

test "decode reads a BMP" {
    try expectDecoded(fixtures.bmp, 3, 2, &pattern);
}

test "decode reads a lossless WebP" {
    try expectDecoded(fixtures.webp, 3, 2, &pattern);
}

test "decode reads the first frame of an animated GIF" {
    try expectDecoded(fixtures.gif, 3, 2, &opaque_pattern);
}

test "decode reads a JPEG" {
    var image = try decode(testing.allocator, fixtures.jpeg);
    defer image.deinit(testing.allocator);
    try testing.expectEqual(16, image.width);
    try testing.expectEqual(8, image.height);
    try testing.expectEqual(16 * 8 * 4, image.pixels.len);
    // The file was made from a red square beside a blue one. JPEG loses a
    // little of each color, and decoders differ in how they round.
    for (0..16 * 8) |index| {
        const expected: [4]u8 = if (index % 16 < 8) .{ 200, 40, 40, 255 } else .{ 30, 90, 220, 255 };
        for (expected, image.pixels[index * 4 ..][0..4]) |want, got| {
            try testing.expectApproxEqAbs(@as(f32, want), @as(f32, got), 2);
        }
    }
}

test "decode refuses bytes in no format it knows" {
    // The sample ends its lines. zigimg at this commit runs off the end of
    // bytes that hold no line end while it looks for an XBM, and then the
    // error is `InvalidData`.
    try testing.expectError(error.Unsupported, decode(testing.allocator, "<svg xmlns='http://www.w3.org/2000/svg'/>\n"));
    // Too short to tell the format of.
    try testing.expectError(error.InvalidData, decode(testing.allocator, ""));
}

/// The length of the chunk that ends a PNG. zigimg at this commit leaks the
/// pixels of a PNG that goes wrong inside that chunk, so the tests of bad
/// input stop before it.
const png_end_len = 12;

test "decode returns an error for a file that ends early" {
    // zigimg at this commit panics on some truncated GIFs, so the GIF is
    // left out.
    const files = [_][]const u8{
        fixtures.png[0 .. fixtures.png.len - png_end_len + 1],
        fixtures.jpeg,
        fixtures.qoi,
        fixtures.bmp,
        fixtures.webp,
    };
    for (files) |file| {
        try testing.expectError(error.InvalidData, decode(testing.allocator, file[0 .. file.len / 2]));
        for (0..file.len) |len| {
            // A decoder may take a file that lacks only its last bytes, when
            // every pixel came before them.
            var image = decode(testing.allocator, file[0..len]) catch continue;
            defer image.deinit(testing.allocator);
            try testing.expectEqual(@as(usize, image.width) * image.height * 4, image.pixels.len);
        }
    }
}

test "decode survives a file with a wrong byte" {
    // zigimg at this commit panics on some corrupt files in the other four
    // formats, so they are left out.
    const files = [_]struct { []const u8, usize }{
        .{ fixtures.png, fixtures.png.len - png_end_len },
        .{ fixtures.webp, fixtures.webp.len },
    };
    for (files) |entry| {
        const file, const end = entry;
        var buffer: [128]u8 = undefined;
        const corrupt = buffer[0..file.len];
        for ([_]u8{ 0xff, 0x01, 0x80 }) |mask| {
            for (0..end) |index| {
                @memcpy(corrupt, file);
                corrupt[index] ^= mask;
                var image = decode(testing.allocator, corrupt) catch continue;
                defer image.deinit(testing.allocator);
                try testing.expectEqual(@as(usize, image.width) * image.height * 4, image.pixels.len);
            }
        }
    }
}

test "decode refuses a PNG whose checksum is wrong" {
    var corrupt = fixtures.png.*;
    // The last byte of the image data, which the checksum after it covers.
    corrupt[corrupt.len - png_end_len - 5] ^= 1;
    try testing.expectError(error.InvalidData, decode(testing.allocator, &corrupt));
}

test "decode frees what it holds when memory runs out" {
    const Check = struct {
        fn run(gpa: Allocator, bytes: []const u8) !void {
            var image = try decode(gpa, bytes);
            image.deinit(gpa);
        }
    };
    // zigimg at this commit leaks when an allocation fails inside its JPEG,
    // GIF and WebP decoders, so those three are left out.
    for ([_][]const u8{ fixtures.png, fixtures.qoi, fixtures.bmp }) |file| {
        try testing.checkAllAllocationFailures(testing.allocator, Check.run, .{file});
    }
}

test encodePng {
    const gpa = testing.allocator;
    const encoded = try encodePng(gpa, 3, 2, &pattern);
    defer gpa.free(encoded);
    try testing.expectStringStartsWith(encoded, "\x89PNG\r\n\x1a\n");
    try expectDecoded(encoded, 3, 2, &pattern);
}

test "encodePng holds pixels that do not compress" {
    const gpa = testing.allocator;
    // A column one pixel wide gains a filter byte for every four of its own,
    // so noise in that shape makes a file well over the size of its pixels.
    var noise: [4 * 4096]u8 = undefined;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    prng.random().bytes(&noise);
    const encoded = try encodePng(gpa, 1, 4096, &noise);
    defer gpa.free(encoded);
    try testing.expect(encoded.len > noise.len + 1024);
    try expectDecoded(encoded, 1, 4096, &noise);
}

test writePngFile {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    try writePngFile(gpa, io, tmp.dir, "pattern.png", 3, 2, &pattern);
    const written = try tmp.dir.readFileAlloc(io, "pattern.png", gpa, .unlimited);
    defer gpa.free(written);
    try expectDecoded(written, 3, 2, &pattern);

    // A file is the same bytes as an encoding in memory.
    const encoded = try encodePng(gpa, 3, 2, &pattern);
    defer gpa.free(encoded);
    try testing.expectEqualSlices(u8, encoded, written);
}

test "writePngFile reports why the file could not be made" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try testing.expectError(error.FileNotFound, writePngFile(testing.allocator, testing.io, tmp.dir, "missing/pattern.png", 3, 2, &pattern));
}

/// One small file in each format, made with ImageMagick from `pattern`,
/// except where a comment says otherwise.
const fixtures = struct {
    const png = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x03" ++
        "\x00\x00\x00\x02\x08\x06\x00\x00\x00\x9d\x74\x66\x1a\x00\x00\x00\x1a\x49\x44\x41" ++
        "\x54\x08\xd7\x05\xc1\x81\x01\x00\x00\x04\xc0\xa0\xf8\xdc\xe5\x53\x22\x89\x5a\xc5" ++
        "\x50\x73\x0f\x8e\x30\x0a\x7c\x42\x5c\x66\x6b\x00\x00\x00\x00\x49\x45\x4e\x44\xae" ++
        "\x42\x60\x82";

    /// 16 by 8 pixels: a square of (200, 40, 40) beside one of (30, 90, 220).
    const jpeg = "\xff\xd8\xff\xe0\x00\x10\x4a\x46\x49\x46\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00" ++
        "\xff\xdb\x00\x43\x00\x03\x02\x02\x03\x02\x02\x03\x03\x03\x03\x04\x03\x03\x04\x05" ++
        "\x08\x05\x05\x04\x04\x05\x0a\x07\x07\x06\x08\x0c\x0a\x0c\x0c\x0b\x0a\x0b\x0b\x0d" ++
        "\x0e\x12\x10\x0d\x0e\x11\x0e\x0b\x0b\x10\x16\x10\x11\x13\x14\x15\x15\x15\x0c\x0f" ++
        "\x17\x18\x16\x14\x18\x12\x14\x15\x14\xff\xdb\x00\x43\x01\x03\x04\x04\x05\x04\x05" ++
        "\x09\x05\x05\x09\x14\x0d\x0b\x0d\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14" ++
        "\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14" ++
        "\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\x14\xff\xc0" ++
        "\x00\x11\x08\x00\x08\x00\x10\x03\x01\x11\x00\x02\x11\x01\x03\x11\x01\xff\xc4\x00" ++
        "\x15\x00\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x07" ++
        "\xff\xc4\x00\x14\x10\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
        "\x00\x00\xff\xc4\x00\x16\x01\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
        "\x00\x00\x00\x09\x07\x08\xff\xc4\x00\x14\x11\x01\x00\x00\x00\x00\x00\x00\x00\x00" ++
        "\x00\x00\x00\x00\x00\x00\x00\x00\xff\xda\x00\x0c\x03\x01\x00\x02\x11\x03\x11\x00" ++
        "\x3f\x00\x8a\x26\xed\xaa\x24\x40\x5e\xbf\xff\xd9";

    const qoi = "\x71\x6f\x69\x66\x00\x00\x00\x03\x00\x00\x00\x02\x04\x00\x5a\x76\x6d\x56\x7f\xff" ++
        "\xff\xff\x00\x80\x00\x00\x00\x00\x00\x00\x00\x01";

    /// Two frames: `opaque_pattern`, then stripes of black and white.
    const gif = "\x47\x49\x46\x38\x39\x61\x03\x00\x02\x00\xf2\x05\x00\x00\x00\x00\xff\x00\x00\x00" ++
        "\xff\x00\xff\xff\x00\x00\x00\xff\xff\xff\xff\x00\x00\x00\x00\x00\x00\x21\xff\x0b" ++
        "\x4e\x45\x54\x53\x43\x41\x50\x45\x32\x2e\x30\x03\x01\x00\x00\x00\x21\xf9\x04\x00" ++
        "\x00\x00\x00\x00\x2c\x00\x00\x00\x00\x03\x00\x02\x00\x00\x03\x04\x18\x42\x05\x93" ++
        "\x00\x21\xf9\x04\x00\x0a\x00\x00\x00\x2c\x00\x00\x00\x00\x03\x00\x02\x00\x80\x00" ++
        "\x00\x00\xff\xff\xff\x02\x03\x44\x6c\x05\x00\x3b";

    /// 32 bits a pixel, under the 124-byte header.
    const bmp = "\x42\x4d\xa2\x00\x00\x00\x00\x00\x00\x00\x8a\x00\x00\x00\x7c\x00\x00\x00\x03\x00" ++
        "\x00\x00\x02\x00\x00\x00\x01\x00\x20\x00\x03\x00\x00\x00\x18\x00\x00\x00\x00\x00" ++
        "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xff\x00\x00\xff" ++
        "\x00\x00\xff\x00\x00\x00\x00\x00\x00\xff\x42\x47\x52\x73\x8f\xc2\xf5\x28\x51\xb8" ++
        "\x1e\x15\x1e\x85\xeb\x01\x33\x33\x33\x13\x66\x66\x66\x26\x66\x66\x66\x06\x99\x99" ++
        "\x99\x09\x3d\x0a\xd7\x03\x28\x5c\x8f\x32\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00" ++
        "\x00\x00\x04\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\xff\xff" ++
        "\xff\xff\x00\x00\x00\xff\x00\xff\xff\x80\x00\x00\xff\xff\x00\xff\x00\xff\xff\x00" ++
        "\x00\xff";

    /// Lossless.
    const webp = "\x52\x49\x46\x46\x38\x00\x00\x00\x57\x45\x42\x50\x56\x50\x38\x4c\x2b\x00\x00\x00" ++
        "\x2f\x02\x40\x00\x10\x2f\x20\x10\x48\xda\x1f\x7a\x8d\xf9\x17\x10\x14\xf9\x3f\x9a" ++
        "\x80\xa0\xe8\xba\xe5\x02\xb3\xa5\x6c\x14\x14\xa4\x6d\xc0\xe2\xee\x29\x59\x44\xff" ++
        "\xe3\xea\x00\x00";
};

test {
    _ = @import("image/element.zig");
    _ = @import("image/test.zig");
}
