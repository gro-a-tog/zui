//! Pictures to and from the bytes of a file, and how a view shows one.
//! `decode` turns an image file into pixels, and `encodePng` and
//! `writePngFile` turn pixels into a PNG. A window keeps its pictures in a
//! `Store`, and `Ui.image` draws one in a box. This is the one file of zui
//! that imports zigimg, so the rest of zui sees pixels and never a codec.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const assert = std.safety.assert;
const zigimg = @import("zigimg");
const geometry = @import("geometry.zig");
const fit = @import("image/fit.zig");
const trace = @import("trace.zig");
const Orientation = @import("image/orientation.zig").Orientation;
const Profile = @import("image/Profile.zig");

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
    /// A picture the body hands over under a key of its own, from bytes it may
    /// free once `Ui.image` returns. The window copies and decodes them the first
    /// time a body names the key, off the frame when it has a wake queue. It keeps
    /// the picture while a view draws it, and after that within the budget
    /// `Window.setImageBudget` sets. A body with no bytes names the key alone, and
    /// `Ui.image` says `.missing` when the window holds no picture under it.
    keyed: Keyed,
};

/// A name that a program gives a picture it hands over with
/// `Source.keyed`. One key is one picture: while the window holds a picture
/// under a key, a body that names the key shows it, and its bytes are not
/// read.
pub const Key = enum(u64) {
    _,

    /// The key of a name, such as the address the picture came from.
    pub fn fromName(name: []const u8) Key {
        return @fromBackingInt(std.hash.Wyhash.hash(0x7069637475726573, name));
    }

    /// The key of a number that the program gives each picture.
    pub fn index(i: u64) Key {
        return @fromBackingInt(i);
    }
};

/// A picture that a body hands over, as `Source.keyed` says.
pub const Keyed = struct {
    key: Key,
    /// An image file's bytes, in any format `decode` reads. The window reads
    /// them only when it holds no picture under `key`, and only during the
    /// call. Null names the key alone, for a body that let the bytes go and
    /// shows the picture while the window holds it.
    bytes: ?[]const u8 = null,
};

/// How `Ui.image` draws a picture in its box.
pub const Look = struct {
    fit: Fit = .fill,
    position: Position = .center,
    /// Multiplies every texel, so that white leaves the picture as it is.
    tint: geometry.Color = .rgb(0xffffff),
    /// Whether an animated picture shows its first frame and stays on it,
    /// for an app whose user stops animations. An animated picture plays
    /// otherwise, with no call, as `Store` says.
    is_still: bool = false,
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
    /// The window holds no picture under the key that a `Source.keyed` with
    /// no bytes named. It declared nothing and remembers nothing of the
    /// key, and a body that names the key with its bytes hands the picture
    /// over as a first call does.
    missing,
};

/// The pixels of a decoded picture.
pub const Image = struct {
    width: u32,
    height: u32,
    /// Row by row, RGBA8 with straight alpha. An animated image's first
    /// frame, which `animation` holds too.
    pixels: []u8,
    /// The frames of an animated image, or null for a still one, which
    /// holds nothing past its pixels.
    animation: ?Animation = null,

    pub fn deinit(image: *Image, gpa: Allocator) void {
        if (image.animation) |*animation| animation.deinit(gpa) else gpa.free(image.pixels);
        image.* = undefined;
    }
};

/// The frames of an animated image and how often they play.
pub const Animation = struct {
    /// Every frame in the order it shows, two or more, each as large as the
    /// image. The first frame's pixels are the image's `pixels`.
    frames: []Frame,
    /// How many times the frames play in all before the last one stays, or
    /// null for without end.
    plays: ?u32,

    pub fn deinit(animation: *Animation, gpa: Allocator) void {
        for (animation.frames) |frame| gpa.free(frame.pixels);
        gpa.free(animation.frames);
        animation.* = undefined;
    }
};

/// One frame of an animated image.
pub const Frame = struct {
    /// Row by row, RGBA8 with straight alpha, the whole image as it shows
    /// during this frame.
    pixels: []u8,
    /// How long the frame shows before the next one, never under
    /// `min_frame_duration`.
    duration: Io.Duration,
};

/// The shortest time a frame shows. A file that asks for less, as a GIF with
/// a delay of 0 or 0.01 seconds does, shows the frame for
/// `short_frame_duration`, as WebKitGTK and Firefox play it (WebKit's
/// `ScalableImageDecoder::frameDurationAtIndex`).
pub const min_frame_duration: Io.Duration = .fromMilliseconds(11);

/// How long a frame shows whose file asks for less than
/// `min_frame_duration`.
pub const short_frame_duration: Io.Duration = .fromMilliseconds(100);

pub const DecodeError = error{
    /// The bytes are in no format the decoders know, they use a part of
    /// their format that its decoder lacks, or one frame of theirs takes more
    /// than a gibibyte.
    Unsupported,
    /// The bytes break the rules of their format, or they end early.
    InvalidData,
} || Allocator.Error;

/// Whether `decode` reads images of the MIME type `essence`, which compares
/// without case, as `type()` of an `image-set()` names one.
pub fn isDecoded(essence: []const u8) bool {
    for ([_][]const u8{ "image/png", "image/apng", "image/jpeg", "image/gif", "image/webp", "image/bmp", "image/jxl", "image/tiff", "image/qoi" }) |name| {
        if (std.ascii.eqlIgnoreCase(essence, name)) return true;
    }
    return false;
}

/// Decodes an image file that is held in memory. The bytes say which format
/// they are in: BMP, farbfeld, GIF, IFF, JPEG, JPEG XL, PAM, PBM, PCX, PGM,
/// PNG, PPM, QOI, Sun raster, SGI, TGA, TIFF, WebP or XBM.
///
/// An animated GIF, PNG, WebP, JPEG XL or PAM decodes to every frame, each
/// the whole image as it shows, with how long it shows and how often the
/// frames play. One whose frames would together take more than a gibibyte
/// is a still picture of its first frame. An animated PNG with a broken frame
/// is `error.InvalidData`.
///
/// The picture is turned upright by the orientation its file's Exif data gives,
/// and its colors are read by the file's color profile, as a browser shows it.
///
/// The caller owns the result and frees it with `Image.deinit`.
pub fn decode(gpa: Allocator, bytes: []const u8) DecodeError!Image {
    var decoded = try decodeStored(gpa, bytes);
    errdefer decoded.deinit(gpa);
    const orientation = Orientation.of(bytes);
    if (orientation == .top_left) return decoded;
    if (decoded.animation) |animation| {
        for (animation.frames, 0..) |*frame, index| {
            const turned = try orientation.turn(gpa, frame.pixels, decoded.width, decoded.height);
            gpa.free(frame.pixels);
            frame.pixels = turned;
            if (index == 0) decoded.pixels = turned;
        }
    } else {
        const turned = try orientation.turn(gpa, decoded.pixels, decoded.width, decoded.height);
        gpa.free(decoded.pixels);
        decoded.pixels = turned;
    }
    if (orientation.swapsSides()) std.mem.swap(u32, &decoded.width, &decoded.height);
    return decoded;
}

/// Decodes an image file as `decode` does, with its rows and columns as the
/// file keeps them, as `image-orientation: none` shows it.
pub fn decodeStored(gpa: Allocator, bytes: []const u8) DecodeError!Image {
    const zone = trace.Zone.begin(.{ .src = @src(), .name = "image decode" });
    defer zone.end();
    zone.value(bytes.len);
    return decodeWithin(gpa, bytes, zigimg.Image.max_pixel_bytes);
}

/// Decodes an image file as `decodeStored` does, into pixels that take
/// `max_pixel_bytes` in all frames together.
fn decodeWithin(gpa: Allocator, bytes: []const u8, max_pixel_bytes: u64) DecodeError!Image {
    var decoded = read(gpa, bytes, .{}) catch |err| switch (err) {
        // The first frame may fit where all of them do not.
        error.ImageTooBig => read(gpa, bytes, .{ .max_frames = 1 }) catch |first_err| return switch (first_err) {
            error.ImageTooBig => error.Unsupported,
            else => |e| e,
        },
        else => |e| return e,
    };
    defer decoded.deinit(gpa);

    const width = std.math.cast(u32, decoded.width) orelse return error.Unsupported;
    const height = std.math.cast(u32, decoded.height) orelse return error.Unsupported;
    if (width == 0 or height == 0) return error.InvalidData;
    const texels = @as(u64, width) * height;
    // zigimg counts the pixels as the file stores them, which can be a quarter
    // of what they take as RGBA8.
    if (texels > max_pixel_bytes / 4) return error.Unsupported;
    const sources = decoded.animation.frames.items;
    const profile: ?Profile = try .of(gpa, bytes);
    if (sources.len < 2 or texels * 4 *| sources.len > max_pixel_bytes) {
        const pixels = try takePixels(gpa, &decoded.pixels);
        errdefer gpa.free(pixels);
        if (pixels.len != texels * 4) return error.InvalidData;
        if (profile) |*known| known.convert(pixels);
        return .{ .width = width, .height = height, .pixels = pixels };
    }

    const frames = try gpa.alloc(Frame, sources.len);
    var made: usize = 0;
    errdefer {
        for (frames[0..made]) |frame| gpa.free(frame.pixels);
        gpa.free(frames);
    }
    for (sources, frames, 0..) |*source, *frame, index| {
        // zigimg's image and the first frame of its animation hold the same
        // pixels, which the image frees.
        const pixels = try takePixels(gpa, if (index == 0) &decoded.pixels else &source.pixels);
        frame.* = .{ .pixels = pixels, .duration = durationOf(source.duration) };
        made += 1;
        if (pixels.len != texels * 4) return error.InvalidData;
        if (profile) |*known| known.convert(pixels);
    }
    const is_gif = std.mem.startsWith(u8, bytes, "GIF");
    return .{
        .width = width,
        .height = height,
        .pixels = frames[0].pixels,
        .animation = .{ .frames = frames, .plays = playsOf(decoded.animation.loop_count, is_gif) },
    };
}

/// Reads an image file as far as `options` says. The caller owns the result.
fn read(gpa: Allocator, bytes: []const u8, options: zigimg.Image.ReadOptions) (DecodeError || error{ImageTooBig})!zigimg.Image {
    return zigimg.Image.fromMemoryOptions(gpa, bytes, options) catch |err| switch (err) {
        error.OutOfMemory, error.Unsupported, error.ImageTooBig => |e| e,
        // The decoders read from memory, so each of their other errors,
        // such as a seek past the end, comes from the bytes.
        else => error.InvalidData,
    };
}

/// The pixels of `storage` as RGBA8, which the caller owns: its own memory
/// where it holds RGBA8, which it then no longer does, and a copy in that
/// format otherwise.
fn takePixels(gpa: Allocator, storage: *zigimg.color.PixelStorage) DecodeError![]u8 {
    if (storage.* == .rgba32) {
        const pixels = storage.rgba32;
        storage.* = .invalid;
        return std.mem.sliceAsBytes(pixels);
    }
    const converted = zigimg.PixelFormatConverter.convert(gpa, storage, .rgba32) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Unsupported,
        error.NoConversionAvailable,
        error.NoConversionNeeded,
        error.QuantizeError,
        => error.Unsupported,
    };
    return std.mem.sliceAsBytes(converted.rgba32);
}

/// How long a frame shows that its file gives `seconds`, as
/// `min_frame_duration` says, to the microsecond: zigimg hands over a
/// count of hundredths or thousandths of a second as a 32-bit float, which
/// is a little off the count.
fn durationOf(seconds: f32) Io.Duration {
    const shortest: f64 = @floatFromInt(@as(i64, @intCast(min_frame_duration.toMicroseconds())));
    const longest: f64 = std.time.us_per_week;
    const microseconds = @round(@as(f64, seconds) * std.time.us_per_s);
    // Written so that a NaN, which compares false, plays as a short frame.
    if (!(microseconds >= shortest)) return short_frame_duration;
    // To 64 bits and no wider: the compiler's own x86_64 backend crashes on
    // a float turned into the 96 bits of a duration.
    const whole: i64 = @intFromFloat(@min(microseconds, longest));
    return .fromMicroseconds(whole);
}

/// How many times the frames play, from the loop count zigimg read, as
/// WebKitGTK plays them (WebKit's `GIFImageDecoder::repetitionCount`). A GIF
/// counts the plays after the first, so it plays once more than its count,
/// and once with none. Another format counts the plays in all.
fn playsOf(loop_count: i32, is_gif: bool) ?u32 {
    if (loop_count == zigimg.Image.AnimationLoopInfinite) return null;
    const count: u32 = @intCast(@max(loop_count, 0));
    if (is_gif) return count + 1;
    return @max(count, 1);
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

test "decode reads every frame of an animated GIF, and how long each shows" {
    var image = try decode(testing.allocator, fixtures.gif);
    defer image.deinit(testing.allocator);
    try testing.expectEqual(3, image.width);
    try testing.expectEqual(2, image.height);
    try testing.expectEqualSlices(u8, &opaque_pattern, image.pixels);
    const animation = image.animation orelse return error.NotAnimated;
    try testing.expectEqual(2, animation.frames.len);
    try testing.expectEqual(image.pixels.ptr, animation.frames[0].pixels.ptr);
    try testing.expectEqual(image.pixels.len, animation.frames[1].pixels.len);
    for (0..6) |texel| {
        const pixel = animation.frames[1].pixels[texel * 4 ..][0..4];
        try testing.expect(pixel[0] == pixel[1] and pixel[1] == pixel[2] and (pixel[0] == 0 or pixel[0] == 0xff));
        try testing.expectEqual(0xff, pixel[3]);
    }
    // The first asks for no time, and the second for ten hundredths of a
    // second.
    try testing.expectEqual(short_frame_duration, animation.frames[0].duration);
    try testing.expectEqual(Io.Duration.fromMilliseconds(100), animation.frames[1].duration);
    try testing.expectEqual(null, animation.plays);
}

test "decode leaves the transparent index of a GIF clear" {
    // A red pixel, and one of the index that the graphic control extension
    // names as transparent.
    const bytes = "GIF89a\x02\x00\x01\x00\x80\x00\x00" ++ "\xff\x00\x00\x00\x00\xff" ++
        "\x21\xf9\x04\x01\x00\x00\x01\x00" ++
        "\x2c\x00\x00\x00\x00\x02\x00\x01\x00\x00\x02\x02\x44\x0a\x00" ++ "\x3b";
    var image = try decode(testing.allocator, bytes);
    defer image.deinit(testing.allocator);
    try testing.expectEqualSlices(u8, &.{ 0xff, 0x00, 0x00, 0xff }, image.pixels[0..4]);
    try testing.expectEqual(0, image.pixels[7]);
}

test "decode reads every frame of an animated WebP" {
    try expectTwoFrames(fixtures.animated_webp);
}

test "decode reads every frame of an animated JPEG XL" {
    try expectTwoFrames(fixtures.animated_jxl);
}

test "decode reads every frame of an animated PNG" {
    try expectTwoFrames(fixtures.animated_png);
}

test "decode refuses an animated PNG with a broken frame, and survives one with a wrong byte" {
    var file = fixtures.animated_png.*;
    // The sequence number of the second frame's control chunk, which is 1.
    const control = std.mem.findLast(u8, &file, "fcTL").?;
    file[control + 7] = 2;
    try testing.expectError(error.InvalidData, decode(testing.allocator, &file));
    file[control + 7] = 1;

    // Each chunk but the image data has a checksum that the decoder
    // compares, so most wrong bytes are errors. A wrong byte in the name of
    // the chunk that makes the file an animated one leaves a still picture.
    for ([_]u8{ 0xff, 0x01, 0x80 }) |mask| {
        for (&file) |*byte| {
            byte.* ^= mask;
            defer byte.* ^= mask;
            var image = decode(testing.allocator, &file) catch continue;
            defer image.deinit(testing.allocator);
            try testing.expectEqual(@as(usize, image.width) * image.height * 4, image.pixels.len);
        }
    }
}

test "decode shows the first frame of an animation that is too big as a whole" {
    const gpa = testing.allocator;
    const frame_size = 3 * 2 * 4;
    for ([_][]const u8{ fixtures.gif, fixtures.animated_png, fixtures.animated_webp, fixtures.animated_jxl }) |file| {
        var whole = try decodeWithin(gpa, file, 2 * frame_size);
        defer whole.deinit(gpa);
        try testing.expectEqual(2, (whole.animation orelse return error.NotAnimated).frames.len);

        for ([_]u64{ 2 * frame_size - 1, frame_size }) |max_pixel_bytes| {
            var still = try decodeWithin(gpa, file, max_pixel_bytes);
            defer still.deinit(gpa);
            try testing.expectEqual(null, still.animation);
            try testing.expectEqualSlices(u8, whole.pixels, still.pixels);
        }
        try testing.expectError(error.Unsupported, decodeWithin(gpa, file, frame_size - 1));
    }

    // More frames than zigimg reads
    var file = fixtures.animated_png.*;
    const control = std.mem.find(u8, &file, "acTL").?;
    std.mem.writeInt(u32, file[control + 4 ..][0..4], std.math.maxInt(u32), .big);
    std.mem.writeInt(u32, file[control + 12 ..][0..4], std.hash.Crc32.hash(file[control..][0..12]), .big);
    var still = try decode(gpa, &file);
    defer still.deinit(gpa);
    try testing.expectEqual(null, still.animation);
    try testing.expectEqualSlices(u8, &opaque_pattern, still.pixels);
}

test "decode refuses a picture of 65535 by 65535 pixels, and one of none" {
    var file = fixtures.qoi.*;
    file[4..12].* = "\x00\x00\xff\xff\x00\x00\xff\xff".*;
    try testing.expectError(error.Unsupported, decode(testing.failing_allocator, &file));
    try testing.expectError(error.InvalidData, decode(testing.allocator, "GIF89a\x00\x00\x00\x00\x00\x00\x00;"));
    try testing.expectError(error.InvalidData, decode(testing.allocator, "P6 0 5 255\n"));
}

/// Expects the opaque pattern and then stripes of black and white, each
/// for a tenth of a second, played without end.
fn expectTwoFrames(bytes: []const u8) !void {
    var image = try decode(testing.allocator, bytes);
    defer image.deinit(testing.allocator);
    try testing.expectEqual(3, image.width);
    try testing.expectEqual(2, image.height);
    try testing.expectEqualSlices(u8, &opaque_pattern, image.pixels);
    const animation = image.animation orelse return error.NotAnimated;
    try testing.expectEqual(2, animation.frames.len);
    try testing.expectEqual(image.pixels.ptr, animation.frames[0].pixels.ptr);
    try testing.expectEqual(image.pixels.len, animation.frames[1].pixels.len);
    const stripe = [_]u8{ 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff, 0xff };
    for (0..3) |pair| try testing.expectEqualSlices(u8, &stripe, animation.frames[1].pixels[pair * 8 ..][0..8]);
    for (animation.frames) |frame| try testing.expectEqual(Io.Duration.fromMilliseconds(100), frame.duration);
    try testing.expectEqual(null, animation.plays);
}

test "decode gives a frame that asks for under 11 ms a tenth of a second" {
    var file = fixtures.gif.*;
    // The delay of the second frame, in hundredths of a second.
    const delay = file[std.mem.findLastLinear(u8, &file, "\x21\xf9\x04").? + 4 ..][0..2];
    for ([_]struct { u16, i64 }{ .{ 0, 100 }, .{ 1, 100 }, .{ 2, 20 }, .{ 7, 70 }, .{ 250, 2500 } }) |entry| {
        const hundredths, const milliseconds = entry;
        std.mem.writeInt(u16, delay, hundredths, .little);
        var image = try decode(testing.allocator, &file);
        defer image.deinit(testing.allocator);
        try testing.expectEqual(Io.Duration.fromMilliseconds(milliseconds), (image.animation orelse return error.NotAnimated).frames[1].duration);
    }
    try testing.expectEqual(Io.Duration.fromMilliseconds(100), durationOf(0.010));
    try testing.expectEqual(Io.Duration.fromMilliseconds(11), durationOf(0.011));
    try testing.expectEqual(short_frame_duration, durationOf(std.math.nan(f32)));
    try testing.expectEqual(short_frame_duration, durationOf(-1));
}

test "decode counts how often a GIF plays as WebKitGTK does" {
    var file = fixtures.gif.*;
    // The count of the Netscape extension, after its name and its size.
    const extension = std.mem.find(u8, &file, "NETSCAPE2.0").?;
    const count = file[extension + 13 ..][0..2];
    for ([_]struct { u16, ?u32 }{ .{ 0, null }, .{ 1, 2 }, .{ 5, 6 } }) |entry| {
        const written, const plays = entry;
        std.mem.writeInt(u16, count, written, .little);
        var image = try decode(testing.allocator, &file);
        defer image.deinit(testing.allocator);
        try testing.expectEqual(plays, (image.animation orelse return error.NotAnimated).plays);
    }
    // A file with no such extension plays once.
    var short: [fixtures.gif.len - 19]u8 = undefined;
    @memcpy(short[0 .. extension - 3], file[0 .. extension - 3]);
    @memcpy(short[extension - 3 ..], file[extension + 16 ..]);
    var image = try decode(testing.allocator, &short);
    defer image.deinit(testing.allocator);
    try testing.expectEqual(1, (image.animation orelse return error.NotAnimated).plays);
    // Any other format gives the times it plays in all.
    try testing.expectEqual(null, playsOf(zigimg.Image.AnimationLoopInfinite, false));
    try testing.expectEqual(3, playsOf(3, false));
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
    // The sample ends its lines: zigimg runs off the end of bytes with no line
    // end while it looks for an XBM, and then the error is `InvalidData`.
    try testing.expectError(error.Unsupported, decode(testing.allocator, "<svg xmlns='http://www.w3.org/2000/svg'/>\n"));
    // Too short to tell the format of.
    try testing.expectError(error.InvalidData, decode(testing.allocator, ""));
}

/// A file of every format that the fixtures hold.
const all_files = [_][]const u8{
    fixtures.png,          fixtures.jpeg,          fixtures.qoi,
    fixtures.bmp,          fixtures.webp,          fixtures.gif,
    fixtures.animated_png, fixtures.animated_webp, fixtures.animated_jxl,
};

test "decode returns an error for a file that ends early" {
    for (all_files) |file| {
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
    for (all_files) |file| {
        const corrupt = try testing.allocator.dupe(u8, file);
        defer testing.allocator.free(corrupt);
        for ([_]u8{ 0xff, 0x01, 0x80 }) |mask| {
            for (corrupt) |*byte| {
                byte.* ^= mask;
                defer byte.* ^= mask;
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
    corrupt[std.mem.find(u8, &corrupt, "IEND").? - 9] ^= 1;
    try testing.expectError(error.InvalidData, decode(testing.allocator, &corrupt));
}

test "decode frees what it holds when memory runs out" {
    const Check = struct {
        fn run(gpa: Allocator, bytes: []const u8) !void {
            var image = try decode(gpa, bytes);
            image.deinit(gpa);
        }
    };
    for (all_files) |file| {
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

    /// Lossless, two frames of a tenth of a second each, played without end.
    const animated_webp = "\x52\x49\x46\x46\xa0\x00\x00\x00\x57\x45\x42\x50\x56\x50\x38\x58\x0a\x00\x00\x00" ++
        "\x12\x00\x00\x00\x02\x00\x00\x01\x00\x00\x41\x4e\x49\x4d\x06\x00\x00\x00\x00\x00" ++
        "\x00\x00\x00\x00\x41\x4e\x4d\x46\x3e\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00" ++
        "\x00\x01\x00\x00\x64\x00\x00\x02\x56\x50\x38\x4c\x26\x00\x00\x00\x2f\x02\x40\x00" ++
        "\x00\x2f\x20\x10\x48\xda\x1f\x7a\x8d\xf9\x17\x10\x14\xf9\x3f\xda\xfc\x07\xb2\xa5" ++
        "\x0c\x06\x05\x69\x1b\xb0\xb8\x7b\x4a\x16\xd1\xff\xb8\x56\x41\x4e\x4d\x46\x2e\x00" ++
        "\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x00\x01\x00\x00\x64\x00\x00\x00\x56\x50" ++
        "\x38\x4c\x15\x00\x00\x00\x2f\x02\x40\x00\x10\x17\x30\xff\xf3\x3f\xff\xf3\x1f\x80" ++
        "\x87\x67\x80\x44\xf4\x3f\x04\x00";

    /// Two frames of a tenth of a second each, played without end. The second
    /// is clear wherever the first has the stripe's color already, so it shows
    /// the stripes only as the decoder composes it over the first.
    const animated_png = "\x89\x50\x4e\x47\x0d\x0a\x1a\x0a\x00\x00\x00\x0d\x49\x48\x44\x52\x00\x00\x00\x03" ++
        "\x00\x00\x00\x02\x08\x06\x00\x00\x00\x9d\x74\x66\x1a\x00\x00\x00\x08\x61\x63\x54" ++
        "\x4c\x00\x00\x00\x02\x00\x00\x00\x00\xf3\x8d\x93\x70\x00\x00\x00\x1a\x66\x63\x54" ++
        "\x4c\x00\x00\x00\x00\x00\x00\x00\x03\x00\x00\x00\x02\x00\x00\x00\x00\x00\x00\x00" ++
        "\x00\x00\x01\x00\x0a\x00\x00\x3f\xb6\x5c\x58\x00\x00\x00\x18\x49\x44\x41\x54\x78" ++
        "\xda\x63\xf8\xcf\xc0\xf0\x1f\x0c\x19\xfe\x03\x49\x20\x60\x00\xb1\x80\x4c\x00\xa8" ++
        "\x71\x0d\xf3\x5f\x4a\x06\x60\x00\x00\x00\x1a\x66\x63\x54\x4c\x00\x00\x00\x01\x00" ++
        "\x00\x00\x03\x00\x00\x00\x02\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x0a\x00" ++
        "\x01\xd3\xc2\x86\x1a\x00\x00\x00\x18\x66\x64\x41\x54\x00\x00\x00\x02\x78\xda\x63" ++
        "\x60\x60\x60\xf8\x0f\x02\x20\x9a\x01\x06\x40\x02\x00\x7b\x9e\x09\xf7\x30\x67\x17" ++
        "\x27\x00\x00\x00\x00\x49\x45\x4e\x44\xae\x42\x60\x82";

    /// Lossless, two frames of a tenth of a second each, played without end.
    const animated_jxl = "\xff\x0a\x08\x40\xc1\x00\xd6\x04\x08\x00\x20\x99\x00\x00\x94\x00\x4b\x18\x93\x8e" ++
        "\x85\x83\x24\xb1\x06\xc5\xce\x53\xb1\x01\x00\x00\xf0\x17\x10\x03\x80\xfc\xfa\x7c" ++
        "\xd4\xe7\x23\xbf\xbe\x5e\x7e\xbe\x7c\xdc\xec\xbd\x0f\x08\x00\x20\x59\x00\x00\x64" ++
        "\x00\x4b\x18\x8b\x15\xc2\x09\x6c\x5b\x09\xbc\x5d\x40\x04\x80\xcc\xdf\xed\x73\x07" ++
        "\x14\x4d\xd4\x4f\x50\x14";
};

test {
    _ = @import("image/alpha.zig");
    _ = @import("image/animated_test.zig");
    _ = @import("image/element.zig");
    _ = @import("image/held_test.zig");
    _ = @import("image/keyed_test.zig");
    _ = @import("image/test.zig");
    _ = @import("image/orientation.zig");
    _ = Profile;
}
