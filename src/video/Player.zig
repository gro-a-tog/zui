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
//! The allocator must be threadsafe, since the decoding task allocates the
//! bytes of a slot, as `image.Store.load` asks for its loads.
//!
//! The queue and its locks follow std/Io.zig's `Queue`: a ring of a fixed
//! length behind an `Io.Mutex`, with an `Io.Condition` for the side that
//! waits. The task is an `Io.Future`, canceled when the player goes, as
//! std/Io.zig's `Future.cancel` describes. `create` and `destroy` are as
//! `std.heap.ArenaAllocator` and `std.Thread.Pool` name what allocates
//! itself.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const options = @import("video_options");
const Wake = @import("../input/Wake.zig");
const Clock = @import("Clock.zig");
const Made = @import("Made.zig");
const Sound = @import("Sound.zig");
const Table = @import("Table.zig");
const Player = @This();

const log = std.log.scoped(.video);

gpa: Allocator,
io: Io,
source: Source,
info: Info,

// What follows is the window thread's alone.

clock: Clock = .{},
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
/// Whether `destroy` was called while a renderer held a picture.
is_destroyed: bool = false,
/// Why the source stopped, when it failed.
failure: ?anyerror = null,
/// How many pictures the task decoded.
decoded: u64 = 0,
/// The window's queue of wakes, which the task posts to.
wake: ?*Wake = null,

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

/// Whether zui was built with `-Dvideo`, and a player can decode a file.
pub const has_files = options.enabled;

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
    /// The size of a picture as it is decoded, in texels.
    width: u32,
    height: u32,
    /// The quarter turns clockwise that show a picture upright, which a
    /// phone's file says.
    turns: u2 = 0,
    /// How long the video is, when the file says.
    duration: ?Io.Duration = null,
    /// How long one picture shows, by the file's frame rate.
    frame_duration: Io.Duration = .fromMilliseconds(40),
    /// Whether the file has sound.
    has_sound: bool = false,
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
    /// A byte of luma for each texel, row by row, and then a row of blue
    /// and red difference pairs for every two rows, a pair for every two
    /// texels.
    nv12,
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

    pub const Space = enum { bt601, bt709, bt2020 };

    /// The columns of the matrix that turns luma and the two color
    /// differences, each from 0 to 1 as a texture samples them, into red,
    /// green and blue, and the offset added after it.
    pub fn matrix(color: Color) struct { columns: [3][3]f32, offset: [3]f32 } {
        // The weights of red and blue in luma (ITU-R BT.601, BT.709 and
        // BT.2020).
        const kr: f32, const kb: f32 = switch (color.space) {
            .bt601 => .{ 0.299, 0.114 },
            .bt709 => .{ 0.2126, 0.0722 },
            .bt2020 => .{ 0.2627, 0.0593 },
        };
        const kg = 1 - kr - kb;
        // A sample of 8 bits spans 219 steps of luma from 16 and 224 of a
        // color difference around 128 in the narrow range.
        const luma_scale: f32 = if (color.is_full_range) 1 else 255.0 / 219.0;
        const chroma_scale: f32 = if (color.is_full_range) 1 else 255.0 / 224.0;
        const luma_floor: f32 = if (color.is_full_range) 0 else 16.0 / 255.0;
        const middle: f32 = 128.0 / 255.0;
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
    /// What a picture decoded in memory is stored as.
    format: Format = .rgba,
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

    /// The luma of an `nv12` picture.
    pub fn luma(picture: *const Picture) []const u8 {
        return picture.bytes[0 .. @as(usize, picture.width) * picture.height];
    }

    /// The color difference pairs of an `nv12` picture, `chromaSize` of
    /// them.
    pub fn chroma(picture: *const Picture) []const u8 {
        return picture.bytes[@as(usize, picture.width) * picture.height ..];
    }

    /// How many pairs of color differences an `nv12` picture has across
    /// and down.
    pub fn chromaSize(picture: *const Picture) [2]u32 {
        return .{ (picture.width + 1) / 2, (picture.height + 1) / 2 };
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
/// forward.
pub fn openReader(gpa: Allocator, io: Io, reader: *Io.Reader, file_options: File.Options) OpenError!*Player {
    if (!has_files) @compileError("a player of a file needs zui built with -Dvideo");
    var file = try File.openReader(gpa, io, reader, file_options);
    errdefer file.deinit(gpa);
    const player = try create(gpa, io, .{ .file = file });
    player.sound = file.sound;
    return player;
}

/// Stops the decoding and frees the player and its pictures. The window
/// that showed it draws nothing in its place from then on.
pub fn destroy(player: *Player) void {
    if (player.attachment) |attachment| attachment.table.detach(player);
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

fn free(player: *Player) void {
    const gpa = player.gpa;
    if (player.task) |*task| {
        // A source that failed has returned already, and the cancel gives
        // back what it returned.
        _ = task.cancel(player.io) catch {};
    }
    for (&player.slots) |*slot| slot.picture.deinit(gpa);
    switch (player.source) {
        .made => {},
        .file => |*file| file.deinit(gpa),
    }
    gpa.destroy(player);
}

/// The size its picture shows at, in logical pixels: its pictures' size,
/// turned as the file says.
pub fn size(player: *const Player) [2]u32 {
    return if (player.info.turns % 2 == 1) .{ player.info.height, player.info.width } else .{ player.info.width, player.info.height };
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
    // reads nothing until the picture at the place sought shows.
    if (player.sound) |sound| sound.reset(io, to);
    player.wanted_place = to;
    player.awaits_picture = true;
    if (player.state == .ended) player.state = .paused;
}

/// Plays `seconds` of the file in each second: 1 as the file says, 2
/// twice as fast, and 0 holds the picture while the player counts as
/// playing.
pub fn setRate(player: *Player, seconds: f32) void {
    player.wanted_rate = @max(seconds, 0);
}

/// Whether the video starts again when it reaches the end, and the view
/// then hears no end.
pub fn setLooping(player: *Player, is_looping: bool) void {
    player.is_looping = is_looping;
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

/// The rate it plays at.
pub fn rate(player: *const Player) f32 {
    return player.wanted_rate orelse player.clock.rate;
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
/// player. A player that was destroyed while a picture of its was held is
/// freed by the release of the last.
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
/// `now` on the window's clock. A player whose sound an output plays then
/// puts the clock where the output said the sound is, so the sound is the
/// master and the pictures follow it. Sound flows only while the player
/// plays at the file's own rate and shows the picture of its place.
pub fn sync(player: *Player, now: Io.Timestamp) void {
    player.now = now;
    if (player.wanted_place) |place| {
        player.clock.set(place, now);
        player.wanted_place = null;
    }
    if (player.wanted_rate) |wanted| {
        player.clock.setRate(wanted, now);
        player.wanted_rate = null;
    }
    if (player.state == .playing) player.clock.start(now) else if (player.clock.isRunning()) player.clock.stop(now);
    const sound = player.sound orelse return;
    const is_flowing = player.state == .playing and !player.awaits_picture and player.clock.rate == 1;
    const heard = sound.sync(player.io, is_flowing) orelse return;
    if (is_flowing) player.clock.follow(heard.place, heard.at, now);
}

/// Shows the picture whose time has come at `now`, on the window's clock,
/// and returns whether the picture changed. At the end of the file it
/// starts again when it loops, and otherwise ends and wakes its view.
pub fn step(player: *Player, now: Io.Timestamp) bool {
    player.sync(now);
    if (player.task == null) return false;
    const io = player.io;
    var taken: ?u8 = null;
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
    if (is_at_end) player.finish(now);
    return taken != null;
}

/// When the player next has something to show, on the window's clock, or
/// null when that is not after `now` or nothing says when: it does not
/// play, or it waits for the decoder, which then wakes the window.
pub fn nextDue(player: *Player, now: Io.Timestamp) ?Io.Timestamp {
    player.sync(now);
    if (player.task == null or player.state != .playing or player.awaits_picture) return null;
    const place = place: {
        player.mutex.lockUncancelable(player.io);
        defer player.mutex.unlock(player.io);
        if (player.firstQueued()) |first| break :place first.time;
        if (player.is_drained) break :place player.endOf(player.shown);
        player.is_starved = true;
        return null;
    };
    const due = player.clock.timeOf(place) orelse return null;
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
/// the picture's time and the time it shows for. With no picture, the
/// start.
fn endOf(player: *const Player, slot: ?u8) Io.Duration {
    const last = &player.slots[slot orelse return .zero].picture;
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
    while (true) {
        try player.mutex.lock(io);
        while (player.sought == null and (player.is_drained or player.queue_count == queue_len or player.freeSlot() == null)) {
            player.room.wait(io, &player.mutex) catch |err| {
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

    player.begin(.{ .format = .nv12 });
    // Until the first picture for the new renderer, the old one shows.
    try testing.expectEqual(.rgba, player.showing().?.format);
    player.waitQueued(1);
    try testing.expect(player.step(at(125)));
    try testing.expectEqual(.nv12, player.showing().?.format);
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

test "a player's clock follows the sound that its output played" {
    const io = testing.io;
    const player = try createMade(testing.allocator, io, .{ .width = 4, .height = 2, .count = 50 });
    defer player.destroy();
    const sound = try Sound.create(testing.allocator, .{ .sample_rate = 1000, .channel_count = 1 });
    defer sound.destroy(testing.allocator);
    player.sound = sound;
    player.begin(.{});
    player.play();
    player.waitQueued(1);
    try testing.expect(player.step(at(0)));
    try testing.expectEqual(0, player.showing().?.time.toMilliseconds());
    // The frame asks when the next picture is due, and the sound flows
    // from then on.
    _ = player.nextDue(at(0));

    // The decoder wrote 300 ms of sound, and the output took the first 100
    // and says that the speaker plays their start at 60 ms: the output
    // runs 60 ms behind the window's clock.
    const silence: [300]f32 = @splat(0);
    sound.write(io, .zero, &silence);
    var out: [100]f32 = undefined;
    const taken = sound.read(io, &out);
    try testing.expectEqual(100, taken.moments);
    sound.noteHeard(io, taken.serial, taken.place, at(60));

    // At 100 ms the window's own clock would show the picture of 80 ms.
    // The sound is at 40 ms, and so is the picture.
    player.waitQueued(queue_len);
    _ = player.step(at(100));
    try testing.expectEqual(40, player.position().toMilliseconds());
    try testing.expectEqual(40, player.showing().?.time.toMilliseconds());

    // A paused player gives its output no sound, and a seek keeps word of
    // the sound from before it away from the clock.
    player.pause();
    player.sync(at(120));
    try testing.expectEqual(0, sound.read(io, &out).moments);
    player.seek(.fromMilliseconds(1000));
    sound.noteHeard(io, taken.serial, .fromMilliseconds(100), at(130));
    player.play();
    player.sync(at(140));
    try testing.expectEqual(1000, player.position().toMilliseconds());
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
