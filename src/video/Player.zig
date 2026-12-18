//! One video that plays: its source, the pictures decoded ahead of the
//! clock, the picture it shows, and where it is in its file.
//!
//! A task that `std.Io` runs apart from the window's loop takes pictures
//! from the source into a short queue, each with its time in the file, and
//! sleeps while the queue is full. The window's loop never decodes: at a
//! frame it takes from the queue the pictures whose time has come on the
//! player's clock, shows the last of them and drops the others. So a
//! player that is paused, or that shows nowhere, fills its queue once and
//! then decodes nothing and wakes nothing.
//!
//! The app holds the player and commands it from the window's thread:
//! `play`, `pause`, `seek`, `setRate`, `setLooping`. A command takes effect
//! at the window's next frame, on the window's clock, which is why none
//! takes a time. A body shows the player with `Ui.video`, and nothing of a
//! playing video runs a body: `Table.step` moves it. The one thing a view
//! hears is the end, which runs its body once, with `Ui.wasWoken` true.
//!
//! A picture lives in a slot of the player. A slot's bytes are allocated
//! the first time it holds a picture and kept, so that a video that plays
//! allocates nothing here once each slot was used. A picture decoded on
//! the GPU has no bytes: its slot holds the decoder's frame, whose images
//! the renderer draws.
//!
//! A file opened with `File.Options.sound` has its sound decoded into the
//! player's `Sound`, and the player plays it: the first time the sound
//! flows it makes an output, PipeWire's in a build with `-Dvideo` on
//! Linux, and tells it of each change. Sound flows while the player plays
//! at a rate at which sound plays and shows the picture of its place. The
//! output says when what it took is heard, and the player's clock follows
//! that, so the pictures follow the sound. When the flow starts, the
//! pictures wait for the output's first word of it, `hold_limit` at most.
//! With no output to be had the video plays in silence by the window's
//! clock, and `soundFailed` says why.
//!
//! At another rate than the file's the decoding task stretches the sound
//! on its way to the `Sound`, so that it keeps its pitch, from a quarter
//! of the file's rate to four times it. Sound that was decoded before the
//! rate changed plays out as it is. So while sound flows the clock runs
//! at the rate of the sound at the speaker, which each word of the output
//! names, and takes the rate the app set at the moment the sound does
//! (`.audit/probes/sound-rate/README.md`).
//!
//! The allocator must be threadsafe, since the decoding task allocates the
//! bytes of a slot, as `image.Store.load` asks for its loads.
//!
//! The queue and its locks follow std/Io.zig's `Queue`: a ring of a fixed
//! length behind an `Io.Mutex`, with an `Io.Condition` for the side that
//! waits. The task is an `Io.Future`, canceled by `destroy`, as
//! std/Io.zig's `Future.cancel` describes, before `destroy` returns, also
//! while a frame in flight holds a picture: the picture alone waits for
//! the frame. `create` and `destroy` are as
//! `std.heap.ArenaAllocator` and `std.Thread.Pool` name what allocates
//! itself.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const options = @import("video_options");
const Wake = @import("../input/Wake.zig");
const Clock = @import("Clock.zig");
const Made = @import("Made.zig");
const Sound = @import("Sound.zig");
const Table = @import("Table.zig");
const glibc = @import("ffi/glibc.zig");
const Player = @This();

const log = std.log.scoped(.video);

gpa: Allocator,
io: Io,
source: Source,
info: Info,

// What follows is the window thread's alone.

clock: Clock = .{},
/// The rate the app set. The clock runs at it, except while sound that
/// was stretched for another rate still plays.
pace: f32 = 1,
state: State = .paused,
is_looping: bool = false,
/// The window's clock at the last `sync`.
now: Io.Timestamp = .zero,
/// A place the app sought since the last `sync`.
wanted_place: ?Io.Duration = null,
/// A rate the app set since the last `sync`.
wanted_rate: ?f32 = null,
/// Whether the picture that shows is older than the last seek, so that the
/// next picture of the queue shows whatever its time.
awaits_picture: bool = true,
/// The slot of the picture that shows.
shown: ?u8 = null,
/// Where the window keeps the player, once a body showed it.
attachment: ?Attachment = null,
/// The view that hears the end.
view: ?Wake.Token = null,
/// What the renderer of the window draws pictures from, as the decoding
/// task decodes for it.
target: Target = .{},
/// What the last `begin` asked for.
asked: Target = .{},
/// The decoding task, once `begin` started it.
task: ?Io.Future(Io.Cancelable!void) = null,
/// The sound of a file opened with `File.Options.sound`, which an output
/// reads and the file owns. Null for a file with no sound, and for one
/// whose sound nothing asked for, which decodes none.
sound: ?*Sound = null,
/// What plays the sound, from the first time the sound flows.
output: ?*Output = null,
/// How the sound is, between the player and its output.
flow: Flow = .stopped,
/// When the pictures stop waiting for the output's first word of the
/// sound, while `flow` is `held`.
hold_until: Io.Timestamp = .zero,
/// A word of the output that names another rate than the clock's, whose
/// time has yet to come. The sound until then is at the clock's rate, so
/// the clock takes the word's place and rate at its time, not before.
turn: ?Sound.Heard = null,
/// When the output last said what it heard.
heard_at: Io.Timestamp = .zero,
/// Why nothing plays the sound, when no output could be made or the one
/// made was lost.
sound_failure: ?SoundError = null,
/// What the sound is multiplied by while it is not muted.
level: f32 = 1,
is_muted: bool = false,
stats: Stats = .{},

// What follows is shared with the decoding task, behind `mutex`.

mutex: Io.Mutex = .init,
/// The decoding task waits here for room in the queue, a free slot or a
/// seek.
room: Io.Condition = .init,
/// A caller of `waitQueued` waits here for a picture.
arrived: Io.Condition = .init,
slots: [slot_count]Slot = @splat(.{}),
/// The slots of the pictures decoded and not yet shown, the earliest at
/// `queue_start`.
queue: [queue_len]u8 = undefined,
queue_start: u8 = 0,
queue_count: u8 = 0,
/// Changes with each seek. A picture decoded for an earlier one is
/// dropped.
serial: u32 = 0,
/// A place the task has yet to move the source to.
sought: ?Io.Duration = null,
/// Whether the source has no picture left after the queue's.
is_drained: bool = false,
/// Whether the window found the queue empty and waits for a picture, so
/// that the task wakes it when one arrives.
is_starved: bool = false,
/// What a renderer that drew the player after another asked for, which
/// the task has yet to decode for.
retarget: ?Target = null,
/// How many holds a renderer has on its pictures, over every slot.
held: u32 = 0,
/// Whether `destroy` was called while a renderer held a picture. The task
/// and the source are closed, and the release of the last hold frees the
/// player.
is_destroyed: bool = false,
/// Why the source stopped, when it failed.
failure: ?anyerror = null,
/// How many pictures the task decoded.
decoded: u64 = 0,
/// The window's queue of wakes, which the task posts to.
wake: ?*Wake = null,
/// The rate the task has the file stretch its sound for: the rate the app
/// set where sound plays at it, and the file's own otherwise.
stretch: f32 = 1,
/// Whether an output takes the sound. The task then keeps sound ready
/// that the file stretches, also while no picture is wanted of it.
is_heard: bool = false,

/// How many pictures wait decoded at most. A queue this short holds a
/// tenth of a second of a file, which covers a frame that came late, and
/// at 1080p as NV12 it is 9 MB.
pub const queue_len = 3;

/// The slots: the queue, the picture that shows, the one being decoded,
/// and those of a GPU decoder that frames in flight still draw.
pub const slot_count = queue_len + 2 + 3;

/// How far behind its clock a player may be and still catch up by dropping
/// pictures. Past this, the window took no frame for a while or the
/// decoder cannot keep up, and the player goes on from the picture it has.
pub const lag_limit: Io.Duration = .fromMilliseconds(250);

/// How long the pictures wait, when sound starts to flow, for the output
/// to say when it is heard. A stream of PipeWire's starts within a few
/// hundredths of a second, and one that takes longer is not waited for:
/// the pictures go on by the window's clock, and step to the sound once
/// the output speaks.
pub const hold_limit: Io.Duration = .fromMilliseconds(200);

/// How long the decoding task waits at most before it has a file bring
/// its sound up to `File.sound_ahead` again, while the file stretches its
/// sound, an output takes it, and the task waits for room for a picture.
pub const top_up_period: Io.Duration = .fromMilliseconds(50);

/// Whether zui was built with `-Dvideo`, and a player can decode a file.
pub const has_files = options.enabled;

/// Whether a player plays its sound itself. Without, an app that wants
/// the sound reads the player's `Sound` as an output does.
pub const has_output = builtin.is_test or options.sound;

/// What plays a player's sound.
const Output = OutputOf(Sound);

/// The output of the build for what it plays: PipeWire's with `-Dvideo`
/// on Linux, and none otherwise. A test build has a stand-in that plays
/// nothing, so that no test reaches the system's sound.
fn OutputOf(comptime Played: type) type {
    if (builtin.is_test) return StandIn;
    if (options.sound) return @import("pipewire").Output(Played);
    return void;
}

pub const SoundError = error{
    OutOfMemory,
    /// No sound daemon answered.
    ConnectionRefused,
    /// The sound daemon went away while the output played into it.
    ConnectionLost,
    Unexpected,
};

/// How a player's sound is, between it and its output.
pub const Flow = enum {
    /// No sound flows: the player is paused, plays at a rate at which no
    /// sound plays, or waits for the picture of a place it sought.
    stopped,
    /// Sound flows, and the pictures wait for the output's first word of
    /// it.
    held,
    /// Sound flows, and the clock follows it.
    flowing,
    /// The player has ended, and the output plays what sound is left.
    ending,
    /// The player plays and nothing plays its sound, since no output
    /// could be made. The next start of the flow tries again.
    unheard,
};

/// The source that decodes a file through FFmpeg.
pub const File = if (has_files) @import("File.zig") else NoFile;

/// What stands in for the file source in a build with no FFmpeg, where no
/// player has one.
const NoFile = struct {
    pub const Held = struct {
        pub const none: Held = .{};
        pub fn drop(_: *Held) void {}
    };
    pub const Gpu = struct {};
    pub const Options = struct {};
    pub const OpenError = error{};

    pub fn info(_: *const NoFile) Info {
        unreachable;
    }
    pub fn begin(_: *NoFile, _: Allocator, _: Target) error{}!void {
        unreachable;
    }
    pub fn next(_: *NoFile, _: Allocator, _: *Picture, _: Target) error{}!bool {
        unreachable;
    }
    pub fn seek(_: *NoFile, _: Io.Duration) error{}!void {
        unreachable;
    }
    pub fn setRate(_: *NoFile, _: Allocator, _: f32) error{}!void {
        unreachable;
    }
    pub fn topUp(_: *NoFile, _: Allocator) error{}!bool {
        unreachable;
    }
    pub fn topsUp(_: *const NoFile) bool {
        unreachable;
    }
    pub fn trackCount(_: *const NoFile) usize {
        unreachable;
    }
    pub fn track(_: *const NoFile, _: usize) Player.Track {
        unreachable;
    }
    pub fn chosenTrack(_: *const NoFile) ?usize {
        unreachable;
    }
    pub fn close(_: *NoFile, _: Allocator) void {
        unreachable;
    }
    pub fn deinit(_: *NoFile, _: Allocator) void {
        unreachable;
    }
};

pub const Source = union(enum) {
    /// Pictures made up, as `Made` says.
    made: Made,
    /// A file that FFmpeg decodes. Only a build with `-Dvideo` has one.
    file: File,
};

/// What a player knows of its video before it decodes a picture.
pub const Info = struct {
    /// The size of a picture as it is decoded, in texels. Zero for a file
    /// with only sound, which shows nothing.
    width: u32,
    height: u32,
    /// The width of one texel over its height, as two whole numbers. A
    /// wide DVD stores 720 by 480 texels that are each 32:27 as wide as
    /// high, and shows as 853 by 480.
    pixel_width: u32 = 1,
    pixel_height: u32 = 1,
    /// The quarter turns clockwise that show a picture upright, which a
    /// phone's file says.
    turns: u2 = 0,
    /// How long the video is, when the file says.
    duration: ?Io.Duration = null,
    /// How long one picture shows, by the file's frame rate.
    frame_duration: Io.Duration = .fromMilliseconds(40),
    /// Whether the file has sound.
    has_sound: bool = false,

    /// The size a picture shows at before it is turned, in logical
    /// pixels: its texels' count, stretched by their shape. The side the
    /// shape makes longer grows and the other stays, so that no texel is
    /// lost, as mpv sizes a window.
    pub fn shownSize(info: Info) [2]u32 {
        if (info.pixel_width == info.pixel_height or info.pixel_width == 0 or info.pixel_height == 0) return .{ info.width, info.height };
        if (info.pixel_width > info.pixel_height) return .{ scaled(info.width, info.pixel_width, info.pixel_height), info.height };
        return .{ info.width, scaled(info.height, info.pixel_height, info.pixel_width) };
    }

    fn scaled(length: u32, by: u32, over: u32) u32 {
        return @intCast((@as(u64, length) * by + over / 2) / over);
    }
};

pub const State = enum {
    /// It holds its place and shows the picture there.
    paused,
    playing,
    /// It played to the end and shows its last picture.
    ended,
};

/// How a picture's texels are stored.
pub const Format = enum {
    /// Four bytes a texel, red first, with straight alpha, row by row.
    rgba,
    /// A sample of luma for each texel, row by row, and then rows of
    /// pairs of samples, the blue difference and the red one. The picture
    /// says how many pairs it has, `Picture.chromaSize`, and its color
    /// says how deep a sample is: a byte, or two bytes with the low one
    /// first and the sample in their top bits. A file of 8 bits and 4:2:0
    /// decodes to what FFmpeg calls NV12.
    planes,
    /// In images of the GPU that the decoder wrote, which the picture's
    /// `held` names.
    gpu,
};

/// How a picture's luma and color differences turn into red, green and
/// blue, which a file says.
pub const Color = struct {
    space: Space = .bt709,
    /// Whether luma runs from 0 to 255, and not from 16 to 235.
    is_full_range: bool = false,
    /// The bits of a sample that hold the picture. Up to 8 a sample is a
    /// byte, and over 8 it is two bytes with these bits at their top.
    depth: u8 = 8,

    pub const Space = enum { bt601, bt709, bt2020 };

    /// What `matrix` returns: three columns, for luma, the blue
    /// difference and the red, each with a share of red, green and blue,
    /// and what is added to their sum.
    pub const Matrix = struct {
        columns: [3][3]f32,
        offset: [3]f32,
    };

    /// The columns of the matrix that turns luma and the two color
    /// differences, each from 0 to 1 as a texture samples them, into red,
    /// green and blue, and the offset added after it.
    pub fn matrix(color: Color) Matrix {
        // The weights of red and blue in luma (ITU-R BT.601, BT.709 and
        // BT.2020).
        const kr: f32, const kb: f32 = switch (color.space) {
            .bt601 => .{ 0.299, 0.114 },
            .bt709 => .{ 0.2126, 0.0722 },
            .bt2020 => .{ 0.2627, 0.0593 },
        };
        const kg = 1 - kr - kb;
        // What a texture samples as 1, and what a step of 8 bits is in
        // the sample: a sample of 10 bits in the top of 16 counts 64 for
        // each of its steps, and 256 for each step of 8 bits.
        const top: f32 = if (color.depth > 8) 65535 else 255;
        const unit: f32 = if (color.depth > 8) 256 else 1;
        // The largest sample of the full range, which is all ones in the
        // bits the picture has.
        const depth: u5 = @intCast(@min(color.depth, 16));
        const full: f32 = if (color.depth > 8)
            @floatFromInt(((@as(u32, 1) << depth) - 1) << (16 - depth))
        else
            255;
        // The narrow range spans 219 steps of 8 bits of luma from 16 and
        // 224 of a color difference around 128, at every depth.
        const luma_scale: f32 = if (color.is_full_range) top / full else top / (219 * unit);
        const chroma_scale: f32 = if (color.is_full_range) top / full else top / (224 * unit);
        const luma_floor: f32 = if (color.is_full_range) 0 else 16 * unit / top;
        const middle: f32 = 128 * unit / top;
        const from_y: [3]f32 = .{ luma_scale, luma_scale, luma_scale };
        const from_cb: [3]f32 = .{ 0, -chroma_scale * 2 * (1 - kb) * kb / kg, chroma_scale * 2 * (1 - kb) };
        const from_cr: [3]f32 = .{ chroma_scale * 2 * (1 - kr), -chroma_scale * 2 * (1 - kr) * kr / kg, 0 };
        var offset: [3]f32 = undefined;
        for (&offset, 0..) |*channel, i| channel.* = -(from_y[i] * luma_floor + (from_cb[i] + from_cr[i]) * middle);
        return .{ .columns = .{ from_y, from_cb, from_cr }, .offset = offset };
    }
};

/// What the renderer of the window that shows a player draws a picture
/// from.
pub const Target = struct {
    /// What a picture decoded in memory is stored as. A renderer that
    /// asks for planes also gets `rgba`, for a picture whose file holds
    /// red, green and blue.
    format: Format = .rgba,
    /// Whether the renderer draws planes whose samples are two bytes.
    /// Without, a file of more than 8 bits loses the bits under them
    /// before its colors are turned.
    is_deep: bool = false,
    /// The renderer's device, for a decoder that writes its pictures into
    /// images of that device. Null for a renderer that has none to share.
    gpu: ?File.Gpu = null,
};

/// One decoded picture.
pub const Picture = struct {
    /// When it shows, from the start of the file.
    time: Io.Duration = .zero,
    width: u32 = 0,
    height: u32 = 0,
    format: Format = .rgba,
    color: Color = .{},
    /// How many times the width and the height are halved for the pairs
    /// of color differences of a picture in planes: both once for 4:2:0,
    /// the width alone for 4:2:2, and neither for 4:4:4.
    chroma_shift: [2]u1 = .{ 1, 1 },
    /// Where a pair of color differences lies among its luma.
    siting: Siting = .left,
    /// Its texels as `format` says, or nothing for one on the GPU.
    bytes: []u8 = &.{},
    /// The memory `bytes` is the start of, which the slot keeps.
    buffer: []u8 = &.{},
    /// The decoder's frame of a picture on the GPU.
    held: File.Held = .none,
    /// Changes with every picture a slot takes, so that a renderer knows a
    /// picture it has uploaded.
    stamp: u64 = 0,

    /// Makes `bytes` `len` long and returns it, with whatever it held. A
    /// slot keeps memory for the pictures it takes now and no more: after
    /// a renderer that draws NV12 took the window over from one that
    /// draws RGBA, a slot that kept the larger buffer would hold a third
    /// of it for nothing, 5 MB of a 1080p picture.
    pub fn reserve(picture: *Picture, gpa: Allocator, len: usize) Allocator.Error![]u8 {
        if (picture.buffer.len != len) {
            picture.clearAndFree(gpa);
            picture.buffer = try gpa.alloc(u8, len);
        }
        picture.bytes = picture.buffer[0..len];
        return picture.bytes;
    }

    /// Frees the memory of its texels, for a picture that is on the GPU
    /// and has none.
    pub fn clearAndFree(picture: *Picture, gpa: Allocator) void {
        gpa.free(picture.buffer);
        picture.buffer = &.{};
        picture.bytes = &.{};
    }

    /// Where the pairs of color differences of a picture lie among its
    /// luma, where it has fewer of them.
    pub const Siting = enum {
        /// Level with the left texel of its two and halfway between the
        /// rows, as H.264 and its like have it.
        left,
        /// In the middle of its texels, as JPEG has it.
        center,
        /// On its top left texel, as BT.2020 has it.
        top_left,

        /// How far a pair lies before the middle of its texels, across
        /// and down, in pairs.
        pub fn offset(siting: Siting, chroma_shift: [2]u1) [2]f32 {
            const across: f32 = if (chroma_shift[0] == 0) 0 else 0.25;
            const down: f32 = if (chroma_shift[1] == 0) 0 else 0.25;
            return switch (siting) {
                .left => .{ across, 0 },
                .center => .{ 0, 0 },
                .top_left => .{ across, down },
            };
        }
    };

    /// The bytes of one sample of a picture in planes.
    pub fn sampleLen(picture: *const Picture) usize {
        return if (picture.color.depth > 8) 2 else 1;
    }

    /// The bytes of a picture of `width` by `height` in planes, with
    /// samples of `sample_len` bytes and pairs as `chroma_shift` says.
    pub fn planesLen(width: u32, height: u32, sample_len: usize, chroma_shift: [2]u1) usize {
        const pairs_across: usize = (width + chroma_shift[0]) >> chroma_shift[0];
        const pairs_down: usize = (height + chroma_shift[1]) >> chroma_shift[1];
        return (@as(usize, width) * height + 2 * pairs_across * pairs_down) * sample_len;
    }

    /// The luma of a picture in planes.
    pub fn luma(picture: *const Picture) []const u8 {
        return picture.bytes[0 .. @as(usize, picture.width) * picture.height * picture.sampleLen()];
    }

    /// The color difference pairs of a picture in planes, `chromaSize` of
    /// them.
    pub fn chroma(picture: *const Picture) []const u8 {
        return picture.bytes[@as(usize, picture.width) * picture.height * picture.sampleLen() ..];
    }

    /// How many pairs of color differences a picture in planes has across
    /// and down.
    pub fn chromaSize(picture: *const Picture) [2]u32 {
        return .{
            (picture.width + picture.chroma_shift[0]) >> picture.chroma_shift[0],
            (picture.height + picture.chroma_shift[1]) >> picture.chroma_shift[1],
        };
    }

    pub fn deinit(picture: *Picture, gpa: Allocator) void {
        picture.held.drop();
        gpa.free(picture.buffer);
        picture.* = undefined;
    }
};

/// What a player counted, for a test or a report.
pub const Stats = struct {
    /// Pictures that showed.
    shown: u64 = 0,
    /// Pictures whose time passed before a frame could show them.
    dropped: u64 = 0,
    /// Times the player fell behind `lag_limit` and went on from the
    /// picture it had.
    stalls: u64 = 0,
    /// Times the end woke the view.
    ends: u64 = 0,
    /// How long after their time on the clock the pictures of a playing
    /// video showed, added up, and the longest. A picture shows at the
    /// first frame after its time, so this is how far the sound is ahead
    /// of a picture when the picture appears.
    late: Io.Duration = .zero,
    late_max: Io.Duration = .zero,
    /// Times the sound started to flow, and how long the pictures waited
    /// for the output's first word of it, added up.
    flows: u64 = 0,
    held: Io.Duration = .zero,
    /// How long the window's thread took to make the output, or to find
    /// that none can be made, added up.
    opening: Io.Duration = .zero,
    /// Words of the output that moved a clock that ran, how far they
    /// moved it, added up without their direction, and the furthest. A
    /// clock and an output that agree move by nothing.
    words: u64 = 0,
    moved: Io.Duration = .zero,
    moved_max: Io.Duration = .zero,
    /// Times the clock took another rate from the sound, at the place
    /// where the sound turned to it, and how far the clock was from that
    /// place when the sound reached it, added up without its direction,
    /// and the furthest.
    turns: u64 = 0,
    turned: Io.Duration = .zero,
    turned_max: Io.Duration = .zero,
};

/// Where a window keeps a player.
pub const Attachment = struct {
    table: *Table,
    index: u32,
};

const Slot = struct {
    picture: Picture = .{},
    use: Use = .free,
    /// How many frames of a renderer still draw its picture, which is then
    /// not decoded over.
    holds: u8 = 0,

    const Use = enum { free, filling, queued, shown };
};

pub const CreateError = Allocator.Error;

/// Makes a player of `source`, paused at the start. It decodes nothing
/// until a window draws it.
pub fn create(gpa: Allocator, io: Io, source: Source) CreateError!*Player {
    const player = try gpa.create(Player);
    player.* = .{
        .gpa = gpa,
        .io = io,
        .source = source,
        .info = switch (source) {
            inline else => |*from| from.info(),
        },
    };
    return player;
}

/// Makes a player of `count` made-up pictures of `width` by `height`.
pub fn createMade(gpa: Allocator, io: Io, made: Made) CreateError!*Player {
    return create(gpa, io, .{ .made = made });
}

pub const OpenError = File.OpenError;

/// Makes a player of the video file at `sub_path` in `dir`. The start of
/// the file is read before this returns, for the size and the length of
/// the video, and the file stays open until the player is destroyed.
pub fn openPath(gpa: Allocator, io: Io, dir: Io.Dir, sub_path: []const u8, file_options: File.Options) OpenError!*Player {
    if (!has_files) @compileError("a player of a file needs zui built with -Dvideo");
    var file = try File.openPath(gpa, io, dir, sub_path, file_options);
    errdefer file.deinit(gpa);
    const player = try create(gpa, io, .{ .file = file });
    player.sound = file.sound;
    return player;
}

/// Makes a player of the video that `reader` gives, which outlives the
/// player. A video read this way cannot seek, since a reader only goes
/// forward. One in memory plays with `openBytes`, which seeks.
pub fn openReader(gpa: Allocator, io: Io, reader: *Io.Reader, file_options: File.Options) OpenError!*Player {
    if (!has_files) @compileError("a player of a file needs zui built with -Dvideo");
    var file = try File.openReader(gpa, io, reader, file_options);
    errdefer file.deinit(gpa);
    const player = try create(gpa, io, .{ .file = file });
    player.sound = file.sound;
    return player;
}

/// Makes a player of the video whose bytes are `bytes`, which must stay
/// until `destroy` returns and may be freed once it has, also while a
/// frame in flight still draws one of the player's pictures. It seeks as a
/// player of a file does, and the bytes go only to the decoder: a program
/// that holds a video decrypted in memory plays it so, and writes none of
/// it to a file. The start of the video is read before this returns, as
/// `openPath` reads a file's.
pub fn openBytes(gpa: Allocator, io: Io, bytes: []const u8, file_options: File.Options) OpenError!*Player {
    if (!has_files) @compileError("a player of a file needs zui built with -Dvideo");
    var file = try File.openBytes(gpa, io, bytes, file_options);
    errdefer file.deinit(gpa);
    const player = try create(gpa, io, .{ .file = file });
    player.sound = file.sound;
    return player;
}

/// Stops the decoding and the sound, closes the file or lets go of the
/// bytes the player was opened from, and frees the player and its
/// pictures. Once it returns nothing of the player reads the file or the
/// bytes, and nothing decodes. The window that showed it draws nothing in
/// its place from then on.
///
/// A picture that a frame in flight still draws, which a renderer keeps
/// with `hold`, stays as it is until the renderer's `release`, and the
/// release of the last such picture frees what is left of the player.
///
/// The last player of a window that decoded a file gives back to the
/// system what glibc keeps free once the decoder's threads end, which
/// they leave in arenas of their own.
pub fn destroy(player: *Player) void {
    const table = if (player.attachment) |attachment| attachment.table else null;
    if (table) |shown| shown.detach(player);
    // The sound stops now, also when a frame in flight keeps the pictures
    // a while longer.
    if (has_output) if (player.output) |output| {
        output.destroy();
        player.output = null;
    };
    const has_decoded = player.task != null and player.source == .file;
    player.close();
    // Another player of the window would take that memory again.
    if (has_decoded and !hasPlayers(table)) _ = glibc.trim();
    {
        player.mutex.lockUncancelable(player.io);
        defer player.mutex.unlock(player.io);
        if (player.held != 0) {
            // A frame the GPU has not finished reads a picture of its
            // decoder's, and the renderer's `release` frees the player.
            player.is_destroyed = true;
            return;
        }
    }
    player.free();
}

/// Whether `table` shows a player, or null when there is no table.
fn hasPlayers(table: ?*const Table) bool {
    const shown = table orelse return false;
    for (shown.entries.items) |entry| {
        if (entry.player != null) return true;
    }
    return false;
}

/// Ends the decoding task, frees each picture that no renderer holds, and
/// closes the source, so that nothing reads it or decodes. What a held
/// picture needs stays for `free`.
fn close(player: *Player) void {
    const gpa = player.gpa;
    if (player.task) |*task| {
        // A source that failed has returned already, and the cancel gives
        // back what it returned.
        _ = task.cancel(player.io) catch {};
        player.task = null;
    }
    // With the task gone, only this thread reads the slots.
    for (&player.slots) |*slot| {
        if (slot.holds != 0) continue;
        slot.picture.deinit(gpa);
        slot.picture = .{};
    }
    // The file owns the sound.
    player.sound = null;
    switch (player.source) {
        .made => {},
        .file => |*file| file.close(gpa),
    }
}

/// Frees what `close` left and the player, once no renderer holds a
/// picture.
fn free(player: *Player) void {
    player.close();
    switch (player.source) {
        .made => {},
        .file => |*file| file.deinit(player.gpa),
    }
    player.gpa.destroy(player);
}

/// The size its picture shows at, in logical pixels: its pictures' size,
/// stretched by the shape of their texels and turned as the file says. A
/// file with only sound shows nothing, and its size is zero.
pub fn size(player: *const Player) [2]u32 {
    const width, const height = player.info.shownSize();
    return if (player.info.turns % 2 == 1) .{ height, width } else .{ width, height };
}

/// Whether it has pictures to show. A file with only sound has none, so
/// its element draws no record and no renderer starts its decoding:
/// `step` starts it, and `Table.step` steps it wherever its element is.
pub fn hasPicture(player: *const Player) bool {
    return player.info.width != 0 and player.info.height != 0;
}

/// One sound track of a file. The strings are the file's, and live as
/// long as the player.
pub const Track = struct {
    /// The language as the file names it, which is mostly three letters
    /// of ISO 639-2 such as "eng".
    language: ?[]const u8 = null,
    title: ?[]const u8 = null,
    /// The name of the codec, such as "aac".
    codec: []const u8 = "",
    channel_count: u32 = 0,
    sample_rate: u32 = 0,
    /// Whether the file says that this track plays when nothing chooses
    /// another.
    is_default: bool = false,
};

/// How many sound tracks the file has. A player of made-up pictures has
/// none.
pub fn trackCount(player: *const Player) usize {
    return switch (player.source) {
        .made => 0,
        .file => |*file| file.trackCount(),
    };
}

/// Sound track `index` of the file, counted from zero. Asserts that
/// `index` is under `trackCount`.
pub fn track(player: *const Player, index: usize) Track {
    return switch (player.source) {
        .made => unreachable,
        .file => |*file| file.track(index),
    };
}

/// The sound track that plays, as `track` counts them, or null for a
/// file with no sound. `File.Options.track` chooses another when the
/// file is opened.
pub fn chosenTrack(player: *const Player) ?usize {
    return switch (player.source) {
        .made => null,
        .file => |*file| file.chosenTrack(),
    };
}

/// Plays from where it is, or from the start when it had ended.
pub fn play(player: *Player) void {
    if (player.state == .playing) return;
    if (player.state == .ended) player.seek(.zero);
    player.state = .playing;
}

/// Holds its place and shows the picture there.
pub fn pause(player: *Player) void {
    if (player.state == .playing) player.state = .paused;
}

/// Goes to `place`, from the start of the file, and shows the picture
/// there, also while paused. A place past the end is the end. A player
/// that had ended is paused there.
pub fn seek(player: *Player, place: Io.Duration) void {
    const io = player.io;
    const to: Io.Duration = .fromNanoseconds(@max(place.nanoseconds, 0));
    {
        player.mutex.lockUncancelable(io);
        defer player.mutex.unlock(io);
        player.serial +%= 1;
        player.sought = to;
        player.is_drained = false;
        while (player.popQueued()) |index| player.slots[index].use = .free;
    }
    player.room.signal(io);
    // What an output read before the seek moves no clock after it, and it
    // reads nothing until the picture at the place sought shows. What it
    // still holds of the place left is dropped when the sound flows again.
    if (player.sound) |sound| sound.reset(io, to);
    player.wanted_place = to;
    player.awaits_picture = true;
    if (player.state == .ended) player.state = .paused;
}

/// Plays `seconds` of the file in each second: 1 as the file says, 2
/// twice as fast, and 0 holds the picture while the player counts as
/// playing.
///
/// The sound plays with the pictures, at the pitch it has, from a quarter
/// of the file's rate to four times it, `Sound.min_rate` to
/// `Sound.max_rate`. Under a quarter and over four the video plays in
/// silence, and so at zero.
///
/// `rate` says the new rate at once. Sound that is already decoded plays
/// out at the rate it was decoded for, some tenths of a second, so that
/// the ear meets no gap and no jump, and the pictures change their rate
/// at the moment the sound does.
pub fn setRate(player: *Player, seconds: f32) void {
    const wanted: f32 = @max(seconds, 0);
    player.wanted_rate = wanted;
    if (player.sound == null) return;
    {
        player.mutex.lockUncancelable(player.io);
        defer player.mutex.unlock(player.io);
        player.stretch = if (Sound.isPlayable(wanted)) wanted else 1;
    }
    // The task ends the stretch of the old rate now, so that the ring has
    // the last of its sound before the output comes to it.
    player.room.signal(player.io);
}

/// Whether the video starts again when it reaches the end, and the view
/// then hears no end.
pub fn setLooping(player: *Player, is_looping: bool) void {
    player.is_looping = is_looping;
}

/// Sets how loud the sound is, from 0, which is silent, to 1, which is
/// the file's own level. The number scales the samples, as the `volume`
/// of HTML's media elements does, and the system's mixer has a volume of
/// its own for the program. It takes effect at once, over a hundredth of
/// a second of sound.
pub fn setVolume(player: *Player, loudness: f32) void {
    player.level = std.math.clamp(loudness, 0, 1);
    player.applyGain();
}

/// How loud the sound is, from 0 to 1, whether or not it is muted.
pub fn volume(player: *const Player) f32 {
    return player.level;
}

/// Silences the sound, or lets it sound again as loud as it was. The
/// pictures follow the silent sound as they followed it before.
pub fn setMuted(player: *Player, is_muted: bool) void {
    player.is_muted = is_muted;
    player.applyGain();
}

pub fn isMuted(player: *const Player) bool {
    return player.is_muted;
}

fn applyGain(player: *Player) void {
    const sound = player.sound orelse return;
    sound.setGain(player.io, if (player.is_muted) 0 else player.level);
}

/// Why nothing plays the video's sound, when the system's sound could not
/// be reached or went away. The video plays on in silence by the window's
/// clock. The view hears of it once, as it hears the end, and the next
/// play or seek tries the system's sound again.
pub fn soundFailed(player: *const Player) ?SoundError {
    return player.sound_failure;
}

/// Where the video is, from the start of the file, as of the window's last
/// look at its clock.
pub fn position(player: *const Player) Io.Duration {
    return player.wanted_place orelse player.clock.placeAt(player.now);
}

/// How long the video is, when its file says.
pub fn duration(player: *const Player) ?Io.Duration {
    return player.info.duration;
}

/// The rate it plays at, as `setRate` set it.
pub fn rate(player: *const Player) f32 {
    return player.wanted_rate orelse player.pace;
}

/// Why the video stopped before its end, when its source failed.
pub fn failed(player: *Player) ?anyerror {
    player.mutex.lockUncancelable(player.io);
    defer player.mutex.unlock(player.io);
    return player.failure;
}

/// The picture it shows, or null before its first one. It stays as it is
/// until the window's next `Table.step`.
pub fn showing(player: *const Player) ?*const Picture {
    return &player.slots[player.shown orelse return null].picture;
}

/// The picture of slot `index`, which `hold` returned and `release` has
/// not given back.
pub fn pictureAt(player: *const Player, index: u8) *const Picture {
    return &player.slots[index].picture;
}

/// Keeps the picture it shows from being decoded over until `release`,
/// and returns its slot. A renderer calls this for a picture on the GPU
/// that a frame in flight draws.
pub fn hold(player: *Player) ?u8 {
    const index = player.shown orelse return null;
    player.mutex.lockUncancelable(player.io);
    defer player.mutex.unlock(player.io);
    player.slots[index].holds += 1;
    player.held += 1;
    return index;
}

/// Gives back what `hold` returned, on the thread that commands the
/// player, once no frame draws the picture. A player that was destroyed
/// while a picture of its was held is freed by the release of the last.
pub fn release(player: *Player, index: u8) void {
    const is_last = last: {
        player.mutex.lockUncancelable(player.io);
        defer player.mutex.unlock(player.io);
        player.slots[index].holds -= 1;
        player.held -= 1;
        break :last player.is_destroyed and player.held == 0;
    };
    if (is_last) return player.free();
    player.room.signal(player.io);
}

/// Starts the decoding, for a renderer that draws pictures from `target`.
/// A renderer calls this each time it draws the player, so that a player
/// no window shows decodes nothing. A call with the target of the call
/// before does nothing. A call with another, as the first frame of a
/// renderer that takes a window over from another makes, has the task
/// decode for it from the place the player is at, and until its first
/// picture the player shows the one it had.
pub fn begin(player: *Player, target: Target) void {
    if (player.task != null) {
        if (player.asked.format == target.format and (player.asked.gpu == null) == (target.gpu == null)) return;
        player.asked = target;
        const io = player.io;
        const place = player.position();
        {
            player.mutex.lockUncancelable(io);
            defer player.mutex.unlock(io);
            player.retarget = target;
            player.serial +%= 1;
            player.sought = place;
            player.is_drained = false;
            while (player.popQueued()) |index| player.slots[index].use = .free;
        }
        player.room.signal(io);
        player.wanted_place = place;
        player.awaits_picture = true;
        return;
    }
    player.asked = target;
    player.target = target;
    player.task = player.io.concurrent(decode, .{player}) catch |err| {
        log.err("no task to decode a video on: {t}", .{err});
        player.mutex.lockUncancelable(player.io);
        defer player.mutex.unlock(player.io);
        player.failure = err;
        player.is_drained = true;
        return;
    };
}

/// Whether a frame of the window may have something of the player to do:
/// it plays, or it waits for the picture at the place it is.
pub fn isActive(player: *const Player) bool {
    return player.state == .playing or player.awaits_picture;
}

/// Brings the clock to what the app commanded since the last call, at
/// `now` on the window's clock, and the sound's output with it. A player
/// whose sound an output plays then puts the clock where the output said
/// the sound is, so the sound is the master and the pictures follow it.
/// Sound flows only while the player plays at a rate at which sound plays
/// and shows the picture of its place.
pub fn sync(player: *Player, now: Io.Timestamp) void {
    player.now = now;
    var is_heard = false;
    defer player.shareFlow(is_heard);
    if (player.wanted_place) |place| {
        player.clock.set(place, now);
        player.wanted_place = null;
    }
    if (player.wanted_rate) |wanted| {
        player.pace = wanted;
        player.wanted_rate = null;
    }
    const plays = player.state == .playing;
    const sound = player.sound orelse {
        player.keepPace(now);
        return player.run(plays, now);
    };
    const is_wanted = plays and !player.awaits_picture and Sound.isPlayable(player.pace);
    if (!has_output) {
        // An output of the app's reads the sound.
        player.run(plays, now);
        const heard = sound.sync(player.io, is_wanted);
        if (is_wanted) player.hear(heard, now) else player.keepPace(now);
        is_heard = is_wanted;
        return;
    }
    if (player.output) |output| {
        if (output.isLost()) player.loseOutput(sound);
    }
    switch (player.flow) {
        .stopped => if (is_wanted) player.startFlow(sound, now),
        .unheard => if (!is_wanted) {
            player.flow = .stopped;
        },
        .held, .flowing => if (!is_wanted) player.stopFlow(sound),
        // A player that ended lets the last sound out until it is told
        // to play or to seek.
        .ending => if (is_wanted) player.startFlow(sound, now) else if (player.state != .ended) player.stopFlow(sound),
    }
    is_heard = switch (player.flow) {
        .held, .flowing, .ending => true,
        .stopped, .unheard => false,
    };
    switch (player.flow) {
        .stopped, .unheard, .ending => {
            player.keepPace(now);
            player.run(plays, now);
        },
        .held => {
            const heard = sound.sync(player.io, true);
            if (heard == null and now.nanoseconds < player.hold_until.nanoseconds) {
                if (player.clock.isRunning()) player.clock.stop(now);
                return;
            }
            player.flow = .flowing;
            player.stats.held.nanoseconds += hold_limit.nanoseconds - now.durationTo(player.hold_until).nanoseconds;
            player.clock.start(now);
            player.heard_at = now;
            // The first word says where the sound is and how fast it
            // goes: sound decoded before the rate last changed comes
            // first.
            if (heard) |word| player.clock.turn(word.place, word.at, word.rate, now);
        },
        .flowing => {
            player.clock.start(now);
            player.hear(sound.sync(player.io, true), now);
        },
    }
}

/// Tells the decoding task whether an output takes the sound, when that
/// changed.
fn shareFlow(player: *Player, is_heard: bool) void {
    // Only this thread writes it, so it reads it without the lock.
    if (player.is_heard == is_heard) return;
    const io = player.io;
    {
        player.mutex.lockUncancelable(io);
        defer player.mutex.unlock(io);
        player.is_heard = is_heard;
    }
    if (is_heard) player.room.signal(io);
}

/// Has the clock run at the rate the app set from `now` on. While no
/// sound flows, nothing says another.
fn keepPace(player: *Player, now: Io.Timestamp) void {
    player.turn = null;
    if (player.clock.rate != player.pace) player.clock.setRate(player.pace, now);
}

/// Brings the clock to what the output said of the sound it played, if it
/// said anything since the last call, while sound flows.
///
/// A word at the clock's rate puts the clock where the sound is. A word at
/// another rate is the sound's turn to that rate, and the clock takes its
/// place and its rate when its time has come. When the output says nothing
/// for `hold_limit` while the app wants another rate than the clock's, the
/// file's sound has ended or failed, and the clock takes the app's rate.
fn hear(player: *Player, heard: ?Sound.Heard, now: Io.Timestamp) void {
    if (heard) |word| {
        player.heard_at = now;
        if (word.rate != player.clock.rate) {
            // The first word of a rate names where its sound starts.
            if (player.turn == null or player.turn.?.rate != word.rate) player.turn = word;
        } else if (player.turn == null) {
            const moved = player.moveClock(word, now);
            player.stats.words += 1;
            player.stats.moved.nanoseconds += moved.nanoseconds;
            if (moved.nanoseconds > player.stats.moved_max.nanoseconds) player.stats.moved_max = moved;
        }
    }
    if (player.turn) |turn| {
        if (now.nanoseconds < turn.at.nanoseconds) return;
        player.turn = null;
        // How far the clock was from the sound when the sound turned. It
        // has run at the old rate since, which is no fault of either.
        const before = player.clock.placeAt(turn.at);
        const moved: Io.Duration = .fromNanoseconds(@intCast(@abs(turn.place.nanoseconds - before.nanoseconds)));
        player.clock.turn(turn.place, turn.at, turn.rate, now);
        player.stats.turns += 1;
        player.stats.turned.nanoseconds += moved.nanoseconds;
        if (moved.nanoseconds > player.stats.turned_max.nanoseconds) player.stats.turned_max = moved;
        return;
    }
    if (player.clock.rate != player.pace and player.heard_at.durationTo(now).nanoseconds >= hold_limit.nanoseconds) {
        player.clock.setRate(player.pace, now);
    }
}

/// Puts the clock where `word` says the sound is at `now`, at the word's
/// rate, and returns how far that moved it.
fn moveClock(player: *Player, word: Sound.Heard, now: Io.Timestamp) Io.Duration {
    const before = player.clock.placeAt(now);
    player.clock.turn(word.place, word.at, word.rate, now);
    return .fromNanoseconds(@intCast(@abs(player.clock.placeAt(now).nanoseconds - before.nanoseconds)));
}

/// When the clock next takes another rate, when that is known: at the
/// time of a turn, or when the output has said nothing for `hold_limit`
/// while the app wants another rate than the clock's.
fn turnDue(player: *const Player) ?Io.Timestamp {
    if (player.turn) |turn| return turn.at;
    if (player.clock.rate != player.pace) return player.heard_at.addDuration(hold_limit);
    return null;
}

/// Has the clock run or stand at `now`.
fn run(player: *Player, runs: bool, now: Io.Timestamp) void {
    if (runs) player.clock.start(now) else if (player.clock.isRunning()) player.clock.stop(now);
}

/// Starts the sound's flow from where the clock is at `now`, into an
/// output that it makes when the player has none.
fn startFlow(player: *Player, sound: *Sound, now: Io.Timestamp) void {
    const output = player.output orelse made: {
        const before = Io.Clock.awake.now(player.io);
        defer player.stats.opening.nanoseconds += before.durationTo(Io.Clock.awake.now(player.io)).nanoseconds;
        const output = Output.create(player.gpa, player.io, sound, .{
            .title = sound.label.title,
            .app_id = sound.label.app_id,
            .remote = sound.label.remote,
        }) catch |err| {
            player.flow = .unheard;
            return player.failSound(err);
        };
        player.output = output;
        player.sound_failure = null;
        break :made output;
    };
    const waker: ?Sound.Waker = if (player.wake) |wake| .{ .wake = wake, .token = Table.token } else null;
    // Should the output say nothing, the pictures go at the app's rate.
    player.keepPace(now);
    // Sound that does not follow what the output took last, after a seek
    // or a while in silence, leaves nothing of the old in the output.
    if (!sound.startAt(player.io, player.clock.placeAt(now), waker)) output.flush();
    output.set(.playing);
    player.flow = .held;
    player.hold_until = now.addDuration(hold_limit);
    player.stats.flows += 1;
}

/// Stops the sound's flow. The output asks for nothing more, and keeps
/// what it holds for a flow that goes on from here.
fn stopFlow(player: *Player, sound: *Sound) void {
    _ = sound.sync(player.io, false);
    if (player.output) |output| output.set(.silent);
    player.flow = .stopped;
    player.turn = null;
}

/// Closes an output whose daemon went away, and plays on in silence.
fn loseOutput(player: *Player, sound: *Sound) void {
    player.output.?.destroy();
    player.output = null;
    _ = sound.sync(player.io, false);
    player.flow = switch (player.flow) {
        .held, .flowing => .unheard,
        .stopped, .ending, .unheard => .stopped,
    };
    player.failSound(error.ConnectionLost);
}

/// Keeps why nothing plays the sound, and tells the log and the view the
/// first time.
fn failSound(player: *Player, err: SoundError) void {
    const is_news = player.sound_failure == null;
    player.sound_failure = err;
    if (!is_news) return;
    log.warn("a video plays without its sound: {t}", .{err});
    const wake = player.wake orelse return;
    wake.post(player.io, player.view orelse return);
}

/// Shows the picture whose time has come at `now`, on the window's clock,
/// and returns whether the picture changed. At the end of the file it
/// starts again when it loops, and otherwise ends and wakes its view.
pub fn step(player: *Player, now: Io.Timestamp) bool {
    if (player.task == null and !player.hasPicture() and player.isActive()) player.begin(.{});
    player.sync(now);
    if (player.task == null) return false;
    const io = player.io;
    var taken: ?u8 = null;
    var lateness: ?Io.Duration = null;
    var is_at_end = false;
    {
        player.mutex.lockUncancelable(io);
        defer player.mutex.unlock(io);
        if (player.awaits_picture) {
            if (player.popQueued()) |index| {
                taken = index;
                player.awaits_picture = false;
            } else if (player.is_drained) {
                // Nothing is at the place sought, which is past the end.
                player.awaits_picture = false;
            } else player.is_starved = true;
        }
        if (player.state == .playing and !player.awaits_picture) {
            var place = player.clock.placeAt(now);
            if (player.firstQueued()) |first| {
                if (place.nanoseconds - first.time.nanoseconds > lag_limit.nanoseconds) {
                    player.clock.set(first.time, now);
                    place = first.time;
                    player.stats.stalls += 1;
                }
            }
            while (player.firstQueued()) |first| {
                if (first.time.nanoseconds > place.nanoseconds) break;
                if (taken) |late| {
                    player.slots[late].use = .free;
                    player.stats.dropped += 1;
                }
                lateness = .fromNanoseconds(place.nanoseconds - first.time.nanoseconds);
                taken = player.popQueued().?;
            }
            if (player.queue_count == 0) {
                if (player.is_drained) {
                    is_at_end = place.nanoseconds >= player.endOf(taken orelse player.shown).nanoseconds;
                } else player.is_starved = true;
            }
        }
        if (taken) |index| {
            if (player.shown) |old| player.slots[old].use = .free;
            player.slots[index].use = .shown;
            player.shown = index;
            player.stats.shown += 1;
        }
    }
    if (taken != null) player.room.signal(io);
    if (lateness) |late| {
        player.stats.late.nanoseconds += late.nanoseconds;
        if (late.nanoseconds > player.stats.late_max.nanoseconds) player.stats.late_max = late;
    }
    if (is_at_end) player.finish(now);
    return taken != null;
}

/// When the player next has something to show, on the window's clock, or
/// null when that is not after `now` or nothing says when: it does not
/// play, or it waits for the decoder, which then wakes the window.
pub fn nextDue(player: *Player, now: Io.Timestamp) ?Io.Timestamp {
    player.sync(now);
    if (player.task == null or player.state != .playing or player.awaits_picture) return null;
    // The output's first word wakes the window before this, if it comes.
    if (has_output and player.flow == .held) return player.hold_until;
    const place = place: {
        player.mutex.lockUncancelable(player.io);
        defer player.mutex.unlock(player.io);
        if (player.firstQueued()) |first| break :place first.time;
        if (player.is_drained) break :place player.endOf(player.shown);
        player.is_starved = true;
        return null;
    };
    // A clock that is about to take another rate is asked again then.
    const turns = player.turnDue();
    const shows = player.clock.timeOf(place);
    const due = if (shows != null and turns != null)
        (if (turns.?.nanoseconds < shows.?.nanoseconds) turns.? else shows.?)
    else
        shows orelse turns orelse return null;
    return if (due.nanoseconds > now.nanoseconds) due else null;
}

/// Waits until `count` pictures are decoded and wait in the queue, or the
/// source has no more. For a test, which has no loop to be woken.
pub fn waitQueued(player: *Player, count: usize) void {
    const io = player.io;
    player.mutex.lockUncancelable(io);
    defer player.mutex.unlock(io);
    while (player.queue_count < @min(count, queue_len) and !player.is_drained) player.arrived.waitUncancelable(io, &player.mutex);
}

/// The place where the video ends, when the picture in `slot` is its last:
/// the picture's time and the time it shows for, or the length of the
/// file when that is longer. With no picture, which is a file with only
/// sound, the length of the file.
fn endOf(player: *const Player, slot: ?u8) Io.Duration {
    const last = &player.slots[slot orelse return player.info.duration orelse .zero].picture;
    const end = last.time.nanoseconds + player.info.frame_duration.nanoseconds;
    return .fromNanoseconds(if (player.info.duration) |whole| @max(end, whole.nanoseconds) else end);
}

/// What the player does at the end of its file.
fn finish(player: *Player, now: Io.Timestamp) void {
    if (player.is_looping) {
        player.seek(.zero);
        player.sync(now);
        return;
    }
    player.clock.stop(now);
    player.state = .ended;
    player.stats.ends += 1;
    if (has_output) switch (player.flow) {
        .held, .flowing => {
            // No frame follows the end, so the output is told here.
            player.output.?.set(.ending);
            player.flow = .ending;
        },
        .stopped, .ending, .unheard => {},
    };
    const wake = player.wake orelse return;
    wake.post(player.io, player.view orelse return);
}

fn firstQueued(player: *const Player) ?*const Picture {
    if (player.queue_count == 0) return null;
    return &player.slots[player.queue[player.queue_start]].picture;
}

fn popQueued(player: *Player) ?u8 {
    if (player.queue_count == 0) return null;
    const index = player.queue[player.queue_start];
    player.queue_start = (player.queue_start + 1) % queue_len;
    player.queue_count -= 1;
    return index;
}

fn freeSlot(player: *const Player) ?u8 {
    for (player.slots, 0..) |slot, index| {
        if (slot.use == .free and slot.holds == 0) return @intCast(index);
    }
    return null;
}

/// The decoding task: takes pictures from the source into the queue while
/// it has room, and moves the source where a seek asks.
fn decode(player: *Player) Io.Cancelable!void {
    const io = player.io;
    const gpa = player.gpa;
    switch (player.source) {
        .made => {},
        .file => |*file| file.begin(gpa, player.target) catch |err| return player.fail(null, err),
    }
    // A picture that ends at or before this place came before the place
    // sought, and is dropped.
    var skip_to: Io.Duration = .zero;
    var stamp: u64 = 0;
    // The rate the source stretches its sound for.
    var stretch: f32 = 1;
    // Whether the source may have sound left that it stretches as its
    // `Sound` empties.
    var has_sound_left = false;
    while (true) {
        // An uncontended lock is no cancelation point, and a task with room
        // in its queue meets no other until the queue is full: after a seek,
        // that is every picture from the key frame on, which `destroy`
        // would wait for.
        try io.checkCancel();
        try player.mutex.lock(io);
        var tops_up = false;
        while (player.sought == null and player.stretch == stretch and (player.is_drained or player.queue_count == queue_len or player.freeSlot() == null)) {
            if (has_sound_left and player.is_heard) {
                player.room.waitTimeout(io, &player.mutex, .{ .duration = .{ .raw = top_up_period, .clock = .awake } }) catch |err| switch (err) {
                    error.Timeout => {
                        tops_up = true;
                        break;
                    },
                    error.Canceled => {
                        player.mutex.unlock(io);
                        return error.Canceled;
                    },
                };
            } else player.room.wait(io, &player.mutex) catch |err| {
                player.mutex.unlock(io);
                return err;
            };
        }
        if (player.sought) |place| {
            player.sought = null;
            const retarget = player.retarget;
            player.retarget = null;
            player.mutex.unlock(io);
            if (retarget) |target| {
                player.target = target;
                switch (player.source) {
                    .made => {},
                    .file => |*file| file.begin(gpa, target) catch |err| return player.fail(null, err),
                }
            }
            switch (player.source) {
                .made => |*made| made.seek(place),
                .file => |*file| file.seek(place) catch |err| return player.fail(null, err),
            }
            skip_to = place;
            has_sound_left = player.topsUp();
            continue;
        }
        if (player.stretch != stretch) {
            stretch = player.stretch;
            player.mutex.unlock(io);
            switch (player.source) {
                .made => {},
                .file => |*file| file.setRate(gpa, stretch) catch |err| return player.fail(null, err),
            }
            has_sound_left = player.topsUp();
            continue;
        }
        if (tops_up) {
            player.mutex.unlock(io);
            has_sound_left = switch (player.source) {
                .made => false,
                .file => |*file| file.topUp(gpa) catch |err| return player.fail(null, err),
            };
            continue;
        }
        const index = player.freeSlot().?;
        const slot = &player.slots[index];
        slot.use = .filling;
        const serial = player.serial;
        player.mutex.unlock(io);

        stamp += 1;
        slot.picture.stamp = (@as(u64, index) << 56) | stamp;
        const has_picture = switch (player.source) {
            .made => |*made| made.next(gpa, &slot.picture, player.target.format),
            .file => |*file| file.next(gpa, &slot.picture, player.target),
        } catch |err| return player.fail(index, err);
        has_sound_left = player.topsUp();

        var wakes = false;
        {
            player.mutex.lockUncancelable(io);
            defer player.mutex.unlock(io);
            if (player.serial != serial) {
                // A seek came while it decoded.
                slot.use = .free;
            } else if (!has_picture) {
                slot.use = .free;
                player.is_drained = true;
                wakes = player.is_starved;
            } else if (slot.picture.time.nanoseconds + player.info.frame_duration.nanoseconds <= skip_to.nanoseconds) {
                slot.use = .free;
            } else {
                slot.use = .queued;
                player.queue[(player.queue_start + player.queue_count) % queue_len] = index;
                player.queue_count += 1;
                player.decoded += 1;
                wakes = player.is_starved;
            }
            if (wakes) player.is_starved = false;
        }
        player.arrived.broadcast(io);
        if (wakes) if (player.wake) |wake| wake.post(io, Table.token);
    }
}

/// Whether the source brings its sound up between its pictures, by
/// `File.topUp`: a file whose sound is stretched, and a file whose sound
/// has no pictures beside it to decode it by. The decoding task asks.
fn topsUp(player: *const Player) bool {
    return switch (player.source) {
        .made => false,
        .file => |*file| file.topsUp(),
    };
}

/// Ends the decoding task when the source failed with `err` while it
/// filled `slot`: the video ends where it is.
fn fail(player: *Player, slot: ?u8, err: anyerror) Io.Cancelable!void {
    if (err == error.Canceled) return error.Canceled;
    const io = player.io;
    log.err("a video stopped: {t}", .{err});
    {
        player.mutex.lockUncancelable(io);
        defer player.mutex.unlock(io);
        if (slot) |index| player.slots[index].use = .free;
        player.failure = err;
        player.is_drained = true;
        player.is_starved = false;
    }
    player.arrived.broadcast(io);
    if (player.wake) |wake| wake.post(io, Table.token);
}

/// What stands in for the system's output in a test build, where nothing
/// plays: it keeps what the player told it. A sound whose label names a
/// daemon finds none there.
const StandIn = struct {
    gpa: Allocator,
    mode: Mode = .silent,
    /// How often it was told to drop what it held.
    flushes: u32 = 0,
    /// A test sets this, as a daemon that goes away would.
    is_lost: bool = false,

    const Mode = enum { silent, playing, ending };

    fn create(gpa: Allocator, _: Io, _: *Sound, label: Sound.Label) error{ OutOfMemory, ConnectionRefused }!*StandIn {
        if (label.remote != null) return error.ConnectionRefused;
        const output = try gpa.create(StandIn);
        output.* = .{ .gpa = gpa };
        return output;
    }

    fn destroy(output: *StandIn) void {
        output.gpa.destroy(output);
    }

    fn set(output: *StandIn, mode: Mode) void {
        output.mode = mode;
    }

    fn flush(output: *StandIn) void {
        output.flushes += 1;
    }

    fn isLost(output: *const StandIn) bool {
        return output.is_lost;
    }
};

const testing = std.testing;

fn at(milliseconds: i64) Io.Timestamp {
    return .fromNanoseconds(milliseconds * std.time.ns_per_ms);
}

test "a matrix turns narrow-range BT.709 white, black and red into themselves" {
    const m = (Color{ .space = .bt709 }).matrix();
    const cases = [_]struct { yuv: [3]f32, rgb: [3]f32 }{
        .{ .yuv = .{ 235, 128, 128 }, .rgb = .{ 1, 1, 1 } },
        .{ .yuv = .{ 16, 128, 128 }, .rgb = .{ 0, 0, 0 } },
        // Red in BT.709: luma 63, blue difference 102, red difference 240.
        .{ .yuv = .{ 63, 102, 240 }, .rgb = .{ 1, 0, 0 } },
    };
    for (cases) |case| {
        for (0..3) |channel| {
            var value = m.offset[channel];
            for (0..3) |column| value += m.columns[column][channel] * case.yuv[column] / 255;
            try testing.expectApproxEqAbs(case.rgb[channel], value, 0.01);
        }
    }
}

test "a player shows each picture when its time comes and drops the ones a late frame missed" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 10 });
    defer player.destroy();
    try testing.expectEqual(null, player.showing());

    // Nothing is decoded before a renderer draws it.
    try testing.expect(!player.step(at(0)));
    player.begin(.{});
    player.waitQueued(queue_len);

    // Paused, it shows the first picture and no other.
    try testing.expect(player.step(at(0)));
    try testing.expectEqual(Io.Duration.zero, player.showing().?.time);
    player.waitQueued(queue_len);
    try testing.expect(!player.step(at(1000)));
    try testing.expectEqual(null, player.nextDue(at(1000)));

    player.play();
    try testing.expect(!player.step(at(1000)));
    try testing.expectEqual(at(1040), player.nextDue(at(1000)).?);
    try testing.expect(player.step(at(1040)));
    try testing.expectEqual(Io.Duration.fromMilliseconds(40), player.showing().?.time);

    // A frame that comes late shows the picture of its time, and the one
    // between is dropped.
    player.waitQueued(queue_len);
    try testing.expect(player.step(at(1125)));
    try testing.expectEqual(Io.Duration.fromMilliseconds(120), player.showing().?.time);
    try testing.expectEqual(1, player.stats.dropped);
    try testing.expectEqual(Io.Duration.fromMilliseconds(125), player.position());
}

test "a seek shows the picture at the place sought, also while paused" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 10 });
    defer player.destroy();
    player.begin(.{});
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));

    player.seek(.fromMilliseconds(250));
    try testing.expectEqual(Io.Duration.fromMilliseconds(250), player.position());
    player.waitQueued(1);
    try testing.expect(player.step(at(5)));
    try testing.expectEqual(Io.Duration.fromMilliseconds(240), player.showing().?.time);
    try testing.expectEqual(.paused, player.state);
    // It stays there.
    player.waitQueued(queue_len);
    try testing.expect(!player.step(at(900)));
    try testing.expectEqual(Io.Duration.fromMilliseconds(250), player.position());
}

test "a renderer that takes the window over gets pictures in its own format from the place the player is at" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 10 });
    defer player.destroy();
    player.begin(.{ .format = .rgba });
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));
    player.play();
    try testing.expect(!player.step(at(0)));
    player.waitQueued(queue_len);
    try testing.expect(player.step(at(120)));
    try testing.expectEqual(Io.Duration.fromMilliseconds(120), player.showing().?.time);
    try testing.expectEqual(.rgba, player.showing().?.format);

    // The same target again changes nothing.
    player.waitQueued(queue_len);
    const decoded = player.decoded;
    player.begin(.{ .format = .rgba });
    player.waitQueued(queue_len);
    try testing.expectEqual(decoded, player.decoded);

    player.begin(.{ .format = .planes });
    // Until the first picture for the new renderer, the old one shows.
    try testing.expectEqual(.rgba, player.showing().?.format);
    player.waitQueued(1);
    try testing.expect(player.step(at(125)));
    try testing.expectEqual(.planes, player.showing().?.format);
    try testing.expectEqual(Io.Duration.fromMilliseconds(120), player.showing().?.time);
    try testing.expectEqual(.playing, player.state);
    player.waitQueued(1);
    try testing.expect(player.step(at(165)));
    try testing.expectEqual(Io.Duration.fromMilliseconds(160), player.showing().?.time);
}

test "a player ends once at the end of its file, and one that loops starts again" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 3 });
    defer player.destroy();
    player.begin(.{});
    player.play();
    var now: i64 = 0;
    while (now <= 200) : (now += 20) {
        player.waitQueued(1);
        _ = player.step(at(now));
    }
    try testing.expectEqual(.ended, player.state);
    try testing.expectEqual(1, player.stats.ends);
    try testing.expectEqual(Io.Duration.fromMilliseconds(80), player.showing().?.time);
    try testing.expectEqual(Io.Duration.fromMilliseconds(120), player.position());
    try testing.expectEqual(null, player.nextDue(at(now)));

    // Played again, it starts from the first picture.
    player.setLooping(true);
    player.play();
    player.waitQueued(1);
    try testing.expect(player.step(at(now)));
    try testing.expectEqual(Io.Duration.zero, player.showing().?.time);
    // And at the end it goes round.
    var turns: usize = 0;
    while (turns < 12) : (turns += 1) {
        now += 20;
        player.waitQueued(1);
        _ = player.step(at(now));
    }
    try testing.expectEqual(.playing, player.state);
    try testing.expectEqual(1, player.stats.ends);
}

fn ignore(_: *Wake, _: Io) void {}

/// The tokens posted to `queue` since the last call.
fn drained(queue: *Wake, buffer: *[Wake.capacity]Wake.Token) []const Wake.Token {
    return queue.drain(testing.io, buffer).tokens;
}

/// A second of a one-channel sound at 1000 moments a second, each sample
/// the place of its moment in milliseconds.
fn places(from: usize) [1000]f32 {
    var samples: [1000]f32 = undefined;
    for (&samples, from..) |*sample, place| sample.* = @floatFromInt(place);
    return samples;
}

test "a player's pictures wait for the first word of its sound, and its clock follows the sound from then on" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    player.sound = sound;
    var queue: Wake = .init(ignore);
    player.wake = &queue;
    var tokens: [Wake.capacity]Wake.Token = undefined;
    player.begin(.{});
    player.play();
    player.waitQueued(1);
    // Until the picture of its place shows, a player has no output.
    try testing.expect(player.step(at(0)));
    try testing.expectEqual(null, player.output);
    // The frame asks when the next picture is due. The sound flows from
    // then on, and the pictures wait for the output's word of it.
    try testing.expectEqual(at(200), player.nextDue(at(0)).?);
    try testing.expectEqual(.held, player.flow);
    try testing.expectEqual(.playing, player.output.?.mode);
    player.waitQueued(queue_len);
    try testing.expect(!player.step(at(50)));
    try testing.expectEqual(0, player.position().toMilliseconds());
    // What the decoder posted for its pictures is not the sound's.
    _ = drained(&queue, &tokens);

    // The decoder wrote a second of sound, and the output took the first
    // 100 ms and says that the speaker plays their start at 60 ms: the
    // output runs 60 ms behind the window's clock. Its word wakes the
    // window, and no view.
    sound.write(io, .zero, &places(0));
    var out: [100]f32 = undefined;
    const taken = sound.read(io, &out);
    try testing.expectEqual(100, taken.moments);
    sound.noteHeard(io, taken.serial, taken.place, at(60));
    try testing.expectEqualSlices(Wake.Token, &.{Table.token}, drained(&queue, &tokens));

    // At 100 ms the window's own clock would show the picture of 80 ms.
    // The sound is at 40 ms, and so is the picture.
    _ = player.step(at(100));
    try testing.expectEqual(.flowing, player.flow);
    try testing.expectEqual(40, player.position().toMilliseconds());
    try testing.expectEqual(40, player.showing().?.time.toMilliseconds());
    // A later word moves the clock and wakes nothing.
    try testing.expectEqual(null, sound.waker);
    const next = sound.read(io, &out);
    sound.noteHeard(io, next.serial, next.place, at(165));
    _ = player.step(at(170));
    try testing.expectEqual(105, player.position().toMilliseconds());
}

test "pictures go on by the window's clock when the output says nothing within the limit" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    player.sound = sound;
    player.begin(.{});
    player.play();
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));
    try testing.expectEqual(at(200), player.nextDue(at(0)).?);
    player.waitQueued(queue_len);
    try testing.expect(!player.step(at(199)));
    try testing.expectEqual(0, player.position().toMilliseconds());

    try testing.expect(!player.step(at(200)));
    try testing.expectEqual(.flowing, player.flow);
    try testing.expectEqual(at(240), player.nextDue(at(200)).?);
    try testing.expect(player.step(at(240)));
    try testing.expectEqual(40, player.showing().?.time.toMilliseconds());

    // The output speaks at last, and the clock steps to the sound.
    sound.write(io, .zero, &places(0));
    var out: [100]f32 = undefined;
    const taken = sound.read(io, &out);
    sound.noteHeard(io, taken.serial, taken.place, at(250));
    _ = player.step(at(260));
    try testing.expectEqual(10, player.position().toMilliseconds());
}

test "a player gives its output sound while it plays, none while it is paused, and the sound of the place after a seek" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    player.sound = sound;
    player.begin(.{});
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));
    sound.write(io, .zero, &places(0));
    var out: [50]f32 = undefined;

    // A player that shows its first picture and never played has no
    // output, and its sound stays in the ring.
    try testing.expectEqual(null, player.nextDue(at(0)));
    try testing.expectEqual(null, player.output);
    try testing.expectEqual(0, sound.read(io, &out).moments);

    player.play();
    _ = player.nextDue(at(0));
    const output = player.output.?;
    try testing.expectEqual(.playing, output.mode);
    var taken = sound.read(io, &out);
    try testing.expectEqual(50, taken.moments);
    try testing.expectEqual(0, out[0]);
    sound.noteHeard(io, taken.serial, taken.place, at(10));
    _ = player.step(at(20));
    try testing.expectEqual(10, player.position().toMilliseconds());

    // Paused, the output asks for nothing, gets nothing, and keeps what
    // it took.
    player.pause();
    try testing.expectEqual(null, player.nextDue(at(30)));
    try testing.expectEqual(.silent, output.mode);
    try testing.expectEqual(0, sound.read(io, &out).moments);
    try testing.expectEqual(20, player.position().toMilliseconds());

    // Played again, the sound goes on after what the output took, and the
    // output drops nothing.
    player.play();
    try testing.expectEqual(at(700), player.nextDue(at(500)).?);
    try testing.expectEqual(.playing, output.mode);
    try testing.expectEqual(0, output.flushes);
    taken = sound.read(io, &out);
    try testing.expectEqual(50, taken.place.toMilliseconds());
    try testing.expectEqual(50, out[0]);
    sound.noteHeard(io, taken.serial, taken.place, at(510));
    player.waitQueued(queue_len);
    _ = player.step(at(520));
    try testing.expectEqual(60, player.position().toMilliseconds());

    // A seek: the output gets nothing until the picture of the place
    // shows, and word of the sound from before moves no clock.
    player.seek(.fromMilliseconds(1000));
    try testing.expectEqual(0, sound.read(io, &out).moments);
    sound.noteHeard(io, taken.serial, .fromMilliseconds(100), at(525));
    try testing.expectEqual(null, player.nextDue(at(530)));
    try testing.expectEqual(.silent, output.mode);
    try testing.expectEqual(1000, player.position().toMilliseconds());
    // The decoder starts at the key frame before the place.
    sound.write(io, .fromMilliseconds(990), &places(990));
    player.waitQueued(1);
    try testing.expect(player.step(at(540)));
    try testing.expectEqual(1000, player.showing().?.time.toMilliseconds());
    // The sound flows again from where the clock is by then, and the
    // output drops what it held of the place left.
    _ = player.nextDue(at(540));
    try testing.expectEqual(.playing, output.mode);
    try testing.expectEqual(1, output.flushes);
    taken = sound.read(io, &out);
    try testing.expectEqual(1010, taken.place.toMilliseconds());
    try testing.expectEqual(1010, out[0]);
    sound.noteHeard(io, taken.serial, taken.place, at(545));
    _ = player.step(at(550));
    try testing.expectEqual(1015, player.position().toMilliseconds());

    // At a rate at which no sound plays the sound stops and the pictures
    // go by the window's clock, and at the file's rate again the sound
    // starts where the pictures have gone to.
    player.setRate(8);
    player.waitQueued(queue_len);
    try testing.expect(player.nextDue(at(560)) != null);
    try testing.expectEqual(.silent, output.mode);
    try testing.expectEqual(0, sound.read(io, &out).moments);
    try testing.expectEqual(1025, player.position().toMilliseconds());
    player.setRate(1);
    _ = player.nextDue(at(600));
    try testing.expectEqual(.playing, output.mode);
    try testing.expectEqual(2, output.flushes);
    taken = sound.read(io, &out);
    try testing.expectEqual(1345, taken.place.toMilliseconds());
}

/// Half a second of a one-channel sound at 1000 moments a second that was
/// stretched to play at the rate `stretch`, each sample the place in the
/// file, in milliseconds, that its moment stands for.
fn stretchedPlaces(from: f32, stretch: f32) [500]f32 {
    var samples: [500]f32 = undefined;
    for (&samples, 0..) |*sample, moment| sample.* = from + @as(f32, @floatFromInt(moment)) * stretch;
    return samples;
}

test "a player's sound flows at twice and at half the file's rate, and its clock follows the sound at that rate" {
    const io = testing.io;
    for ([_]f32{ 2, 0.5 }) |pace| {
        const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
        defer player.destroy();
        const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
        defer sound.destroy(testing.allocator);
        player.sound = sound;
        player.setRate(pace);
        try testing.expectEqual(pace, player.rate());
        player.begin(.{});
        player.play();
        player.waitQueued(1);
        try testing.expect(player.step(at(0)));
        _ = player.nextDue(at(0));
        const output = player.output.?;
        try testing.expectEqual(.playing, output.mode);
        try testing.expectEqual(.held, player.flow);

        // The decoder wrote half a second of sound, stretched for the
        // rate. The output took a tenth of a second of it, which stands
        // for a tenth of a second of the file times the rate, and says
        // that the speaker plays its start at 60 ms.
        sound.writeStretched(io, .zero, pace, &stretchedPlaces(0, pace));
        var out: [100]f32 = undefined;
        var taken = sound.read(io, &out);
        try testing.expectEqual(100, taken.moments);
        try testing.expectEqual(Io.Duration.zero, taken.place);
        try testing.expectEqual(50 * pace, out[50]);
        sound.noteHeard(io, taken.serial, taken.place, at(60));

        // At 100 ms the sound has played for 40 ms, and the file is that
        // times the rate on. So is the picture.
        player.waitQueued(queue_len);
        _ = player.step(at(100));
        try testing.expectEqual(.flowing, player.flow);
        try testing.expectEqual(pace, player.clock.rate);
        try testing.expectEqual(@as(i64, @intFromFloat(40 * pace)), player.position().toMilliseconds());
        try testing.expectEqual(@as(i64, if (pace == 2) 80 else 0), player.showing().?.time.toMilliseconds());

        // The next read starts at the place in the file where the first
        // ended, and a word of it moves the clock at the rate too.
        taken = sound.read(io, &out);
        try testing.expectEqual(@as(i64, @intFromFloat(100 * pace)), taken.place.toMilliseconds());
        try testing.expectEqual(100 * pace, out[0]);
        sound.noteHeard(io, taken.serial, taken.place, at(165));
        player.waitQueued(queue_len);
        _ = player.step(at(170));
        try testing.expectEqual(@as(i64, @intFromFloat(105 * pace)), player.position().toMilliseconds());
        try testing.expectEqual(0, output.flushes);
        try testing.expectEqual(0, player.stats.turns);
    }
}

test "a rate set while a player plays is heard and seen once the sound decoded before it has played" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    player.sound = sound;
    player.begin(.{});
    player.play();
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));
    _ = player.nextDue(at(0));
    const output = player.output.?;
    // A fifth of a second of sound is decoded at the file's own rate.
    sound.write(io, .zero, places(0)[0..200]);
    var out: [150]f32 = undefined;
    var taken = sound.read(io, out[0..100]);
    sound.noteHeard(io, taken.serial, taken.place, at(10));
    _ = player.step(at(20));
    try testing.expectEqual(10, player.position().toMilliseconds());

    // The app sets twice the rate. The player says so at once, the output
    // plays on, and the clock keeps the rate of the sound at the speaker.
    player.setRate(2);
    try testing.expectEqual(2, player.rate());
    _ = player.step(at(40));
    try testing.expectEqual(.playing, output.mode);
    try testing.expectEqual(1, player.clock.rate);
    try testing.expectEqual(30, player.position().toMilliseconds());

    // The decoder stretches what it decodes from then on, which follows
    // the plain sound in the file. The output takes the rest of the plain
    // sound and the first of the stretched in one read, and says when the
    // start of what it took is heard: 100 ms of the file at 110 ms.
    sound.writeStretched(io, .fromMilliseconds(200), 2, &stretchedPlaces(200, 2));
    taken = sound.read(io, &out);
    try testing.expectEqual(150, taken.moments);
    try testing.expectEqual(100, taken.place.toMilliseconds());
    try testing.expectEqualSlices(f32, &.{ 199, 200, 202 }, out[99..102]);
    sound.noteHeard(io, taken.serial, taken.place, at(110));

    // So the stretched sound starts at 210 ms. Until then the clock runs
    // at the file's rate, with the sound.
    player.waitQueued(queue_len);
    _ = player.step(at(120));
    try testing.expectEqual(1, player.clock.rate);
    try testing.expectEqual(110, player.position().toMilliseconds());
    player.waitQueued(queue_len);
    _ = player.step(at(200));
    try testing.expectEqual(190, player.position().toMilliseconds());
    try testing.expectEqual(0, player.stats.turns);
    // A frame is due at the turn, whatever picture is due after it.
    try testing.expect(player.nextDue(at(200)).?.nanoseconds <= at(210).nanoseconds);

    // From 210 ms on it runs twice as fast, from the place where the
    // stretched sound starts: 200 ms of the file.
    player.waitQueued(queue_len);
    _ = player.step(at(220));
    try testing.expectEqual(2, player.clock.rate);
    try testing.expectEqual(220, player.position().toMilliseconds());
    try testing.expectEqual(1, player.stats.turns);
    try testing.expectEqual(Io.Duration.zero, player.stats.turned_max);

    // A word of the stretched sound moves the clock as before.
    taken = sound.read(io, out[0..100]);
    try testing.expectEqual(300, taken.place.toMilliseconds());
    sound.noteHeard(io, taken.serial, taken.place, at(260));
    player.waitQueued(queue_len);
    _ = player.step(at(270));
    try testing.expectEqual(320, player.position().toMilliseconds());
    // Nothing of the sound was dropped, and the output never stopped.
    try testing.expectEqual(0, output.flushes);
    try testing.expectEqual(.playing, output.mode);
    try testing.expectEqual(0, sound.dropped);
}

test "a seek at another rate gives the output the sound of the place sought, stretched, and the clock goes on at the rate" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    player.sound = sound;
    player.setRate(2);
    player.begin(.{});
    player.play();
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));
    _ = player.nextDue(at(0));
    const output = player.output.?;
    sound.writeStretched(io, .zero, 2, &stretchedPlaces(0, 2));
    var out: [50]f32 = undefined;
    var taken = sound.read(io, &out);
    sound.noteHeard(io, taken.serial, taken.place, at(10));
    _ = player.step(at(20));
    try testing.expectEqual(20, player.position().toMilliseconds());

    // The seek stops the sound until the picture of the place shows.
    player.seek(.fromMilliseconds(1000));
    try testing.expectEqual(0, sound.read(io, &out).moments);
    try testing.expectEqual(null, player.nextDue(at(30)));
    try testing.expectEqual(.silent, output.mode);
    try testing.expectEqual(1000, player.position().toMilliseconds());
    // The decoder starts at the key frame before the place, and the sound
    // from before the place is left out: 10 ms of the file, which are 5
    // moments at twice the rate.
    sound.writeStretched(io, .fromMilliseconds(990), 2, &stretchedPlaces(990, 2));
    player.waitQueued(1);
    try testing.expect(player.step(at(40)));
    try testing.expectEqual(1000, player.showing().?.time.toMilliseconds());
    // The sound flows again from where the clock is by then, which went
    // on at twice the rate while the picture was sought, and the output
    // drops what it held of the place left.
    _ = player.nextDue(at(40));
    try testing.expectEqual(.playing, output.mode);
    try testing.expectEqual(1, output.flushes);
    taken = sound.read(io, &out);
    try testing.expectEqual(1020, taken.place.toMilliseconds());
    try testing.expectEqual(1020, out[0]);
    sound.noteHeard(io, taken.serial, taken.place, at(45));
    _ = player.step(at(50));
    try testing.expectEqual(2, player.clock.rate);
    try testing.expectEqual(1030, player.position().toMilliseconds());
}

test "a player is silent under a quarter of the file's rate and over four times it, and plays its sound at both" {
    const io = testing.io;
    try testing.expect(Sound.isPlayable(0.25) and Sound.isPlayable(1) and Sound.isPlayable(4));
    try testing.expect(!Sound.isPlayable(0.2) and !Sound.isPlayable(4.5) and !Sound.isPlayable(0));
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    player.sound = sound;
    player.begin(.{});
    player.play();
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));
    var now: i64 = 0;
    for ([_]struct { rate: f32, sounds: bool }{
        .{ .rate = 4, .sounds = true },
        .{ .rate = 4.5, .sounds = false },
        .{ .rate = 0.25, .sounds = true },
        .{ .rate = 0.2, .sounds = false },
        .{ .rate = 1, .sounds = true },
        .{ .rate = 0, .sounds = false },
    }) |case| {
        errdefer std.debug.print("at a rate of {d}\n", .{case.rate});
        player.setRate(case.rate);
        now += 10;
        _ = player.nextDue(at(now));
        try testing.expectEqual(case.rate, player.rate());
        try testing.expectEqual(case.sounds, player.output.?.mode == .playing);
        try testing.expectEqual(case.sounds, player.flow == .held);
        // In silence the clock takes the rate at once, and the pictures
        // go by the window's clock.
        if (!case.sounds) try testing.expectEqual(case.rate, player.clock.rate);
        sound.writeStretched(io, player.position(), if (case.sounds) case.rate else 1, &.{ 1, 1, 1, 1 });
        var out: [2]f32 = undefined;
        try testing.expectEqual(@as(usize, if (case.sounds) 2 else 0), sound.read(io, &out).moments);
    }
    // At a rate of zero the picture holds.
    const held = player.position();
    _ = player.step(at(now + 500));
    try testing.expectEqual(held, player.position());
}

test "a clock whose sound says nothing more takes the rate the app set" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    player.sound = sound;
    player.begin(.{});
    player.play();
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));
    _ = player.nextDue(at(0));
    // The file's sound is a tenth of a second long, and the output has it.
    sound.write(io, .zero, places(0)[0..100]);
    sound.finish(io);
    var out: [100]f32 = undefined;
    const taken = sound.read(io, &out);
    sound.noteHeard(io, taken.serial, taken.place, at(10));
    _ = player.step(at(20));
    try testing.expectEqual(.flowing, player.flow);

    // No sound follows that could say the new rate. The clock waits for
    // it as long as the pictures wait for a first word, and no longer.
    player.setRate(2);
    player.waitQueued(queue_len);
    _ = player.step(at(100));
    try testing.expectEqual(1, player.clock.rate);
    try testing.expectEqual(90, player.position().toMilliseconds());
    // A frame is due by then, though no picture were.
    try testing.expect(player.nextDue(at(100)).?.nanoseconds <= at(220).nanoseconds);
    try testing.expectEqual(at(220), player.turnDue().?);
    player.waitQueued(queue_len);
    _ = player.step(at(220));
    try testing.expectEqual(2, player.clock.rate);
    try testing.expectEqual(210, player.position().toMilliseconds());
    player.waitQueued(queue_len);
    _ = player.step(at(240));
    try testing.expectEqual(250, player.position().toMilliseconds());
}

test "at its end a player lets the last of its sound out, and played again it starts the sound anew" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 3 });
    defer player.destroy();
    const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    player.sound = sound;
    player.begin(.{});
    player.play();
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));
    _ = player.nextDue(at(0));
    const output = player.output.?;
    sound.write(io, .zero, places(0)[0..120]);
    var out: [200]f32 = undefined;
    const taken = sound.read(io, out[0..40]);
    sound.noteHeard(io, taken.serial, taken.place, at(0));
    var now: i64 = 0;
    while (player.state != .ended) {
        now += 20;
        try testing.expect(now <= 200);
        player.waitQueued(1);
        _ = player.step(at(now));
    }
    try testing.expectEqual(120, now);
    // The output plays what is left and then falls silent by itself.
    try testing.expectEqual(.ending, output.mode);
    try testing.expectEqual(null, player.nextDue(at(130)));
    try testing.expectEqual(.ending, output.mode);
    try testing.expectEqual(80, sound.read(io, &out).moments);
    try testing.expectEqual(40, out[0]);

    // Played again, it starts from the first picture, and the output
    // drops what it held of the end.
    player.play();
    try testing.expectEqual(null, player.nextDue(at(300)));
    try testing.expectEqual(.silent, output.mode);
    sound.write(io, .zero, places(0)[0..120]);
    player.waitQueued(1);
    try testing.expect(player.step(at(310)));
    _ = player.nextDue(at(310));
    try testing.expectEqual(.playing, output.mode);
    try testing.expectEqual(1, output.flushes);
    try testing.expectEqual(10, sound.read(io, &out).place.toMilliseconds());
}

test "a player with no sound daemon plays in silence by the window's clock and tells its view once" {
    const io = testing.io;
    // The player says in the log that it plays without its sound.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    // The stand-in has no daemon where a label names one.
    const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{ .remote = "nowhere" });
    defer sound.destroy(testing.allocator);
    player.sound = sound;
    var queue: Wake = .init(ignore);
    player.wake = &queue;
    const view: Wake.Token = @fromBackingInt(7);
    player.view = view;
    var tokens: [Wake.capacity]Wake.Token = undefined;
    player.begin(.{});
    player.play();
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));
    sound.write(io, .zero, &places(0));
    try testing.expectEqual(null, player.soundFailed());
    player.waitQueued(queue_len);
    // What the decoder posted for its pictures is not the sound's.
    _ = drained(&queue, &tokens);

    // No wait for a word that cannot come: the next picture is due by
    // the window's clock.
    try testing.expectEqual(at(40), player.nextDue(at(0)).?);
    try testing.expectEqual(error.ConnectionRefused, player.soundFailed().?);
    try testing.expectEqual(null, player.output);
    try testing.expectEqualSlices(Wake.Token, &.{view}, drained(&queue, &tokens));
    var out: [50]f32 = undefined;
    try testing.expectEqual(0, sound.read(io, &out).moments);
    player.waitQueued(queue_len);
    try testing.expect(player.step(at(40)));
    try testing.expectEqual(40, player.showing().?.time.toMilliseconds());
    // It asks no daemon again while it plays on, and wakes no view again
    // when the next play finds none either.
    _ = player.nextDue(at(50));
    player.pause();
    _ = player.nextDue(at(60));
    player.play();
    _ = player.nextDue(at(70));
    try testing.expectEqual(.unheard, player.flow);
    try testing.expectEqual(0, drained(&queue, &tokens).len);
}

test "a player whose sound daemon goes away plays on in silence, and tries the sound again at the next play" {
    const io = testing.io;
    // The player says in the log that it plays without its sound.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    player.sound = sound;
    var queue: Wake = .init(ignore);
    player.wake = &queue;
    const view: Wake.Token = @fromBackingInt(7);
    player.view = view;
    var tokens: [Wake.capacity]Wake.Token = undefined;
    player.begin(.{});
    player.play();
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));
    _ = player.nextDue(at(0));
    sound.write(io, .zero, &places(0));
    var out: [50]f32 = undefined;
    const taken = sound.read(io, &out);
    sound.noteHeard(io, taken.serial, taken.place, at(10));
    _ = player.step(at(20));
    try testing.expectEqual(.flowing, player.flow);
    // A step that found no picture queued has the decoder wake the window
    // when it queues the next, which it has done once the queue is full.
    // What the decoder posted for its pictures is not the sound's.
    player.waitQueued(queue_len);
    _ = drained(&queue, &tokens);

    player.output.?.is_lost = true;
    try testing.expect(player.step(at(50)));
    try testing.expectEqual(null, player.output);
    try testing.expectEqual(error.ConnectionLost, player.soundFailed().?);
    try testing.expectEqualSlices(Wake.Token, &.{view}, drained(&queue, &tokens));
    // The clock goes on from where the sound had put it.
    try testing.expectEqual(40, player.showing().?.time.toMilliseconds());
    try testing.expectEqual(0, sound.read(io, &out).moments);
    player.waitQueued(queue_len);
    try testing.expect(player.step(at(90)));
    try testing.expectEqual(80, player.showing().?.time.toMilliseconds());

    // The next play finds a daemon again.
    player.pause();
    _ = player.nextDue(at(100));
    player.play();
    _ = player.nextDue(at(110));
    try testing.expectEqual(.playing, player.output.?.mode);
    try testing.expectEqual(null, player.soundFailed());
}

test "a player's volume scales its sound and its mute silences it" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 }, .{});
    defer sound.destroy(testing.allocator);
    player.sound = sound;
    _ = sound.sync(io, true);
    const ones: [400]f32 = @splat(1);
    sound.write(io, .zero, &ones);
    var out: [100]f32 = undefined;

    _ = sound.read(io, &out);
    try testing.expectEqual(1, out[99]);
    // A change is spread over a hundredth of a second, here ten moments.
    player.setVolume(0.5);
    _ = sound.read(io, &out);
    try testing.expectApproxEqAbs(0.95, out[0], 0.001);
    try testing.expectApproxEqAbs(0.75, out[4], 0.001);
    try testing.expectApproxEqAbs(0.5, out[9], 0.001);
    try testing.expectEqual(0.5, out[99]);

    player.setMuted(true);
    try testing.expect(player.isMuted());
    try testing.expectEqual(0.5, player.volume());
    _ = sound.read(io, &out);
    try testing.expectApproxEqAbs(0.45, out[0], 0.001);
    try testing.expectApproxEqAbs(0, out[9], 0.001);
    try testing.expectEqual(0, out[99]);

    player.setMuted(false);
    player.setVolume(7);
    try testing.expectEqual(1, player.volume());
    _ = sound.read(io, &out);
    try testing.expectApproxEqAbs(0.1, out[0], 0.001);
    try testing.expectEqual(1, out[99]);
}

test "a rate plays the pictures faster" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    player.begin(.{});
    player.setRate(2);
    player.play();
    player.waitQueued(queue_len);
    _ = player.step(at(0));
    try testing.expectEqual(at(20), player.nextDue(at(0)).?);
    player.waitQueued(queue_len);
    try testing.expect(player.step(at(40)));
    try testing.expectEqual(Io.Duration.fromMilliseconds(80), player.showing().?.time);
}

test "a player far behind its clock goes on from the picture it has" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    player.begin(.{});
    player.play();
    player.waitQueued(queue_len);
    _ = player.step(at(0));
    // No frame for three seconds: the queue is as full as it was, and the
    // player decoded nothing meanwhile.
    player.waitQueued(queue_len);
    const decoded = player.decoded;
    try testing.expect(player.step(at(3000)));
    try testing.expectEqual(Io.Duration.fromMilliseconds(40), player.showing().?.time);
    try testing.expectEqual(1, player.stats.stalls);
    try testing.expectEqual(0, player.stats.dropped);
    try testing.expectEqual(queue_len + 1, decoded);
}
