//! The source of a player that decodes a video file: FFmpeg's demuxer and
//! decoder, through its Zig bindings, which only a build with `-Dvideo`
//! has.
//!
//! `openPath` reads the start of the file for what the player needs
//! before a picture is decoded: the size, the turn, the length and the
//! frame rate. Everything else happens on the player's decoding task:
//! `begin` opens the decoder, on the renderer's GPU when the renderer has
//! one to share and the GPU decodes the file's codec, and in software
//! otherwise, and `next` decodes one picture.
//!
//! How often a picture's bytes are copied depends on where it is decoded:
//!
//! - On the GPU, the decoder writes the picture into images of the
//!   renderer's device, and `next` moves the decoder's frame, which names
//!   them, into the player's slot. Nothing is copied.
//! - In software, FFmpeg decodes into its own planes, and `next` converts
//!   them once into the slot's bytes, as NV12 for a renderer that samples
//!   luma and color differences, or as RGBA. That pass is the one time
//!   zui writes the picture in memory.
//!
//! The file is read through `std.Io`, by an `Io.File.Reader` that FFmpeg
//! reads and seeks through, so the reads are the decoding task's and take
//! part in its cancelation.
//!
//! Its shape follows std/Io/File/Reader.zig: a struct that owns what it
//! opened, made by a function that names where the bytes come from, and
//! closed by `deinit`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const ffmpeg = @import("ffmpeg");
const Player = @import("Player.zig");
const File = @This();

const log = std.log.scoped(.video);

io: Io,
demuxer: ffmpeg.Demuxer,
/// The file and its reader, when `openPath` opened it.
opened: ?*Opened,
options: Options,
/// The stream that holds the pictures.
stream: usize,
video: ffmpeg.Demuxer.Stream.Video,
length: ?Io.Duration,
has_sound: bool,
can_seek: bool,

// What follows is the decoding task's, from `begin` on.

/// The renderer's device as FFmpeg holds it, while the decoder may decode
/// on it.
device: ?ffmpeg.vulkan.Device = null,
decoder: ?ffmpeg.Decoder = null,
packet: ?ffmpeg.Packet = null,
/// The frame the decoder fills.
frame: ?ffmpeg.Frame = null,
/// A frame that a picture decoded on the GPU is copied down into, for a
/// renderer that cannot draw it where it is.
downloaded: ?ffmpeg.Frame = null,
scaler: ffmpeg.Scaler = .init(.{}),
/// Whether the file has no packet left and the decoder was told.
is_ended: bool = false,
/// Whether `next` said once that a picture came out of the GPU's decoder
/// or out of the software one.
has_reported: bool = false,

pub const Options = struct {
    /// Whether the GPU decodes the file when the renderer has a device to
    /// share and the device decodes the file's codec. Without, FFmpeg
    /// decodes in software.
    decodes_on_gpu: bool = true,
    /// The threads a software decoder may start. Null leaves the number to
    /// FFmpeg, which starts one for each core.
    thread_count: ?u32 = null,
};

/// The decoder's frame of a picture that the GPU decoded, which names the
/// images it is in.
pub const Held = struct {
    frame: ?ffmpeg.Frame = null,

    pub const none: Held = .{};

    pub fn drop(held: *Held) void {
        if (held.frame) |*frame| frame.deinit();
        held.frame = null;
    }
};

/// The renderer's device, for FFmpeg to decode on.
pub const Gpu = struct {
    /// The device as the bindings take one that another program made. The
    /// renderer keeps what its slices point at for as long as it lives.
    device: ffmpeg.vulkan.Device.Options,
};

pub const OpenError = ffmpeg.Error || Allocator.Error || Io.File.OpenError || error{NoVideo};

const Opened = struct {
    file: Io.File,
    reader: Io.File.Reader,
    buffer: [64 * 1024]u8,
};

/// Opens the video file at `sub_path` in `dir` and reads what its start
/// says of it.
pub fn openPath(gpa: Allocator, io: Io, dir: Io.Dir, sub_path: []const u8, options: Options) OpenError!File {
    const opened = try gpa.create(Opened);
    errdefer gpa.destroy(opened);
    opened.file = try dir.openFile(io, sub_path, .{});
    errdefer opened.file.close(io);
    opened.reader = opened.file.reader(io, &opened.buffer);
    var file = try open(gpa, io, .fromFile(&opened.reader), options);
    file.opened = opened;
    return file;
}

/// Opens the video that `reader` gives, which outlives the file. It plays
/// from its start and cannot seek.
pub fn openReader(gpa: Allocator, io: Io, reader: *Io.Reader, options: Options) OpenError!File {
    return open(gpa, io, .{ .reader = reader }, options);
}

fn open(gpa: Allocator, io: Io, source: ffmpeg.Source, options: Options) OpenError!File {
    var demuxer = try ffmpeg.Demuxer.openReader(gpa, source, .{});
    errdefer demuxer.deinit();
    const index = demuxer.bestStream(.video) orelse return error.NoVideo;
    const stream = demuxer.stream(index);
    return .{
        .io = io,
        .demuxer = demuxer,
        .opened = null,
        .options = options,
        .stream = index,
        .video = stream.media.video,
        .length = demuxer.duration() orelse stream.duration,
        .has_sound = demuxer.bestStream(.audio) != null,
        .can_seek = source.seek != null,
    };
}

pub fn deinit(file: *File, gpa: Allocator) void {
    if (file.frame) |*frame| frame.deinit();
    if (file.downloaded) |*frame| frame.deinit();
    if (file.packet) |*packet| packet.deinit();
    file.scaler.deinit();
    if (file.decoder) |*decoder| decoder.deinit();
    if (file.device) |*device| device.deinit();
    file.demuxer.deinit();
    if (file.opened) |opened| {
        opened.file.close(file.io);
        gpa.destroy(opened);
    }
    file.* = undefined;
}

pub fn info(file: *const File) Player.Info {
    const rate = file.video.frame_rate;
    return .{
        .width = file.video.width,
        .height = file.video.height,
        .turns = @intCast((file.video.rotation / 90) % 4),
        .duration = file.length,
        .frame_duration = if (rate) |r|
            if (r.numerator > 0 and r.denominator > 0) .fromNanoseconds(@divFloor(@as(i96, std.time.ns_per_s) * r.denominator, r.numerator)) else .fromMilliseconds(40)
        else
            .fromMilliseconds(40),
        .has_sound = file.has_sound,
    };
}

/// How the decoder that `begin` opened decodes, or null before it.
pub fn acceleration(file: *const File) ?ffmpeg.Decoder.Acceleration {
    return if (file.decoder) |decoder| decoder.acceleration else null;
}

pub const BeginError = ffmpeg.Error || Allocator.Error;

/// Opens the decoder, for a renderer that draws from `target`. A device
/// that cannot be shared with FFmpeg is no error: the file then decodes
/// in software.
pub fn begin(file: *File, gpa: Allocator, target: Player.Target) BeginError!void {
    if (target.gpu != null and file.options.decodes_on_gpu and ffmpeg.vulkan.enabled) {
        file.device = ffmpeg.vulkan.Device.init(gpa, target.gpu.?.device) catch |err| device: {
            log.warn("FFmpeg cannot decode on the renderer's device, and decodes in software: {t}", .{err});
            break :device null;
        };
    }
    file.decoder = try .init(&file.demuxer, file.stream, .{
        .thread_count = file.options.thread_count,
        .vulkan = if (file.device) |*device| device else null,
    });
    file.packet = try .init();
    file.frame = try .init();
}

/// Moves to the last key frame at or before `place`, so that the pictures
/// `next` returns start there. A file that cannot seek stays where it is.
pub fn seek(file: *File, place: Io.Duration) ffmpeg.Error!void {
    if (!file.can_seek) return;
    try file.demuxer.seek(place, .{});
    file.decoder.?.flush();
    file.is_ended = false;
}

pub const NextError = ffmpeg.Error || Allocator.Error;

/// Decodes the next picture into `picture`, for a renderer that draws
/// from `target`, and returns whether the file had one.
pub fn next(file: *File, gpa: Allocator, picture: *Player.Picture, target: Player.Target) NextError!bool {
    const decoder = &file.decoder.?;
    const frame = &file.frame.?;
    const packet = &file.packet.?;
    while (!try decoder.receive(frame)) {
        if (file.is_ended) return false;
        while (true) {
            if (!try file.demuxer.readPacket(packet)) {
                try decoder.sendEnd();
                file.is_ended = true;
                break;
            }
            defer packet.clear();
            if (packet.streamIndex() != file.stream) continue;
            try decoder.send(packet);
            break;
        }
    }
    if (!file.has_reported) {
        file.has_reported = true;
        log.info("{s} decodes on {s}: {d}x{d} {t}", .{ decoder.name(), if (frame.isHardware()) "the GPU" else "the processor", frame.width(), frame.height(), frame.pixelFormat() });
    }
    picture.time = frame.time orelse .zero;
    picture.width = frame.width();
    picture.height = frame.height();
    picture.color = colorOf(frame);
    if (frame.isHardware() and target.gpu != null) {
        // The slot takes the decoder's frame, and the decoder the frame
        // the slot held, which its next `receive` empties.
        if (picture.held.frame == null) picture.held.frame = try .init();
        std.mem.swap(ffmpeg.Frame, frame, &picture.held.frame.?);
        picture.format = .gpu;
        picture.bytes = &.{};
        return true;
    }
    var from = frame;
    if (frame.isHardware()) {
        if (file.downloaded == null) file.downloaded = try .init();
        try frame.download(&file.downloaded.?);
        from = &file.downloaded.?;
    }
    const format: ffmpeg.Scaler.Format = if (target.format == .nv12) .nv12 else .rgba;
    picture.format = if (target.format == .nv12) .nv12 else .rgba;
    const bytes = try picture.reserve(gpa, format.len(picture.width, picture.height));
    try file.scaler.convert(from, .tight(format, bytes, picture.width, picture.height));
    return true;
}

/// How the luma and the color differences of `frame` turn into colors. A
/// frame that names no matrix takes the one of its size, BT.709 from 720
/// rows up and BT.601 under, as players do.
fn colorOf(frame: *const ffmpeg.Frame) Player.Color {
    const space: Player.Color.Space = switch (frame.colorSpace()) {
        .bt709 => .bt709,
        .bt470bg, .smpte170m => .bt601,
        .bt2020_ncl, .bt2020_cl => .bt2020,
        else => if (frame.height() >= 720) .bt709 else .bt601,
    };
    const is_full_range = switch (frame.colorRange()) {
        .full => true,
        .limited => false,
        else => switch (frame.pixelFormat()) {
            .yuvj420p, .yuvj422p, .yuvj444p => true,
            else => false,
        },
    };
    return .{ .space = space, .is_full_range = is_full_range };
}
