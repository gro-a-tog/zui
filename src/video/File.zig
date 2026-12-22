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
//! A file may have no pictures. One with only sound decodes its sound by
//! `topUp` alone, and `next` has no picture for it. One whose sound has a
//! cover, a single picture attached to it, gives the cover once, at the
//! place it plays from, and then goes on as a file with only sound. The
//! times of every stream count from the start of the file, so sound that
//! starts half a second after the pictures is heard half a second after
//! them.
//!
//! The file is read through `std.Io`, by an `Io.File.Reader` that FFmpeg
//! reads and seeks through, so the reads are the decoding task's and take
//! part in its cancelation. A video that a program holds in memory, such
//! as one it decrypted, is read by `openBytes` through a fixed
//! `Io.Reader` of its bytes, which seeks by moving its `seek`, and so
//! plays as a file does with nothing written anywhere.
//!
//! Its shape follows std/Io/File/Reader.zig: a struct that owns what it
//! opened, made by a function that names where the bytes come from, and
//! closed by `deinit`. `close` comes first when a renderer may still draw
//! a picture the GPU decoded: it ends every read and decode, and `deinit`
//! frees what is left once no renderer draws one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const builtin = @import("builtin");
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
/// The reader of the bytes that `openBytes` was given, which FFmpeg reads
/// and seeks through.
bytes: ?*Io.Reader = null,
options: Options,
/// The stream that holds the pictures, or null for a file with only
/// sound.
stream: ?usize,
/// Whether the pictures' stream is one picture attached to the sound, as
/// the cover of a song is.
is_cover: bool,
codec: ffmpeg.Codec,
video: ?ffmpeg.Demuxer.Stream.Video,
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
/// Colors are turned with each texel's own color differences, spread by
/// the filter, and each sum rounded, so that a picture has the colors
/// mpv gives it at every edge.
scaler: ffmpeg.Scaler = .init(.{ .is_accurate = true }),
/// Whether the decoder was opened for a renderer with a device to share.
is_shared: bool = false,
/// Whether the GPU had no memory for a picture of the file, which then
/// decodes in software to its end.
is_gpu_refused: bool = false,
/// Whether the pictures' decoder waits for a key packet to start at.
awaits_key: bool = false,
/// Whether the file has no packet left and the decoder was told.
is_ended: bool = false,
/// Whether `close` closed what reads and decodes, which `deinit` then
/// leaves.
is_closed: bool = false,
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
/// Whether `next` gave the cover since the file last moved.
has_cover: bool = false,
/// Whether the decoder gave a picture since it was opened.
has_picture: bool = false,
/// How many packets and pictures the decoder refused as damaged since
/// it was opened, which were left out.
faults: u32 = 0,
/// The time of the picture `next` gave last since the file last moved,
/// for a picture whose file gives it no time.
last_time: ?Io.Duration = null,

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
/// stretched, so that a stretch starts at the place, and a cover shows
/// from it.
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
    /// The threads the decoder of the pictures may start. Null gives a
    /// decoder on the GPU `gpu_thread_count`, and leaves the number of a
    /// decoder in software to FFmpeg, which starts one for each core, up
    /// to 16.
    thread_count: ?u32 = null,
    /// The format an output of sound takes. Null decodes no sound. With a
    /// format, a file that has sound gives the player a `Sound`, which
    /// the player plays, and the player's clock follows what the output
    /// says it played.
    sound: ?Sound.Format = null,
    /// The sound track that plays, as `track` counts them from zero. Null
    /// takes the one FFmpeg calls the best, which is the file's default
    /// where it names one. A number the file has no track for plays no
    /// sound, as mpv does with `--aid`.
    track: ?usize = null,
    /// What the system's mixer shows the sound as. A file opened by its
    /// path is titled with its name unless this says a title. The strings
    /// are copied.
    label: Sound.Label = .{},
    /// How many of the next pictures a decoder on the GPU fails to give,
    /// as FFmpeg does when the GPU has no memory for one. Only a test has
    /// it.
    decode_failures: if (builtin.is_test) ?*std.atomic.Value(u32) else void = if (builtin.is_test) null else {},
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
    /// Whether a sample is two bytes, with the picture in their top bits,
    /// and not one.
    is_deep: bool = false,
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

/// How much sound a file keeps in the player's `Sound` at its own rate
/// when it has no pictures to decode its sound by: half of what a `Sound`
/// holds, so that none is dropped and an output has what it asks for
/// through a late turn of the decoding task.
pub const sound_lead: Io.Duration = .fromSeconds(1);

/// How many packets and pictures the decoder may refuse as damaged
/// before it has given one picture. A file that passes this has
/// no picture to play, and fails.
const fault_limit = 256;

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
/// from its start and cannot seek. `openBytes` seeks.
pub fn openReader(gpa: Allocator, io: Io, reader: *Io.Reader, options: Options) OpenError!File {
    return open(gpa, io, .{ .reader = reader }, options);
}

/// Opens the video whose bytes are `bytes`, which must stay until `close`
/// or `deinit` returns, and reads what its start says of it. It seeks as a
/// file on disk does, and reads nothing but `bytes`.
pub fn openBytes(gpa: Allocator, io: Io, bytes: []const u8, options: Options) OpenError!File {
    const reader = try gpa.create(Io.Reader);
    errdefer gpa.destroy(reader);
    reader.* = .fixed(bytes);
    var file = try open(gpa, io, .{ .reader = reader, .seek = .{ .size = bytes.len, .seekToFn = seekBytes } }, options);
    file.bytes = reader;
    return file;
}

/// Moves the reader of `openBytes` to `offset` bytes from the start. Past
/// the end it reads nothing, as `Io.File.Reader.seekTo` leaves a file.
fn seekBytes(reader: *Io.Reader, offset: u64) ffmpeg.Source.SeekError!void {
    reader.seek = @intCast(@min(offset, reader.end));
}

fn open(gpa: Allocator, io: Io, source: ffmpeg.Source, options: Options) OpenError!File {
    var demuxer = try ffmpeg.Demuxer.openReader(gpa, source, .{});
    errdefer demuxer.deinit();
    const index = demuxer.bestStream(.video);
    const stream: ?ffmpeg.Demuxer.Stream = if (index) |found| demuxer.stream(found) else null;
    const sound_stream = soundStream(&demuxer, options.track);
    // A file with only sound plays when its sound does.
    if (index == null and (sound_stream == null or options.sound == null)) return error.NoVideo;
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
        .is_cover = if (stream) |found| found.is_attached_picture else false,
        .codec = if (stream) |found| found.codec else .none,
        .video = if (stream) |found| found.media.video else null,
        .length = demuxer.duration() orelse if (stream) |found| found.duration else null,
        .has_sound = sound_stream != null,
        .can_seek = source.seek != null,
        .sound = sound,
        .sound_stream = sound_stream orelse 0,
        .resampler = if (sound) |made| .init(.{ .sample_rate = made.format.sample_rate, .channel_count = made.format.channel_count }) else .init(.{ .sample_rate = 0 }),
    };
}

/// Closes what reads the file or the bytes and what decodes them: the
/// demuxer with its reader, the decoders, whose threads FFmpeg joins, and
/// the sound. Nothing reads the file or the bytes once this returns, and
/// the bytes given to `openBytes` may be freed. Only the device stays, for
/// a picture that the GPU decoded and a renderer still draws, whose frame
/// keeps its image: `deinit` frees it. The decoding task must have
/// returned.
///
/// The split follows std/Io/net.zig, where `Stream.shutdown` ends what
/// flows through a stream that `close` frees later.
pub fn close(file: *File, gpa: Allocator) void {
    if (file.is_closed) return;
    file.is_closed = true;
    if (file.frame) |*frame| frame.deinit();
    if (file.downloaded) |*frame| frame.deinit();
    if (file.packet) |*packet| packet.deinit();
    file.scaler.deinit();
    if (file.decoder) |*decoder| decoder.deinit();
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
    if (file.bytes) |reader| gpa.destroy(reader);
}

/// Closes the file, if `close` has not, and frees the device that FFmpeg
/// decoded on. No renderer may draw a picture of the file any more.
pub fn deinit(file: *File, gpa: Allocator) void {
    file.close(gpa);
    if (file.device) |*device| device.deinit();
    file.* = undefined;
}

/// The stream of sound track `track` of `demuxer`, or of the best one
/// when `track` is null.
fn soundStream(demuxer: *const ffmpeg.Demuxer, wanted: ?usize) ?usize {
    var seen: usize = 0;
    for (0..demuxer.streamCount()) |index| {
        if (demuxer.stream(index).media != .audio) continue;
        if (seen == (wanted orelse break)) return index;
        seen += 1;
    }
    return if (wanted == null) demuxer.bestStream(.audio) else null;
}

/// How many sound tracks the file has.
pub fn trackCount(file: *const File) usize {
    var count: usize = 0;
    for (0..file.demuxer.streamCount()) |index| {
        if (file.demuxer.stream(index).media == .audio) count += 1;
    }
    return count;
}

/// Sound track `index` of the file, counted from zero in the order the
/// file has them. Asserts that `index` is under `trackCount`. The strings
/// are the file's, and live as long as it.
pub fn track(file: *const File, index: usize) Player.Track {
    const stream = file.demuxer.stream(soundStream(&file.demuxer, index).?);
    const sound = stream.media.audio;
    return .{
        .language = stream.language,
        .title = stream.title,
        .codec = stream.codec.name(),
        .channel_count = sound.channel_layout.count,
        .sample_rate = sound.sample_rate,
        .is_default = stream.is_default,
    };
}

/// The sound track that plays, as `track` counts them, or null when none
/// does.
pub fn chosenTrack(file: *const File) ?usize {
    if (!file.has_sound) return null;
    var seen: usize = 0;
    for (0..file.demuxer.streamCount()) |index| {
        if (file.demuxer.stream(index).media != .audio) continue;
        if (index == file.sound_stream) return seen;
        seen += 1;
    }
    return null;
}

pub fn info(file: *const File) Player.Info {
    const video = file.video orelse return .{ .width = 0, .height = 0, .duration = file.length, .has_sound = file.has_sound };
    const rate = if (file.is_cover) null else video.frame_rate;
    // A shape that is no ratio of two counts is a square one.
    const shape: [2]u32 = if (video.sample_aspect_ratio) |ratio|
        if (ratio.numerator > 0 and ratio.denominator > 0) shape: {
            const across: u32 = @intCast(ratio.numerator);
            const down: u32 = @intCast(ratio.denominator);
            const shared = std.math.gcd(across, down);
            break :shape .{ across / shared, down / shared };
        } else .{ 1, 1 }
    else
        .{ 1, 1 };
    return .{
        .width = video.width,
        .height = video.height,
        .pixel_width = shape[0],
        .pixel_height = shape[1],
        .turns = @intCast((video.rotation / 90) % 4),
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
    const shares = file.stream != null and !file.is_cover and target.gpu != null and file.options.decodes_on_gpu and ffmpeg.vulkan.enabled and !file.is_gpu_refused;
    if (file.packet != null and shares == file.is_shared) return;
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
    // Every stream counts its times from the start of the file, so that
    // the pictures and the sound share the player's clock.
    const device: ?*const ffmpeg.vulkan.Device = if (shares) if (file.device) |*device| device else null else null;
    if (file.stream) |stream| file.decoder = try .init(&file.demuxer, stream, .{
        .thread_count = file.threadCount(device),
        .vulkan = device,
        .origin = .file,
    });
    file.is_shared = shares;
    if (file.packet == null) file.packet = try .init();
    if (file.frame == null) file.frame = try .init();
    if (file.sound != null and file.sound_decoder == null) {
        // Sound decodes in a fraction of the time it plays for, so one
        // thread is enough.
        file.sound_decoder = try .init(&file.demuxer, file.sound_stream, .{ .thread_count = 1, .origin = .file });
        file.sound_frame = try .init();
    }
    file.is_ended = false;
    file.has_reported = false;
    file.has_picture = false;
    file.faults = 0;
}

/// The threads that the decoder of the pictures starts when the GPU decodes
/// them and `Options.thread_count` is null. FFmpeg's threads then parse
/// the slices' headers and record the GPU's work, while the GPU decodes
/// the pictures, and each thread keeps a copy of the decoder's state and
/// an arena of glibc's that stays when the thread ends: about 2 MiB a
/// thread for H.264 of 1280 by 720, which FFmpeg would start 16 of
/// (`.audit/probes/video-memory/`).
pub const gpu_thread_count = 1;

/// How many threads the decoder of the pictures starts, for a decoder on
/// `device` or in software: the number the options give, or one for a
/// picture the GPU decodes, or null, which leaves it to FFmpeg. A cover
/// has one, since a decoder with a thread for each picture gives the
/// first once it has had some more, and a cover is the only one.
fn threadCount(file: *const File, device: ?*const ffmpeg.vulkan.Device) ?u32 {
    if (file.is_cover) return 1;
    if (file.options.thread_count) |count| return count;
    const on = device orelse return null;
    const video = file.video orelse return null;
    return if (decodesOnGpu(on, file.codec, video.pixel_format)) gpu_thread_count else null;
}

/// Whether the GPU of `device` decodes pictures of `codec` that the file
/// stores as `format`: the device decodes the codec, and the decoders of
/// Vulkan take the format, which is 4:2:0 of 8 bits, or of 10 for any
/// codec but H.264. A picture of another format, such as H.264 of 10
/// bits, comes out of FFmpeg's decoder in software, which needs its
/// threads.
fn decodesOnGpu(device: *const ffmpeg.vulkan.Device, codec: ffmpeg.Codec, format: ffmpeg.PixelFormat) bool {
    if (!device.canDecode(codec) or format.isRgb()) return false;
    const shift = format.chromaShift();
    if (shift[0] != 1 or shift[1] != 1) return false;
    return switch (format.depth()) {
        8 => true,
        10 => codec != .h264,
        else => false,
    };
}

/// Moves to the last key frame at or before `place`, so that the pictures
/// `next` returns start there. A file that cannot seek stays where it is.
pub fn seek(file: *File, place: Io.Duration) ffmpeg.Error!void {
    if (!file.can_seek) return;
    try file.demuxer.seek(place, .{});
    if (file.decoder) |*decoder| decoder.flush();
    file.is_ended = false;
    file.has_read_all = false;
    file.has_cover = false;
    file.last_time = null;
    file.sound_from = place;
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

/// Whether `topUp` brings the sound up: while the sound is stretched, and
/// while the file has no picture left to decode its sound by, which is a
/// file with only sound and one that has shown its cover.
pub fn topsUp(file: *const File) bool {
    if (file.sound == null) return false;
    return file.rate != 1 or file.leadsWithSound();
}

fn leadsWithSound(file: *const File) bool {
    return file.stream == null or (file.is_cover and file.has_cover);
}

/// Brings the player's `Sound` to `sound_ahead` of playing while the
/// sound is stretched, from what waits and then from the file, and to
/// `sound_lead` at the file's own rate when the file has no picture left
/// to decode its sound by. Returns whether the file has sound left that
/// the `Sound` has not had. `next` does this for each picture. The
/// decoding task calls it while it waits for room for a picture, each
/// `Player.top_up_period`, so that an output does not run dry between two
/// pictures or after the last. A fault in the sound leaves a gap in it.
pub fn topUp(file: *File, gpa: Allocator) NextError!bool {
    const sound = file.sound orelse return false;
    if (!file.topsUp()) return false;
    if (file.rate != 1) file.feed(gpa, sound) catch |err| try file.failStretch(err);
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
/// from `target`, and returns whether the file had one. A file with only
/// sound has none, and one with a cover has the cover once each time it
/// moves.
///
/// A packet or a picture that the decoder refuses as damaged is left out,
/// and the file plays on from the next one it decodes, as mpv plays it. A
/// file that gives no picture before `fault_limit` of them, or before its
/// end, fails with `error.InvalidData`.
pub fn next(file: *File, gpa: Allocator, picture: *Player.Picture, target: Player.Target) NextError!bool {
    if (file.leadsWithSound()) {
        _ = try file.topUp(gpa);
        return false;
    }
    const decoder = &file.decoder.?;
    const frame = &file.frame.?;
    const packet = &file.packet.?;
    while (!(file.receive(frame) catch |err| damaged: {
        try file.leaveOut(err);
        break :damaged false;
    })) {
        if (file.is_ended) {
            if (!file.has_picture and file.faults != 0) return error.InvalidData;
            return false;
        }
        if (file.ahead_count != 0) {
            // A packet that was read past for the sound after it.
            const waiting = &file.ahead[file.ahead_start];
            file.ahead_start = (file.ahead_start + 1) % file.ahead.len;
            file.ahead_count -= 1;
            defer waiting.clear();
            try file.send(waiting);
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
        if (packet.streamIndex() == file.stream.?) {
            try file.send(packet);
        } else if (file.sound != null and packet.streamIndex() == file.sound_stream) {
            try file.decodeSound(gpa, packet);
            // A file whose cover does not come back when it moves plays
            // on without one, and does not read to its end for it.
            if (file.is_cover and file.sound.?.waiting(file.io).nanoseconds >= sound_lead.nanoseconds) {
                file.has_cover = true;
                return false;
            }
        }
    }
    file.has_picture = true;
    if (file.is_cover) file.has_cover = true;
    _ = try file.topUp(gpa);
    const layout = layoutOf(frame);
    if (!file.has_reported) {
        file.has_reported = true;
        // The thread is the decoding task's, for a probe that reads what
        // the task costs.
        log.info("{s} decodes on {s}: {d}x{d} {t}, on thread {d}", .{ decoder.name(), if (frame.isHardware()) "the GPU" else "the processor", frame.width(), frame.height(), layout, std.Thread.getCurrentId() });
    }
    // A cover shows from the place the file plays from. A picture whose
    // file gives it no time follows the one before it.
    picture.time = if (file.is_cover)
        file.sound_from
    else
        frame.time orelse if (file.last_time) |last| .fromNanoseconds(last.nanoseconds + file.info().frame_duration.nanoseconds) else file.sound_from;
    file.last_time = picture.time;
    picture.width = frame.width();
    picture.height = frame.height();
    picture.held.image = null;
    if (target.gpu != null) if (imageOf(frame, target.is_deep)) |image| {
        // The slot takes the decoder's frame, and the decoder the frame
        // the slot held, which its next `receive` empties.
        if (picture.held.frame == null) picture.held.frame = try .init();
        picture.color = colorOf(frame, layout, if (image.is_deep) layout.depth() else 8);
        picture.chroma_shift = .{ 1, 1 };
        picture.siting = sitingOf(frame, picture.color.is_full_range);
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
    // A file of red, green and blue has no luma to put in planes, and
    // goes to every renderer as it is.
    if (target.format == .planes and !layout.isRgb()) {
        // Planes as deep as the file's, when the renderer draws them: its
        // samples are then only moved, and none is rounded to 8 bits.
        const format: ffmpeg.Scaler.Format = .planes(if (target.is_deep) layout.depth() else @min(layout.depth(), 8), layout.chromaShift());
        picture.format = .planes;
        picture.color = colorOf(frame, layout, format.depth());
        picture.chroma_shift = format.chromaShift();
        picture.siting = sitingOf(frame, picture.color.is_full_range);
        const bytes = try picture.reserve(gpa, format.len(picture.width, picture.height));
        try file.scaler.convert(from, .tight(format, bytes, picture.width, picture.height));
        return true;
    }
    picture.format = .rgba;
    picture.color = colorOf(frame, layout, 8);
    const bytes = try picture.reserve(gpa, ffmpeg.Scaler.Format.rgba.len(picture.width, picture.height));
    // The colors are turned from the file's samples at their own depth,
    // by the matrix and the range the player would turn them by.
    try file.scaler.convertAs(from, .{
        .color_space = switch (picture.color.space) {
            .bt601 => .smpte170m,
            .bt709 => .bt709,
            .bt2020 => .bt2020_ncl,
        },
        .is_full_range = picture.color.is_full_range,
        .chroma_location = switch (sitingOf(frame, picture.color.is_full_range)) {
            .left => .left,
            .center => .center,
            .top_left => .top_left,
        },
    }, .tight(.rgba, bytes, picture.width, picture.height));
    return true;
}

/// The decoder's next picture, or the failure that
/// `Options.decode_failures` injects into a decoder on the GPU.
fn receive(file: *File, frame: *ffmpeg.Frame) ffmpeg.Error!bool {
    if (builtin.is_test and file.is_shared) if (file.options.decode_failures) |count| {
        var left = count.load(.monotonic);
        while (left != 0) left = count.cmpxchgWeak(left, left - 1, .acquire, .monotonic) orelse return error.OutOfMemory;
    };
    return file.decoder.?.receive(frame);
}

/// Sends `packet` of the pictures' stream to the decoder, unless it waits
/// for a key packet and this is none.
fn send(file: *File, packet: *const ffmpeg.Packet) NextError!void {
    if (file.awaits_key) {
        if (!packet.isKey()) return;
        file.awaits_key = false;
    }
    file.decoder.?.send(packet) catch |err| try file.leaveOut(err);
}

/// Counts a packet or a picture that the decoder refused with `err` as
/// damaged, for `next` to go on with the next. A decoder on the GPU that
/// ran out of memory, or whose driver failed, is opened again in software.
/// Any other error, and damage past `fault_limit` before the first
/// picture, is returned.
fn leaveOut(file: *File, err: NextError) NextError!void {
    if (file.is_shared and (err == error.OutOfMemory or err == error.External)) return file.decodeInSoftware(err);
    if (err != error.InvalidData) return err;
    file.faults += 1;
    if (!file.has_picture and file.faults >= fault_limit) return err;
    if (file.faults == 1) log.warn("a video leaves out what its decoder cannot read: {t}", .{err});
}

/// Opens the pictures' decoder again in software after the decoder on the
/// GPU failed with `err`, and leaves out the packets before the next key
/// packet, where the new decoder can start. The sound plays on.
fn decodeInSoftware(file: *File, err: NextError) NextError!void {
    log.warn("a video's decoder on the GPU failed, and the video decodes in software from its next key frame: {t}", .{err});
    file.decoder.?.deinit();
    file.decoder = null;
    file.is_gpu_refused = true;
    file.is_shared = false;
    file.decoder = try .init(&file.demuxer, file.stream.?, .{ .thread_count = file.threadCount(null), .origin = .file });
    file.awaits_key = true;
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
    const lead = if (file.rate == 1) sound_lead else sound_ahead;
    while (!file.has_read_all and file.waiting.items.len == 0 and sound.waiting(file.io).nanoseconds < lead.nanoseconds) {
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
            // A cover that was shown is not decoded again.
            if (file.is_cover) {
                packet.clear();
                continue;
            }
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
/// renderer can sample: luma and color differences as two planes of one
/// image, of eight bits a sample, or of sixteen with the picture in their
/// top bits for a renderer that draws those.
fn imageOf(frame: *const ffmpeg.Frame, is_deep: bool) ?Image {
    const picture = frame.vulkan() orelse return null;
    const deep = switch (picture.software_format) {
        .nv12 => false,
        .p010le, .p012le, .p016le => if (is_deep) true else return null,
        else => return null,
    };
    if (picture.image_count != 1 or picture.layer_count != 1) return null;
    if ((picture.usage & usage_sampled) == 0 or (picture.create_flags & create_mutable_format) == 0) return null;
    return .{ .picture = picture, .is_deep = deep, .width = picture.image_width, .height = picture.image_height };
}

/// How `frame` stores its samples: the format of the image for a picture
/// on the GPU, and the frame's own otherwise.
fn layoutOf(frame: *const ffmpeg.Frame) ffmpeg.PixelFormat {
    return if (frame.vulkan()) |picture| picture.software_format else frame.pixelFormat();
}

/// How the luma and the color differences of `frame`, stored as `layout`
/// and given to the renderer in samples of `depth` bits, turn into
/// colors.
///
/// A frame that names no matrix, or one this player has no numbers for,
/// takes the one of its size as mpv does: BT.709 from 1280 texels across
/// or over 576 rows, and BT.601 under. A frame that names no range has
/// the narrow one, but for the formats of JPEG.
fn colorOf(frame: *const ffmpeg.Frame, layout: ffmpeg.PixelFormat, depth: u8) Player.Color {
    const space: Player.Color.Space = switch (frame.colorSpace()) {
        .bt709 => .bt709,
        .bt470bg, .smpte170m => .bt601,
        .bt2020_ncl, .bt2020_cl => .bt2020,
        else => if (frame.width() >= 1280 or frame.height() > 576) .bt709 else .bt601,
    };
    const is_full_range = switch (frame.colorRange()) {
        .full => true,
        .limited => false,
        else => switch (layout) {
            .yuvj420p, .yuvj422p, .yuvj444p => true,
            else => false,
        },
    };
    return .{ .space = space, .is_full_range = is_full_range, .depth = depth };
}

/// Where the color differences of `frame` lie among its luma. A frame
/// that does not say has them as its range tells, as mpv reads it: in the
/// middle of their texels in the full range, which JPEG has, and level
/// with the left one in the narrow.
fn sitingOf(frame: *const ffmpeg.Frame, is_full_range: bool) Player.Picture.Siting {
    return switch (frame.chromaLocation()) {
        .left, .bottom_left => .left,
        .center, .top, .bottom => .center,
        .top_left => .top_left,
        else => if (is_full_range) .center else .left,
    };
}
