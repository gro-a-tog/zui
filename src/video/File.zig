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
//! A player that plays faster or slower than the file says has the sound
//! stretched to last as long as its pictures, at the pitch it has:
//! `setRate` names the rate, and the resampled sound then goes through a
//! `Stretch` on its way to the `Sound`. The file then keeps `sound_ahead`
//! of playing in the `Sound` and no more, so that a rate set next is
//! heard soon:
//!
//! - A stretch holds some of its sound back, and at a faster rate an
//!   output takes the sound beside a picture in less time, so the file
//!   reads on past the picture it decoded while the `Sound` holds less.
//!   The packets of pictures it passes wait in `ahead`, and `next` takes
//!   them from there.
//! - A file may keep a second of sound in one piece, which at a quarter
//!   of the rate plays for four, so the sound decoded waits in `waiting`
//!   while the `Sound` holds enough, and is stretched as the `Sound`
//!   empties. `topUp` does both, and the decoding task calls it between
//!   the pictures too.
//!
//! At the file's own rate it makes no stretch, reads no packet ahead, and
//! writes each sound as it decodes it.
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
const Stretch = @import("Stretch.zig");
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
/// Whether the file has no packet left to read. The decoder is told once
/// it has had the packets of `ahead`.
has_read_all: bool = false,
/// The packets of pictures that the file read past for the sound after
/// them, the oldest at `ahead_start`, each in a packet of its own. Made
/// the first time the file reads ahead, and kept.
ahead: []ffmpeg.Packet = &.{},
ahead_start: usize = 0,
ahead_count: usize = 0,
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
/// The seconds of the file that play in each second, which the sound is
/// stretched for. At 1 it is written as it is.
rate: f32 = 1,
/// What stretches the sound decoded since the rate last changed or the
/// file last moved, at another rate than the file's own.
stretch: ?Stretch = null,
/// The samples of one read of the stretch. Made with the first stretch,
/// and kept.
stretched: []f32 = &.{},
/// The place sought last. Sound from before it is left out before it is
/// stretched, so that a stretch starts at the place.
sound_from: Io.Duration = .zero,
/// Sound that was decoded at another rate than the file's own and that
/// the stretch has not had, from the sample `waiting_start` on. It grows
/// to what the file keeps in one piece, and stays.
waiting: std.ArrayList(f32) = .empty,
waiting_start: usize = 0,
/// The place in the file of the first sound that went into `waiting`
/// since it was last empty, and how many moments the stretch has had of
/// it since.
waiting_origin: Io.Duration = .zero,
waiting_gone: u64 = 0,
/// Whether the player's `Sound` was told that the file has no more.
is_sound_ended: bool = false,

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

/// How much sound the file keeps in the player's `Sound` while it has
/// more, as the time it plays for, while its sound is stretched. An output
/// reads a cycle of its graph ahead of the speaker, and the daemon's own
/// queue on top of that, which is some hundredths of a second together,
/// and the decoding task tops the sound up each `Player.top_up_period`. A rate
/// set while this plays is heard once it has played.
pub const sound_ahead: Io.Duration = .fromMilliseconds(200);

/// How much sound waits to be stretched at most. More than that goes to
/// the player's `Sound` whatever it holds, which then drops its oldest as
/// it does at the file's own rate: nothing reads it, or the file keeps
/// its sound further from its pictures than a `Sound` is long.
const waiting_limit: Io.Duration = .fromSeconds(2);

/// How many moments of the sound that waits a stretch gets at a time.
const feed_len = 1024;

/// How many packets of pictures wait at most while the file reads ahead
/// for sound: two seconds of a file of 60 pictures a second. A file whose
/// sound lies further behind its pictures than that plays with gaps in
/// its sound at a rate of four.
const ahead_len = 128;

/// How many moments of sound one read of a stretch takes.
const stretched_len = 4096;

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
    if (file.stretch) |*stretch| stretch.deinit();
    gpa.free(file.stretched);
    file.waiting.deinit(gpa);
    for (file.ahead) |*packet| packet.deinit();
    gpa.free(file.ahead);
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
    file.has_read_all = false;
    // The packets read ahead are of the place the file left.
    while (file.ahead_count != 0) : (file.ahead_count -= 1) {
        file.ahead[file.ahead_start].clear();
        file.ahead_start = (file.ahead_start + 1) % file.ahead.len;
    }
    const sound = file.sound orelse return;
    file.sound_decoder.?.flush();
    // What the resampler held back is sound of the place the file left.
    const kept = file.resampler;
    file.resampler.deinit();
    file.resampler = .init(.{ .sample_rate = kept.sample_rate, .channel_count = kept.channel_count });
    file.sound_start = null;
    file.sound_moments = 0;
    // And so is what the stretch held back. The next sound starts one
    // anew.
    file.discardStretch();
    file.waiting.clearRetainingCapacity();
    file.waiting_start = 0;
    file.is_sound_ended = false;
    file.sound_from = place;
    sound.reset(file.io, place);
}

/// Stretches the sound that goes to the player's `Sound` from here on to
/// play at `rate` seconds of the file in each second, a rate that
/// `Sound.isPlayable` allows, or writes it as it is at a rate of 1. The
/// decoding task calls this.
///
/// The sound that went there stretched keeps its rate: what the stretch
/// held back of it goes there now, as the last of that rate, and that is
/// `sound_ahead` of playing and what the filter held. Of sound that went
/// there as it is, at the file's own rate, the file takes back all but
/// `sound_ahead`, and stretches it with what it decodes next: a file may
/// keep its sound a second ahead of its pictures, and a rate set would be
/// heard that much later.
pub fn setRate(file: *File, gpa: Allocator, rate: f32) Allocator.Error!void {
    if (rate == file.rate) return;
    file.endStretch();
    const sound = file.sound orelse {
        file.rate = rate;
        return;
    };
    if (file.rate == 1) {
        if (try sound.takeBack(gpa, file.io, sound_ahead, &file.waiting)) |place| {
            file.waiting_origin = place;
            file.waiting_gone = 0;
            file.is_sound_ended = false;
        }
    }
    file.rate = rate;
    if (rate == 1 and file.waiting_start < file.waiting.items.len) {
        sound.write(file.io, file.waitingPlace(sound), file.waiting.items[file.waiting_start..]);
        file.waiting.clearRetainingCapacity();
        file.waiting_start = 0;
    }
    file.endSound(sound);
}

/// Ends the stretch, if there is one: writes what it held back to the
/// player's sound, and frees it. A fault leaves a gap in the sound.
fn endStretch(file: *File) void {
    const sound = file.sound orelse return;
    if (file.stretch == null) return;
    const finished = if (file.stretch.?.finish()) file.pour(sound) else |err| err;
    finished catch |err| file.reportSoundFault(err);
    file.discardStretch();
}

/// Frees the stretch, if there is one, with the sound it held back.
fn discardStretch(file: *File) void {
    if (file.stretch) |*stretch| stretch.deinit();
    file.stretch = null;
}

/// Writes what the stretch has ready to `sound`, each read at the place
/// the stretch counts for it.
fn pour(file: *File, sound: *Sound) ffmpeg.Error!void {
    const stretch = &file.stretch.?;
    while (true) {
        const place = stretch.place();
        const moments = try stretch.read(file.stretched);
        if (moments == 0) return;
        sound.writeStretched(file.io, place, stretch.rate, file.stretched[0 .. moments * sound.format.channel_count]);
    }
}

/// The place in the file of the first sound that waits.
fn waitingPlace(file: *const File, sound: *const Sound) Io.Duration {
    return .fromNanoseconds(file.waiting_origin.nanoseconds + Sound.spanOf(file.waiting_gone, 1, sound.format.sample_rate).nanoseconds);
}

/// Stretches the sound that waits and writes it to `sound`, until `sound`
/// holds `sound_ahead` of playing and no more waits than `waiting_limit`.
fn feed(file: *File, gpa: Allocator, sound: *Sound) NextError!void {
    const channels: usize = sound.format.channel_count;
    const limit = Sound.momentsIn(waiting_limit, 1, sound.format.sample_rate, true) * channels;
    while (file.waiting_start < file.waiting.items.len) {
        const left = file.waiting.items.len - file.waiting_start;
        if (left <= limit and sound.waiting(file.io).nanoseconds >= sound_ahead.nanoseconds) return;
        const samples = file.waiting.items[file.waiting_start..][0..@min(left, feed_len * channels)];
        if (file.stretch == null) {
            if (file.stretched.len == 0) file.stretched = try gpa.alloc(f32, stretched_len * channels);
            file.stretch = try .init(.{ .format = sound.format, .rate = file.rate, .origin = file.waitingPlace(sound) });
        }
        // Counted first: sound that a stretch fails on leaves a gap, and
        // the sound after it starts a stretch at its own place.
        file.waiting_start += samples.len;
        file.waiting_gone += samples.len / channels;
        try file.stretch.?.write(samples);
        try file.pour(sound);
    }
    file.waiting.clearRetainingCapacity();
    file.waiting_start = 0;
    file.endSound(sound);
}

/// Tells `sound` that the file has no more, once that is so: the file has
/// no packet left and no sound waits.
fn endSound(file: *File, sound: *Sound) void {
    if (!file.has_read_all or file.is_sound_ended or file.waiting_start < file.waiting.items.len) return;
    file.endStretch();
    sound.finish(file.io);
    file.is_sound_ended = true;
}

/// Brings the player's `Sound` to `sound_ahead` of playing while the
/// sound is stretched, from what waits and then from the file, and
/// returns whether the file has sound left that the `Sound` has not had.
/// `next` does this for each picture. The decoding task calls it while it
/// waits for room for a picture, each `Player.top_up_period`, so that an
/// output does not run dry between two pictures or after the last. A
/// fault in the sound leaves a gap in it.
pub fn topUp(file: *File, gpa: Allocator) NextError!bool {
    const sound = file.sound orelse return false;
    if (file.rate == 1) return false;
    file.feed(gpa, sound) catch |err| try file.failStretch(err);
    try file.readAhead(gpa, sound);
    return !file.is_sound_ended;
}

/// Reports a fault in the sound, unless it is one of memory, and frees
/// the stretch, which after a fault is in no state to go on. The next
/// sound starts one anew, at its own place.
fn failStretch(file: *File, err: NextError) Allocator.Error!void {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    file.reportSoundFault(err);
    file.discardStretch();
}

fn reportSoundFault(file: *File, err: anyerror) void {
    if (file.has_sound_fault) return;
    file.has_sound_fault = true;
    log.warn("a video's sound has a gap: {t}", .{err});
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
        if (file.ahead_count != 0) {
            // A packet that was read past for the sound after it.
            const waiting = &file.ahead[file.ahead_start];
            file.ahead_start = (file.ahead_start + 1) % file.ahead.len;
            file.ahead_count -= 1;
            defer waiting.clear();
            try decoder.send(waiting);
            continue;
        }
        if (file.has_read_all) {
            try decoder.sendEnd();
            file.is_ended = true;
            continue;
        }
        if (!try file.demuxer.readPacket(packet)) {
            try file.endPackets(gpa);
            continue;
        }
        defer packet.clear();
        if (packet.streamIndex() == file.stream) {
            try decoder.send(packet);
        } else if (file.sound != null and packet.streamIndex() == file.sound_stream) {
            try file.decodeSound(gpa, packet);
        }
    }
    _ = try file.topUp(gpa);
    if (!file.has_reported) {
        file.has_reported = true;
        // The thread is the decoding task's, for a probe that reads what
        // the task costs.
        log.info("{s} decodes on {s}: {d}x{d} {t}, on thread {d}", .{ decoder.name(), if (frame.isHardware()) "the GPU" else "the processor", frame.width(), frame.height(), frame.pixelFormat(), std.Thread.getCurrentId() });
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

/// Says that the file has no packet left: decodes what the sound's
/// decoder held back, and says that the sound has ended once none waits.
/// The pictures' decoder is told once it has had the packets read ahead.
fn endPackets(file: *File, gpa: Allocator) Allocator.Error!void {
    const sound = file.sound orelse {
        file.has_read_all = true;
        return;
    };
    try file.decodeSound(gpa, null);
    file.has_read_all = true;
    file.endSound(sound);
}

/// Reads on in the file while `sound` holds less than `sound_ahead` of
/// playing and no sound waits, until `ahead` is full. Sound it comes to
/// is decoded, and packets of pictures wait in `ahead`.
fn readAhead(file: *File, gpa: Allocator, sound: *Sound) NextError!void {
    while (!file.has_read_all and file.waiting.items.len == 0 and sound.waiting(file.io).nanoseconds < sound_ahead.nanoseconds) {
        if (file.ahead.len == 0) {
            const packets = try gpa.alloc(ffmpeg.Packet, ahead_len);
            errdefer gpa.free(packets);
            var made: usize = 0;
            errdefer for (packets[0..made]) |*packet| packet.deinit();
            while (made < packets.len) : (made += 1) packets[made] = try .init();
            file.ahead = packets;
        }
        if (file.ahead_count == file.ahead.len) return;
        const packet = &file.ahead[(file.ahead_start + file.ahead_count) % file.ahead.len];
        if (!try file.demuxer.readPacket(packet)) return file.endPackets(gpa);
        if (packet.streamIndex() == file.stream) {
            file.ahead_count += 1;
            continue;
        }
        defer packet.clear();
        if (packet.streamIndex() == file.sound_stream) try file.decodeSound(gpa, packet);
    }
}

/// Decodes `packet` of the sound's stream, or what the decoder holds back
/// at the end of the file when `packet` is null, and writes it to the
/// player's sound in the format its output takes, stretched at another
/// rate than the file's own. A fault in the sound leaves a gap in it and
/// the pictures go on.
fn decodeSound(file: *File, gpa: Allocator, packet: ?*const ffmpeg.Packet) Allocator.Error!void {
    file.writeSound(gpa, packet) catch |err| try file.failStretch(err);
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
        try file.putSound(gpa, sound, frame.time, moments);
    }
    if (packet != null or file.converted.len == 0) return;
    while (true) {
        const moments = try file.resampler.drain(file.converted);
        if (moments == 0) return;
        try file.putSound(gpa, sound, null, moments);
    }
}

/// Writes the first `moments` of `converted` to `sound` at the file's own
/// rate. At another they wait for the stretch, which gets as much of them
/// now as `sound` has room for.
fn putSound(file: *File, gpa: Allocator, sound: *Sound, time: ?Io.Duration, moments: usize) NextError!void {
    const channels = sound.format.channel_count;
    if (file.sound_start == null) file.sound_start = time orelse .zero;
    var place: Io.Duration = .fromNanoseconds(file.sound_start.?.nanoseconds + sound.durationOf(file.sound_moments).nanoseconds);
    file.sound_moments += moments;
    var samples = file.converted[0 .. moments * channels];
    if (file.rate == 1) return sound.write(file.io, place, samples);
    if (place.nanoseconds < file.sound_from.nanoseconds) {
        // Rounded up, as `Sound.write` leaves out what is before the
        // place sought.
        const early = Sound.momentsIn(.fromNanoseconds(file.sound_from.nanoseconds - place.nanoseconds), 1, sound.format.sample_rate, true);
        if (early >= moments) return;
        samples = samples[early * channels ..];
        place = .fromNanoseconds(place.nanoseconds + sound.durationOf(early).nanoseconds);
    }
    if (file.waiting.items.len == 0) {
        file.waiting_origin = place;
        file.waiting_gone = 0;
    }
    try file.waiting.appendSlice(gpa, samples);
    try file.feed(gpa, sound);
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
