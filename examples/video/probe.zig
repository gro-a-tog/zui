//! The mode `--probe` of `examples/video.zig`: says what zui's player
//! makes of a file, with no window and no sound output, for a script that
//! sets it beside another player (`.audit/probes/video-compat/run.py`).
//!
//! It opens the file as a player does, prints what the player knows of it
//! before a picture is decoded, decodes every picture through
//! `zui.video.Player.File`, prints the time of each, and writes the
//! pictures that show at the moments asked for as PPM files, at the size
//! the player shows them and turned upright, each drawn by the software
//! renderer's sampler. `--planes` decodes for a renderer that draws luma
//! and colour differences, as the Vulkan renderer does, and the sampler
//! then turns them into colours as that renderer's shader does.
//!
//! The lines it prints, each a name and its values:
//!
//!     file clip.mp4
//!     video h264 320x180 shows 320x180 turns 0 length 4000000 us each 40000 us
//!     track 0 aac 1 channels 48000 Hz language und title none default plays
//!     picture 0 at 0 us 320x180 rgba
//!     wrote 500 ms picture 12 to out/500.ppm
//!     pictures 100
//!     sound 191488 moments at 48000 Hz from 0 us
//!     failed InvalidData
//!
//! Its shape follows std's own tools, such as lib/compiler/Objdump.zig of
//! the installed Zig: a `main` that reads its arguments into an options
//! struct and prints through one buffered writer.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const Player = zui.video.Player;
const File = Player.File;
const Sampler = zui.video.Sampler;

pub const Options = struct {
    path: []const u8,
    /// Where the pictures go, or null to write none.
    out_dir: ?[]const u8 = null,
    /// The moments whose pictures are written, in milliseconds.
    moments: []const i64 = &.{},
    /// Whether the pictures are decoded as planes of luma and colour
    /// differences, and not as red, green and blue.
    planes: bool = false,
    /// Where the sound goes, as raw 32-bit floats of two channels at
    /// 48 kHz, or null to decode none.
    sound_path: ?[]const u8 = null,
    /// The sound track to play, or null for the one the player chooses.
    track: ?usize = null,
};

/// Reads the arguments after `--probe`.
pub fn parse(arena: Allocator, args: []const []const u8) Options {
    var options: Options = .{ .path = "" };
    for (args) |arg| {
        if (std.mem.cutPrefix(u8, arg, "--pictures=")) |dir| {
            options.out_dir = dir;
        } else if (std.mem.cutPrefix(u8, arg, "--at=")) |list| {
            var moments: std.ArrayList(i64) = .empty;
            var parts = std.mem.splitScalar(u8, list, ',');
            while (parts.next()) |part| {
                const moment = std.fmt.parseInt(i64, part, 10) catch std.process.fatal("{s} names no moment in milliseconds", .{part});
                moments.append(arena, moment) catch std.process.fatal("out of memory", .{});
            }
            options.moments = moments.items;
        } else if (std.mem.eql(u8, arg, "--planes")) {
            options.planes = true;
        } else if (std.mem.cutPrefix(u8, arg, "--sound-out=")) |path| {
            options.sound_path = path;
        } else if (std.mem.cutPrefix(u8, arg, "--track=")) |number| {
            options.track = std.fmt.parseInt(usize, number, 10) catch std.process.fatal("{s} names no track", .{arg});
        } else if (std.mem.startsWith(u8, arg, "--") or options.path.len != 0) {
            std.process.fatal("usage: --probe [--pictures=dir] [--at=ms,ms] [--planes] [--sound-out=file] [--track=number] file", .{});
        } else {
            options.path = arg;
        }
    }
    if (options.path.len == 0) std.process.fatal("--probe needs a file", .{});
    return options;
}

/// Probes the file of `options` and prints what it found. A file the
/// player refuses, or fails on while it plays, is a line and no error.
pub fn run(gpa: Allocator, io: Io, options: Options) !void {
    var buffer: [4096]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    const out = &stdout.interface;
    defer out.flush() catch {};
    try out.print("file {s}\n", .{Io.Dir.path.basename(options.path)});
    if (!zui.video.has_files) return out.writeAll("failed NoVideoSupport\n");
    play(gpa, io, options, out) catch |err| switch (err) {
        error.WriteFailed, error.OutOfMemory => |e| return e,
        else => |e| try out.print("failed {t}\n", .{e}),
    };
}

fn play(gpa: Allocator, io: Io, options: Options, out: *Io.Writer) !void {
    var file = try File.openPath(gpa, io, .cwd(), options.path, .{
        .decodes_on_gpu = false,
        .sound = if (options.sound_path != null) .{ .sample_rate = 48_000, .channel_count = 2 } else null,
        .track = options.track,
    });
    defer file.deinit(gpa);
    const info = file.info();
    const shown = shownSize(info);
    try out.print("video {s} {d}x{d} shows {d}x{d} turns {d} length {?d} us each {d} us\n", .{
        file.codec.name(),
        info.width,
        info.height,
        shown[0],
        shown[1],
        info.turns,
        if (info.duration) |length| length.toMicroseconds() else null,
        info.frame_duration.toMicroseconds(),
    });

    for (0..file.trackCount()) |index| {
        const track = file.track(index);
        try out.print("track {d} {s} {d} channels {d} Hz language {s} title {s}{s}{s}\n", .{
            index,
            track.codec,
            track.channel_count,
            track.sample_rate,
            track.language orelse "none",
            track.title orelse "none",
            if (track.is_default) " default" else "",
            if (file.chosenTrack() == index) " plays" else "",
        });
    }

    var sound_file: ?Io.File = null;
    defer if (sound_file) |opened| opened.close(io);
    var sound_buffer: [4096]u8 = undefined;
    var sound_writer: ?Io.File.Writer = null;
    if (options.sound_path) |path| {
        sound_file = try Io.Dir.cwd().createFile(io, path, .{});
        sound_writer = sound_file.?.writer(io, &sound_buffer);
    }
    var moments: u64 = 0;
    var first_sound: ?Io.Duration = null;
    if (file.sound) |sound| _ = sound.sync(io, true);

    const target: Player.Target = .{ .format = if (options.planes) .planes else .rgba, .is_deep = options.planes };
    try file.begin(gpa, target);
    var picture: Player.Picture = .{};
    defer picture.deinit(gpa);
    // The picture before the one being decoded, which shows until that
    // one's time.
    var held: Player.Picture = .{};
    defer held.deinit(gpa);
    var held_index: usize = 0;
    var next_moment: usize = 0;
    var count: usize = 0;
    var failure: ?anyerror = null;
    while (true) {
        const has_picture = file.next(gpa, &picture, target) catch |err| {
            failure = err;
            break;
        };
        if (file.sound) |sound| try drain(io, sound, if (sound_writer) |*writer| &writer.interface else null, &moments, &first_sound);
        if (!has_picture) break;
        try out.print("picture {d} at {d} us {d}x{d} {t}\n", .{ count, picture.time.toMicroseconds(), picture.width, picture.height, picture.format });
        // A moment before this picture's time shows the one before it,
        // and the first picture shows from the start.
        while (count != 0 and next_moment < options.moments.len and options.moments[next_moment] * std.time.us_per_ms < picture.time.toMicroseconds()) : (next_moment += 1) {
            try write(gpa, io, options, out, &held, held_index, info, options.moments[next_moment]);
        }
        std.mem.swap(Player.Picture, &picture, &held);
        held_index = count;
        count += 1;
    }
    if (count != 0) {
        while (next_moment < options.moments.len) : (next_moment += 1) {
            try write(gpa, io, options, out, &held, held_index, info, options.moments[next_moment]);
        }
    }
    // A file with no picture left brings its sound up by itself, as much
    // as a player's sound holds at a time.
    while (failure == null and file.topsUp()) {
        const has_more = file.topUp(gpa) catch |err| {
            failure = err;
            break;
        };
        try drain(io, file.sound.?, if (sound_writer) |*writer| &writer.interface else null, &moments, &first_sound);
        if (!has_more) break;
    }
    try out.print("pictures {d}\n", .{count});
    if (file.sound) |sound| {
        if (sound_writer) |*writer| try writer.interface.flush();
        try out.print("sound {d} moments at {d} Hz from {?d} us\n", .{ moments, sound.format.sample_rate, if (first_sound) |place| place.toMicroseconds() else null });
    }
    if (failure) |err| try out.print("failed {t}\n", .{err});
}

/// Takes what `sound` holds, writes it to `writer` when there is one, and
/// counts it.
fn drain(io: Io, sound: *zui.video.Sound, writer: ?*Io.Writer, moments: *u64, first: *?Io.Duration) !void {
    var samples: [4096]f32 = undefined;
    while (true) {
        const taken = sound.read(io, &samples);
        if (taken.moments == 0) return;
        if (first.* == null) first.* = taken.place;
        moments.* += taken.moments;
        if (writer) |to| {
            for (samples[0 .. taken.moments * sound.format.channel_count]) |sample| try to.writeInt(u32, @bitCast(sample), .little);
        }
    }
}

/// The size a player of a file with `info` shows its picture at.
fn shownSize(info: Player.Info) [2]u32 {
    const width, const height = info.shownSize();
    return if (info.turns % 2 == 1) .{ height, width } else .{ width, height };
}

/// Writes `picture`, which shows at `moment`, as the software renderer
/// draws it into a box of the size the player shows it at.
fn write(gpa: Allocator, io: Io, options: Options, out: *Io.Writer, picture: *const Player.Picture, index: usize, info: Player.Info, moment: i64) !void {
    const dir = options.out_dir orelse return;
    const width: usize, const height: usize = shownSize(info);
    var name_buffer: [Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&name_buffer, "{s}/{d}.ppm", .{ dir, moment });
    const sampler: Sampler = .whole(picture, info.turns);
    const bytes = try gpa.alloc(u8, width * height * 3);
    defer gpa.free(bytes);
    for (0..height) |y| {
        for (0..width) |x| {
            const at: @Vector(2, f32) = .{
                (@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(width)),
                (@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(height)),
            };
            const color: [4]f32 = sampler.colorAt(at);
            for (0..3) |channel| bytes[(y * width + x) * 3 + channel] = @intFromFloat(@round(std.math.clamp(color[channel], 0, 1) * 255));
        }
    }
    var file = try Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.writer(io, &buffer);
    try writer.interface.print("P6\n{d} {d}\n255\n", .{ width, height });
    try writer.interface.writeAll(bytes);
    try writer.interface.flush();
    try out.print("wrote {d} ms picture {d} to {s}\n", .{ moment, index, path });
}
