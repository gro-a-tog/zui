//! The pictures scene of `bench/scenes.md`: a window of animated pictures,
//! each a picture of its own, where every frame moves the window's clock
//! by the time a frame of a picture shows, so that every picture moves to
//! its next frame with no body run, nothing laid out and nothing painted.
//!
//! Each frame of a picture shows for a tenth of a second, which is what a
//! file that asks for no delay gets, and each frame of the window moves
//! the clock by as much. After `f` frames a picture shows its frame
//! `f mod frames`.
//!
//! The JSON printing follows `gradients.zig`, and both take their samples
//! with `Samples.zig`.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");

/// What the window shows: how many pictures, the width and height of each
/// in texels, and how many frames each holds.
pub const Shape = struct {
    pictures: u32 = 24,
    side: u32 = 64,
    frames: u32 = 8,
};

/// How long each frame of a picture shows.
pub const frame_duration: Io.Duration = .fromMilliseconds(100);

/// The root view: the pictures in rows, each at its own size.
pub const Page = struct {
    pub const Props = struct { handles: []const zui.image.Handle, side: f32 };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .wrap = .wrap, .padding = .all(8), .gap = 8 });
        defer ui.close(page);
        for (props.handles) |handle| {
            _ = ui.image(.{ .handle = handle }, .{ .width = .{ .fixed = props.side }, .height = .{ .fixed = props.side } }, .{});
        }
    }
};

/// The byte that fills frame `frame` of picture `picture`, so that no two
/// frames of a picture hold the same texels.
pub fn fillOf(picture: usize, frame: usize) u8 {
    return @truncate((picture * 16) + frame + 1);
}

/// What `measure` saw: how the frames spread, what each did, whether the
/// last showed the frame it should, and the most memory the process held.
pub const Measurement = struct {
    shape: Shape,
    frames: usize,
    warmup: usize,
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    frame: u32,
    frames_match: bool,
    /// The bytes of the frames the store keeps, and of their mipmaps.
    frame_bytes: usize,
    peak_rss_kb: ?u64,

    /// Prints the measurement as one line of JSON, with the fields of the
    /// grid's line that `summarize.py` reads.
    pub fn write(measurement: *const Measurement, out: *Io.Writer) !void {
        const time = measurement.time;
        const instructions = measurement.instructions;
        const shape = measurement.shape;
        try out.print(
            "{{\"lib\":\"zui\",\"scene\":\"pictures\",\"size\":\"{d}x{d}x{d}\",\"variant\":\"advance\",\"style\":\"-\",\"frames\":{d},\"warmup\":{d}," ++
                "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
                "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
                "\"elements\":{d},\"frame\":{d},\"frames_match\":{},\"frame_bytes\":{d},\"peak_rss_kb\":{?d}," ++
                "\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d}}}\n",
            .{
                shape.pictures,                                  shape.side,                                         shape.frames,
                measurement.frames,                              measurement.warmup,                                 time.median,
                time.p10,                                        time.p90,                                           time.min,
                time.max,                                        if (instructions) |spread| spread.median else null, if (instructions) |spread| spread.min else null,
                if (instructions) |spread| spread.max else null, 1 + shape.pictures,                                 measurement.frame,
                measurement.frames_match,                        measurement.frame_bytes,                            measurement.peak_rss_kb,
                measurement.stats.views_rendered,                measurement.stats.layouts,                          measurement.stats.segments_painted,
            },
        );
    }
};

/// Measures `frames` frames with `meter` after `warmup` more. A sample is
/// what the platform does at a frame: the clock moved by a frame of a
/// picture, the step of the pictures that the window's frame timers run,
/// and the frame. It fails the program
/// when a measured frame did other work than the first or ran a body, or
/// a picture ends on another frame than the clock's.
pub fn measure(gpa: std.mem.Allocator, io: Io, shape: Shape, frames: usize, warmup: usize, meter: Samples.Meter) !Measurement {
    const Window = zui.testing.Window;
    const handles = try gpa.alloc(zui.image.Handle, shape.pictures);
    defer gpa.free(handles);
    var window: Window = try .init(gpa, io, Page, .{ .handles = handles, .side = @floatFromInt(shape.side) }, .{ .size = .{ .w = 1920, .h = 1080 } });
    defer window.deinit();
    for (handles, 0..) |*handle, picture| handle.* = try window.addImage(try makePicture(gpa, shape, picture));
    try window.frame();
    const store = &window.core.scene.images;

    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, frames);
    var measured: ?Window.FrameStats = null;
    for (1..warmup + frames + 1) |frame| {
        const now: Io.Timestamp = .fromNanoseconds(@intCast(frame * @as(usize, @intCast(frame_duration.toNanoseconds()))));
        const mark = try meter.start();
        try window.runTimers(now);
        // What `runFrameTimers` does for pictures. Its other steps have
        // nothing to do here, and a second caller of it in this program
        // keeps the compiler from inlining it into the gradients scene,
        // whose count then rises by 2.28%.
        try store.step(gpa, &window.text.atlas, &window.core.scene, window.core.now);
        try window.frame();
        const sample = try meter.stop(mark);

        if (frame <= warmup) continue;
        try samples.append(gpa, sample);
        const stats = window.core.stats;
        if (stats.views_rendered != 0) fail("a frame ran {d} bodies", .{stats.views_rendered});
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a measured frame did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
    }

    const expected: u32 = @intCast((warmup + frames) % shape.frames);
    var frames_match = true;
    var frame_bytes: usize = 0;
    for (handles) |handle| {
        const index = store.find(handle) orelse fail("the window holds no such picture", .{});
        const playback = store.at(index).playback orelse fail("a picture has no frames to play", .{});
        if (playback.frame != expected) frames_match = false;
        frame_bytes += playback.byteCount();
    }
    if (!frames_match) fail("a picture does not show frame {d} after {d} frames", .{ expected, warmup + frames });
    return .{
        .shape = shape,
        .frames = frames,
        .warmup = warmup,
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = measured.?,
        .frame = expected,
        .frames_match = frames_match,
        .frame_bytes = frame_bytes,
        .peak_rss_kb = peakRss(io),
    };
}

/// An animated picture of `shape`, each frame filled with `fillOf`, that
/// plays without end, with pixels from `gpa` for a window to take.
fn makePicture(gpa: std.mem.Allocator, shape: Shape, picture: usize) !zui.image.Image {
    const frames = try gpa.alloc(zui.image.Frame, shape.frames);
    var made: usize = 0;
    errdefer {
        for (frames[0..made]) |frame| gpa.free(frame.pixels);
        gpa.free(frames);
    }
    for (frames, 0..) |*frame, index| {
        const pixels = try gpa.alloc(u8, @as(usize, shape.side) * shape.side * 4);
        @memset(pixels, fillOf(picture, index));
        frame.* = .{ .pixels = pixels, .duration = frame_duration };
        made += 1;
    }
    return .{ .width = shape.side, .height = shape.side, .pixels = frames[0].pixels, .animation = .{ .frames = frames, .plays = null } };
}

/// The most memory the process has held, in kibibytes, from the `VmHWM`
/// line of `/proc/self/status`, or null where there is none.
fn peakRss(io: Io) ?u64 {
    var buffer: [4096]u8 = undefined;
    const status = Io.Dir.cwd().readFile(io, "/proc/self/status", &buffer) catch return null;
    var lines = std.mem.tokenizeScalar(u8, status, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "VmHWM:")) continue;
        var words = std.mem.tokenizeAny(u8, line["VmHWM:".len..], " \t");
        return std.fmt.parseInt(u64, words.next() orelse return null, 10) catch null;
    }
    return null;
}

fn fail(comptime format: []const u8, args: anytype) noreturn {
    std.debug.print("zui-bench: " ++ format ++ "\n", args);
    std.process.exit(1);
}

/// Runs `measure` with a meter that reads the clock, and `counter` when
/// there is one, and prints what it saw as one line of JSON.
pub fn run(gpa: std.mem.Allocator, io: Io, shape: Shape, frames: usize, warmup: usize, counter: ?Counter) !void {
    const measurement = try measure(gpa, io, shape, frames, warmup, try .init(io, counter, .{}));
    var buffer: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    try measurement.write(&stdout.interface);
    try stdout.interface.flush();
}

const testing = std.testing;

test "each frame moves every picture to its next frame, and runs no body" {
    const meter: Samples.Meter = try .init(testing.io, null, .{ .is_timed = false });
    const measurement = try measure(testing.allocator, testing.io, .{ .pictures = 3, .side = 8, .frames = 4 }, 5, 1, meter);
    try testing.expect(measurement.frames_match);
    try testing.expectEqual(2, measurement.frame);
    try testing.expectEqual(0, measurement.stats.views_rendered);
    try testing.expectEqual(0, measurement.stats.layouts);
    try testing.expectEqual(0, measurement.stats.segments_painted);
}
