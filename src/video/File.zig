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
//! - On the GPU, the decoder writes the picture into an image of the
//!   renderer's device, and `next` moves the decoder's frame, which names
//!   it, into the player's slot. Nothing is copied. The GPU decodes H.264,
//!   HEVC, VP9 and AV1 so. FFmpeg submits its own commands from the
//!   threads that decode, to the renderer's queue among others, and takes
//!   the renderer's lock on that queue around each (`ffi/QueueLock.zig`).
//! - In software, FFmpeg decodes into its own planes, and `next` converts
//!   them once into the slot's bytes, as NV12 for a renderer that samples
//!   luma and color differences, or as RGBA. That pass is the one time
//!   zui writes the picture in memory.
//!
//! A file opened with `Options.sound` has its sound decoded beside its
//! pictures, by the same task and as far as the pictures are: each packet
//! of the sound's stream that `next` passes on its way to a picture's is
//! decoded, resampled to the format asked for, and written to the
//! player's `Sound`. A file opened without decodes no sound.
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
const QueueLock = @import("ffi/QueueLock.zig");
const Sound = @import("Sound.zig");
const File = @This();

const log = std.log.scoped(.video);

io: Io,
demuxer: ffmpeg.Demuxer,
/// The file and its reader, when `openPath` opened it.
opened: ?*Opened,
options: Options,
/// The stream that holds the pictures.
stream: usize,
codec: ffmpeg.Codec,
video: ffmpeg.Demuxer.Stream.Video,
length: ?Io.Duration,
has_sound: bool,
can_seek: bool,

// What follows is the decoding task's, from `begin` on.

/// The renderer's device as FFmpeg holds it, while the decoder may decode
/// on it.
device: ?ffmpeg.vulkan.Device = null,
/// The renderer's lock on its queue as FFmpeg takes it, while `device` is
/// made. FFmpeg keeps a pointer to it.
queue_lock: ?QueueLock = null,
decoder: ?ffmpeg.Decoder = null,
packet: ?ffmpeg.Packet = null,
/// The frame the decoder fills.
frame: ?ffmpeg.Frame = null,
/// A frame that a picture decoded on the GPU is copied down into, for a
/// renderer that cannot draw it where it is.
downloaded: ?ffmpeg.Frame = null,
scaler: ffmpeg.Scaler = .init(.{}),
/// Whether the decoder was opened for a renderer with a device to share.
is_shared: bool = false,
/// Whether the file has no packet left and the decoder was told.
is_ended: bool = false,
/// Whether `next` said once that a picture came out of the GPU's decoder
/// or out of the software one.
has_reported: bool = false,

/// Where the file's sound goes, when the options asked for it and the
/// file has some.
sound: ?*Sound = null,
sound_stream: usize = 0,
sound_decoder: ?ffmpeg.Decoder = null,
sound_frame: ?ffmpeg.Frame = null,
resampler: ffmpeg.Resampler = .init(.{ .sample_rate = 0 }),
/// The samples of one frame of sound, resampled. It grows to the largest
/// frame and stays.
converted: []f32 = &.{},
/// The place of the first sound decoded since the last seek, and how many
/// moments were written from there on. A sound's place is counted and not
/// read from each frame, so that it has no steps where a file's times are
/// rounded.
sound_start: ?Io.Duration = null,
sound_moments: u64 = 0,
/// Whether a fault in the sound was reported, which is done once.
has_sound_fault: bool = false,

pub const Options = struct {
    /// Whether the GPU decodes the file when the renderer has a device to
    /// share and the device decodes the file's codec. Without, FFmpeg
    /// decodes in software.
    decodes_on_gpu: bool = true,
    /// The threads a software decoder may start. Null leaves the number to
    /// FFmpeg, which starts one for each core.
    thread_count: ?u32 = null,
    /// The format an output of sound takes. Null decodes no sound. With a
    /// format, a file that has sound gives the player a `Sound`, which
    /// the player plays, and the player's clock follows what the output
    /// says it played.
    sound: ?Sound.Format = null,
    /// What the system's mixer shows the sound as. A file opened by its
    /// path is titled with its name unless this says a title. The strings
    /// are copied.
    label: Sound.Label = .{},
};

/// The decoder's frame of a picture that the GPU decoded, which names the
/// image it is in.
pub const Held = struct {
    frame: ?ffmpeg.Frame = null,
    /// The image, while `frame` holds a picture a renderer draws from it.
    image: ?Image = null,

    pub const none: Held = .{};

    pub fn drop(held: *Held) void {
        if (held.frame) |*frame| frame.deinit();
        held.frame = null;
        held.image = null;
    }
};

/// The image of the renderer's device that the GPU decoded a picture
/// into: one image of two planes, luma and pairs of color differences.
/// FFmpeg owns it, and it lives while the slot holds the picture.
pub const Image = struct {
    picture: ffmpeg.vulkan.Picture,
    /// The image's size, which is the picture's rounded up to the blocks
    /// the codec works in: 1088 rows for a picture of 1080 in H.264. The
    /// picture is its top-left part.
    width: u32,
    height: u32,

    /// What a renderer needs of the image to read it in a submission.
    pub const Use = struct {
        /// The `VkImage`, as a number.
        image: u64,
        /// The pool the image came out of. Another pool may give an image
        /// of the same number.
        pool: usize,
        /// The `VkImageLayout` the image is in before the submission.
        layout: u32,
        /// The `VkSemaphore` of the image, a timeline, as a number, and
        /// the value the submission waits for. The submission signals the
        /// value after it.
        semaphore: u64,
        value: u64,
    };

    /// Says that the caller's next submission reads the image: returns
    /// what the submission waits for and moves the image out of, and
    /// tells FFmpeg that it leaves the image in `layout`, last used with
    /// `access`, a `VkAccessFlags2`. The decoder's next use of the image
    /// then waits for the submission. Threadsafe.
    pub fn use(image: Image, layout: u32, access: u64) Use {
        image.picture.lock();
        defer image.picture.unlock();
        const state = image.picture.image(0);
        image.picture.update(0, .{
            .layout = layout,
            .access = access,
            .semaphore_value = state.semaphore_value + 1,
            .queue_family = state.queue_family,
        });
        return .{
            .image = @backingInt(state.image),
            .pool = @intFromPtr(image.picture.frames),
            .layout = state.layout,
            .semaphore = @backingInt(state.semaphore),
            .value = state.semaphore_value,
        };
    }

    /// The `VkImage` and its pool, for a renderer to know the image by.
    pub fn name(image: Image) [2]u64 {
        image.picture.lock();
        defer image.picture.unlock();
        return .{ @backingInt(image.picture.image(0).image), @intFromPtr(image.picture.frames) };
    }
};

/// The renderer's device, for FFmpeg to decode on, as the bindings take a
/// device that another program made. The renderer fills it.
pub const Gpu = struct {
    instance: ffmpeg.vulkan.Instance,
    physical_device: ffmpeg.vulkan.PhysicalDevice,
    logical_device: ffmpeg.vulkan.LogicalDevice,
    get_instance_proc_addr: ffmpeg.vulkan.GetInstanceProcAddr,
    /// The extensions the device was made with, which name what it
    /// decodes. The strings outlive the player.
    extensions: [max_extensions][*:0]const u8 = undefined,
    extension_count: usize = 0,
    /// The queue families FFmpeg may use, in the order it looks through
    /// them: the renderer's, which FFmpeg submits its own work to and
    /// which makes its images the renderer's to read, and the one that
    /// decodes.
    families: [max_families]ffmpeg.vulkan.QueueFamily = undefined,
    family_count: usize = 0,
    /// The renderer's lock on its queue, which FFmpeg takes around each
    /// of its submissions. It outlives the player.
    queue_lock: *Io.Mutex,

    pub const max_extensions = 8;
    pub const max_families = 4;
};

/// `VK_IMAGE_USAGE_SAMPLED_BIT` and `VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT`:
/// what an image needs for a renderer to sample each of its planes
/// through a view of the plane.
const usage_sampled = 0x4;
const create_mutable_format = 0x8;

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
    var titled = options;
    if (titled.label.title == null) titled.label.title = Io.Dir.path.basename(sub_path);
    var file = try open(gpa, io, .fromFile(&opened.reader), titled);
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
    const sound_stream = demuxer.bestStream(.audio);
    const sound: ?*Sound = if (options.sound) |format| if (sound_stream != null) try Sound.create(gpa, format, options.label) else null else null;
    // The label's strings are the caller's, and the sound has its copies.
    var kept = options;
    kept.label = .{};
    return .{
        .io = io,
        .demuxer = demuxer,
        .opened = null,
        .options = kept,
        .stream = index,
        .codec = stream.codec,
        .video = stream.media.video,
        .length = demuxer.duration() orelse stream.duration,
        .has_sound = sound_stream != null,
        .can_seek = source.seek != null,
        .sound = sound,
        .sound_stream = sound_stream orelse 0,
        .resampler = if (sound) |made| .init(.{ .sample_rate = made.format.sample_rate, .channel_count = made.format.channel_count }) else .init(.{ .sample_rate = 0 }),
    };
}

pub fn deinit(file: *File, gpa: Allocator) void {
    if (file.frame) |*frame| frame.deinit();
    if (file.downloaded) |*frame| frame.deinit();
    if (file.packet) |*packet| packet.deinit();
    file.scaler.deinit();
    if (file.decoder) |*decoder| decoder.deinit();
    if (file.device) |*device| device.deinit();
    if (file.sound_frame) |*frame| frame.deinit();
    if (file.sound_decoder) |*decoder| decoder.deinit();
    file.resampler.deinit();
    gpa.free(file.converted);
    if (file.sound) |sound| sound.destroy(gpa);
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

/// How often FFmpeg took the renderer's lock on its queue to submit work
/// of its own, or zero for a file that decodes on no device. Threadsafe.
pub fn submissions(file: *File) u64 {
    return if (file.queue_lock) |*lock| lock.count() else 0;
}

pub const BeginError = ffmpeg.Error || Allocator.Error;

/// Opens the decoder, for a renderer that draws from `target`. A device
/// that cannot be shared with FFmpeg is no error: the file then decodes
/// in software. A second call, for a renderer that took the window over,
/// opens the decoder again when the new renderer has a device to share and
/// the old had none, or the other way about. The caller then seeks to
/// where it was.
pub fn begin(file: *File, gpa: Allocator, target: Player.Target) BeginError!void {
    const shares = target.gpu != null and file.options.decodes_on_gpu and ffmpeg.vulkan.enabled;
    if (file.decoder != null and shares == file.is_shared) return;
    if (file.decoder) |*decoder| decoder.deinit();
    file.decoder = null;
    if (shares and file.device == null) {
        const gpu = &target.gpu.?;
        // The file is in its player by now, and stays where it is.
        file.queue_lock = .{ .mutex = gpu.queue_lock, .io = file.io };
        file.device = ffmpeg.vulkan.Device.init(gpa, .{
            .instance = gpu.instance,
            .physical_device = gpu.physical_device,
            .logical_device = gpu.logical_device,
            .get_instance_proc_addr = gpu.get_instance_proc_addr,
            .device_extensions = gpu.extensions[0..gpu.extension_count],
            .queue_families = gpu.families[0..gpu.family_count],
            .queue_lock = file.queue_lock.?.shared(),
        }) catch |err| device: {
            log.warn("FFmpeg cannot decode on the renderer's device, and decodes in software: {t}", .{err});
            break :device null;
        };
    }
    // A picture a renderer still draws may be in an image of the device,
    // so the device stays until `deinit`, also when no decoder uses it.
    file.decoder = try .init(&file.demuxer, file.stream, .{
        .thread_count = file.options.thread_count,
        .vulkan = if (shares) if (file.device) |*device| device else null else null,
    });
    file.is_shared = shares;
    if (file.packet == null) file.packet = try .init();
    if (file.frame == null) file.frame = try .init();
    if (file.sound != null and file.sound_decoder == null) {
        // Sound decodes in a fraction of the time it plays for, so one
        // thread is enough.
        file.sound_decoder = try .init(&file.demuxer, file.sound_stream, .{ .thread_count = 1 });
        file.sound_frame = try .init();
    }
    file.is_ended = false;
    file.has_reported = false;
}

/// Moves to the last key frame at or before `place`, so that the pictures
/// `next` returns start there. A file that cannot seek stays where it is.
pub fn seek(file: *File, place: Io.Duration) ffmpeg.Error!void {
    if (!file.can_seek) return;
    try file.demuxer.seek(place, .{});
    file.decoder.?.flush();
    file.is_ended = false;
    const sound = file.sound orelse return;
    file.sound_decoder.?.flush();
    // What the resampler held back is sound of the place the file left.
    const kept = file.resampler;
    file.resampler.deinit();
    file.resampler = .init(.{ .sample_rate = kept.sample_rate, .channel_count = kept.channel_count });
    file.sound_start = null;
    file.sound_moments = 0;
    sound.reset(file.io, place);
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
                if (file.sound) |sound| {
                    try file.decodeSound(gpa, null);
                    sound.finish(file.io);
                }
                file.is_ended = true;
                break;
            }
            defer packet.clear();
            if (packet.streamIndex() != file.stream) {
                if (file.sound != null and packet.streamIndex() == file.sound_stream) try file.decodeSound(gpa, packet);
                continue;
            }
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
    picture.held.image = null;
    if (target.gpu != null) if (imageOf(frame)) |image| {
        // The slot takes the decoder's frame, and the decoder the frame
        // the slot held, which its next `receive` empties.
        if (picture.held.frame == null) picture.held.frame = try .init();
        std.mem.swap(ffmpeg.Frame, frame, &picture.held.frame.?);
        picture.held.image = image;
        picture.format = .gpu;
        // What the slot held of a picture decoded in software, for the
        // renderer that drew the window's first frames.
        if (picture.buffer.len != 0) picture.clearAndFree(gpa);
        return true;
    };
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

/// Decodes `packet` of the sound's stream, or what the decoder holds back
/// at the end of the file when `packet` is null, and writes it to the
/// player's sound in the format its output takes. A fault in the sound
/// leaves a gap in it and the pictures go on.
fn decodeSound(file: *File, gpa: Allocator, packet: ?*const ffmpeg.Packet) Allocator.Error!void {
    file.writeSound(gpa, packet) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            if (file.has_sound_fault) return;
            file.has_sound_fault = true;
            log.warn("a video's sound has a gap: {t}", .{err});
        },
    };
}

fn writeSound(file: *File, gpa: Allocator, packet: ?*const ffmpeg.Packet) NextError!void {
    const sound = file.sound.?;
    const decoder = &file.sound_decoder.?;
    const frame = &file.sound_frame.?;
    const channels = sound.format.channel_count;
    if (packet) |given| try decoder.send(given) else try decoder.sendEnd();
    while (try decoder.receive(frame)) {
        const bound = file.resampler.outputBound(frame) * channels;
        if (file.converted.len < bound) file.converted = try gpa.realloc(file.converted, bound);
        const moments = try file.resampler.convert(frame, file.converted);
        file.putSound(sound, frame.time, moments);
    }
    if (packet != null or file.converted.len == 0) return;
    while (true) {
        const moments = try file.resampler.drain(file.converted);
        if (moments == 0) return;
        file.putSound(sound, null, moments);
    }
}

fn putSound(file: *File, sound: *Sound, time: ?Io.Duration, moments: usize) void {
    if (file.sound_start == null) file.sound_start = time orelse .zero;
    const place: Io.Duration = .fromNanoseconds(file.sound_start.?.nanoseconds + sound.durationOf(file.sound_moments).nanoseconds);
    sound.write(file.io, place, file.converted[0 .. moments * sound.format.channel_count]);
    file.sound_moments += moments;
}

/// The image `frame` is in, when the GPU decoded it into one that a
/// renderer can sample: eight bits a sample, luma and color differences
/// as two planes of one image.
fn imageOf(frame: *const ffmpeg.Frame) ?Image {
    const picture = frame.vulkan() orelse return null;
    if (picture.software_format != .nv12 or picture.image_count != 1 or picture.layer_count != 1) return null;
    if ((picture.usage & usage_sampled) == 0 or (picture.create_flags & create_mutable_format) == 0) return null;
    return .{ .picture = picture, .width = picture.image_width, .height = picture.image_height };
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
