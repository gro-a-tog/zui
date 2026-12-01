//! Times the Vulkan renderer over the benchmark's large grid, or over a wall
//! of 1,000 planes in 3D, and prints one JSON object with the median and the
//! spread of a turn and of its `draw`, and the fewest and the most records a
//! measured draw copied to the GPU.
//!
//!     vulkan-bench <rebuild|one-cell|still|wall> <frames> <warmup> [whole]
//!
//! A turn is what an app's thread spends on a frame: the change to the
//! state, the frame the core builds on the testing backend, as `zui-bench`
//! does, and the renderer's `draw` of the core's scene into an image of its
//! own. `draw` copies to the GPU what changed and hands the frame to the
//! renderer's worker, which records the commands and submits them. The worker
//! and the GPU finish each frame before the next turn starts, outside the
//! time. So `median_ns` is the CPU's part of a draw on the app's thread, and
//! `turn_median_ns` the whole turn.
//!
//! `rebuild` changes every cell each frame, `one-cell` one cell, and `still`
//! nothing at all. `wall` turns each tile of `wall.zig` a little further
//! through its wave each frame, 300 frames to a wave, so the core sorts the
//! wall again and every piece of it draws through its plane.
//!
//! The GPU's own time for each draw comes from two Vulkan timestamps around
//! its commands, and the object gives its median and spread as well. A draw
//! draws the core's damage, and with `whole` it draws all of every frame, as
//! the renderer did before it drew damage.
//!
//! The instructions the app's thread retires in user space in each `draw`
//! go in the object too, with their median, fewest and most, from a
//! hardware counter. A count moves by far less than a percent on a loaded
//! machine, where the time of a draw of a few microseconds moves by half.
//! Where the kernel allows no counter, they are zero.
//!
//! Modelled on `bench/zui/main.zig`, the core's benchmark, and its counter
//! on `bench/zui/Counter.zig`, which the build does not give this program.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const grid = @import("grid");
const Renderer = @import("vulkan");
const wall = @import("wall.zig");

const usage = "usage: vulkan-bench <rebuild|one-cell|still|wall> <frames> <warmup> [whole]";

const Variant = enum { rebuild, one_cell, still, wall };

/// A hardware counter of the instructions this thread retires in user
/// space, as `bench/zui/Counter.zig` opens one.
const Counter = struct {
    fd: std.os.linux.fd_t,

    fn init() std.posix.PerfEventOpenError!Counter {
        const linux = std.os.linux;
        var attr: linux.perf_event_attr = .{
            .type = .HARDWARE,
            .config = @backingInt(linux.PERF.COUNT.HW.INSTRUCTIONS),
            .flags = .{ .exclude_kernel = true, .exclude_hv = true },
        };
        return .{ .fd = try std.posix.perf_event_open(&attr, 0, -1, -1, linux.PERF.FLAG.FD_CLOEXEC) };
    }

    fn deinit(counter: *Counter) void {
        _ = std.os.linux.close(counter.fd);
        counter.* = undefined;
    }

    /// The instructions counted since `init`.
    fn read(counter: Counter) std.posix.ReadError!u64 {
        var count: u64 = undefined;
        const n = try std.posix.read(counter.fd, std.mem.asBytes(&count));
        std.debug.assert(n == @sizeOf(u64));
        return count;
    }
};

/// The sample below which `percent` of the sorted samples fall, as
/// `bench/zui/main.zig` computes it.
fn percentile(sorted: []const u64, percent: usize) u64 {
    return sorted[@max(std.math.divCeil(usize, sorted.len * percent, 100) catch unreachable, 1) - 1];
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    if (argv.len != 4 and argv.len != 5) std.process.fatal("{s}", .{usage});
    if (argv.len == 5 and !std.mem.eql(u8, argv[4], "whole")) std.process.fatal("{s}", .{usage});
    const is_whole = argv.len == 5;
    const variants: std.StaticStringMap(Variant) = .initComptime(.{ .{ "rebuild", .rebuild }, .{ "one-cell", .one_cell }, .{ "still", .still }, .{ "wall", .wall } });
    const variant = variants.get(argv[1]) orelse std.process.fatal("{s}", .{usage});
    const frames = std.fmt.parseInt(usize, argv[2], 10) catch std.process.fatal("{s}", .{usage});
    const warmup = std.fmt.parseInt(usize, argv[3], 10) catch std.process.fatal("{s}", .{usage});
    if (frames == 0) std.process.fatal("{s}", .{usage});

    var state: grid.State = try .init(gpa, grid.Grid.large, .styled);
    defer state.deinit(gpa);
    const Window = zui.testing.Window;
    // The window's own renderer keeps the scene and draws nothing, so the
    // window is asked for the damage that this renderer draws.
    var options = grid.window_options;
    // `.audit/probes/render-thread/compare.sh` builds this file against a
    // tree from before damage too, so each use of damage asks first.
    const has_damage = @hasField(@TypeOf(options), "has_damage");
    if (has_damage) options.has_damage = true;
    if (variant == .wall) {
        options.size = wall.size;
        options.background = wall.background;
    }
    var turn: f32 = 0;
    var window: Window = switch (variant) {
        .rebuild => try .init(gpa, io, grid.Whole, .{ .state = &state }, options),
        .one_cell, .still => try .init(gpa, io, grid.ByRow, .{ .state = &state }, options),
        .wall => try .init(gpa, io, wall.Wall, .{ .turn = &turn }, options),
    };
    defer window.deinit();
    try window.frame();

    const size: [2]u32 = .{ @round(options.size.w), @round(options.size.h) };
    var context: Renderer.Context = try .init(gpa, io);
    defer context.deinit();
    var renderer: Renderer = try .init(gpa, io, &context, .headless, size);
    defer renderer.deinit();

    const samples = try gpa.alloc(u64, frames);
    defer gpa.free(samples);
    const turns = try gpa.alloc(u64, frames);
    defer gpa.free(turns);
    const gpu_samples = try gpa.alloc(u64, frames);
    defer gpa.free(gpu_samples);
    const instructions = try gpa.alloc(u64, frames);
    defer gpa.free(instructions);
    var counter: ?Counter = Counter.init() catch null;
    defer if (counter) |*opened| opened.deinit();
    var pixels_drawn: u64 = 0;
    var fewest_uploaded: usize = std.math.maxInt(usize);
    var most_uploaded: usize = 0;
    for (0..warmup + frames) |frame| {
        const start = Io.Clock.awake.now(io);
        switch (variant) {
            .rebuild => state.advance(.rebuild, frame),
            .one_cell => state.advance(.one_cell, frame),
            .still => {},
            .wall => turn = @as(f32, @floatFromInt(frame % 300)) / 300,
        }
        window.invalidate();
        try window.frame();
        // The window's own renderer draws all of every frame, so the frame
        // left the damage in the scene for this one.
        if (has_damage and is_whole) renderer.is_kept = false;

        const counted = if (counter) |opened| try opened.read() else 0;
        const built = Io.Clock.awake.now(io);
        try renderer.draw(&window.core.scene);
        const end = Io.Clock.awake.now(io);
        const retired = if (counter) |opened| try opened.read() - counted else 0;
        try renderer.waitIdle();
        if (has_damage) window.core.scene.damage.clear();

        if (frame < warmup) continue;
        samples[frame - warmup] = @intCast(built.durationTo(end).toNanoseconds());
        instructions[frame - warmup] = retired;
        turns[frame - warmup] = @intCast(start.durationTo(end).toNanoseconds());
        if (has_damage) {
            gpu_samples[frame - warmup] = try renderer.gpuNanoseconds() orelse 0;
            pixels_drawn = @max(pixels_drawn, try renderer.pixelsDrawn());
        } else {
            gpu_samples[frame - warmup] = 0;
        }
        fewest_uploaded = @min(fewest_uploaded, renderer.stats.records_uploaded);
        most_uploaded = @max(most_uploaded, renderer.stats.records_uploaded);
    }

    // The pieces of a 3D context draw the records of segments that no item
    // names, so the count is over every segment.
    var records_drawn: usize = 0;
    for (window.core.scene.segments.items) |segment| records_drawn += segment.records.items.len;

    std.mem.sort(u64, samples, {}, std.sort.asc(u64));
    std.mem.sort(u64, turns, {}, std.sort.asc(u64));
    std.mem.sort(u64, gpu_samples, {}, std.sort.asc(u64));
    std.mem.sort(u64, instructions, {}, std.sort.asc(u64));
    var buffer: [1024]u8 = undefined;
    // Streaming, so that the runs of a loop redirected to one file follow
    // one another instead of each writing at its start.
    var stdout = Io.File.stdout().writerStreaming(io, &buffer);
    try stdout.interface.print(
        "{{\"renderer\":\"vulkan\",\"scene\":\"{s}\",\"size\":\"{s}\",\"variant\":\"{s}\",\"draws\":\"{s}\",\"frames\":{d},\"warmup\":{d}," ++
            "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
            "\"turn_median_ns\":{d},\"turn_p10_ns\":{d},\"turn_p90_ns\":{d}," ++
            "\"gpu_median_ns\":{d},\"gpu_p10_ns\":{d},\"gpu_p90_ns\":{d},\"gpu_min_ns\":{d},\"gpu_max_ns\":{d}," ++
            "\"pixels_drawn_max\":{d},\"records\":{d},\"records_uploaded_min\":{d},\"records_uploaded_max\":{d}," ++
            "\"instructions_median\":{d},\"instructions_min\":{d},\"instructions_max\":{d}}}\n",
        .{
            if (variant == .wall) "wall" else "grid", if (variant == .wall) "probe" else "large",
            argv[1],                                  if (is_whole) "whole" else "damage",
            frames,                                   warmup,
            percentile(samples, 50),                  percentile(samples, 10),
            percentile(samples, 90),                  samples[0],
            samples[samples.len - 1],                 percentile(turns, 50),
            percentile(turns, 10),                    percentile(turns, 90),
            percentile(gpu_samples, 50),              percentile(gpu_samples, 10),
            percentile(gpu_samples, 90),              gpu_samples[0],
            gpu_samples[gpu_samples.len - 1],         pixels_drawn,
            records_drawn,                            fewest_uploaded,
            most_uploaded,                            percentile(instructions, 50),
            instructions[0],                          instructions[instructions.len - 1],
        },
    );
    try stdout.interface.flush();
}
