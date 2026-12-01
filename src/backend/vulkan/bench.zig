//! Times the Vulkan renderer's `draw` over the benchmark's large grid, and
//! prints one JSON object with the median, the spread, and the fewest and the
//! most records a measured draw copied to the GPU.
//!
//!     vulkan-bench <rebuild|one-cell|still> <frames> <warmup> [whole]
//!
//! The core builds each frame on the testing backend, as `zui-bench` does,
//! and the renderer draws the core's scene into an image of its own. Only
//! `draw` is timed, and the GPU finishes each draw before the next one
//! starts, outside the time. So a sample is the CPU's part of a draw: the
//! copies to the GPU, recording the commands, and submitting them.
//!
//! `rebuild` changes every cell each frame, `one-cell` one cell, and `still`
//! nothing at all.
//!
//! The GPU's own time for each draw comes from two Vulkan timestamps around
//! its commands, and the object gives its median and spread as well. A draw
//! draws the core's damage, and with `whole` it draws all of every frame, as
//! the renderer did before it drew damage.
//!
//! Modelled on `bench/zui/main.zig`, the core's benchmark.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const grid = @import("grid");
const Renderer = @import("vulkan");

const usage = "usage: vulkan-bench <rebuild|one-cell|still> <frames> <warmup> [whole]";

const Variant = enum { rebuild, one_cell, still };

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
    const variants: std.StaticStringMap(Variant) = .initComptime(.{ .{ "rebuild", .rebuild }, .{ "one-cell", .one_cell }, .{ "still", .still } });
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
    options.has_damage = true;
    var window: Window = switch (variant) {
        .rebuild => try .init(gpa, io, grid.Whole, .{ .state = &state }, options),
        .one_cell, .still => try .init(gpa, io, grid.ByRow, .{ .state = &state }, options),
    };
    defer window.deinit();
    try window.frame();

    const size: [2]u32 = .{ @round(grid.window_options.size.w), @round(grid.window_options.size.h) };
    var context: Renderer.Context = try .init(gpa, io);
    defer context.deinit();
    var renderer: Renderer = try .init(gpa, io, &context, .headless, size);
    defer renderer.deinit();

    const samples = try gpa.alloc(u64, frames);
    defer gpa.free(samples);
    const gpu_samples = try gpa.alloc(u64, frames);
    defer gpa.free(gpu_samples);
    var pixels_drawn: u64 = 0;
    var fewest_uploaded: usize = std.math.maxInt(usize);
    var most_uploaded: usize = 0;
    for (0..warmup + frames) |frame| {
        switch (variant) {
            .rebuild => state.advance(.rebuild, frame),
            .one_cell => state.advance(.one_cell, frame),
            .still => {},
        }
        window.invalidate();
        try window.frame();
        // The window's own renderer draws all of every frame, so the frame
        // left the damage in the scene for this one.
        if (is_whole) renderer.is_kept = false;

        const start = Io.Clock.awake.now(io);
        try renderer.draw(&window.core.scene);
        const elapsed = start.durationTo(Io.Clock.awake.now(io));
        renderer.device.waitIdle();
        window.core.scene.damage.clear();

        if (frame < warmup) continue;
        samples[frame - warmup] = @intCast(elapsed.toNanoseconds());
        gpu_samples[frame - warmup] = try renderer.gpuNanoseconds() orelse 0;
        pixels_drawn = @max(pixels_drawn, renderer.stats.pixels_drawn);
        fewest_uploaded = @min(fewest_uploaded, renderer.stats.records_uploaded);
        most_uploaded = @max(most_uploaded, renderer.stats.records_uploaded);
    }

    var records_drawn: usize = 0;
    for (window.core.scene.items.items) |item| records_drawn += item.len;

    std.mem.sort(u64, samples, {}, std.sort.asc(u64));
    std.mem.sort(u64, gpu_samples, {}, std.sort.asc(u64));
    var buffer: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    try stdout.interface.print(
        "{{\"renderer\":\"vulkan\",\"scene\":\"grid\",\"size\":\"large\",\"variant\":\"{s}\",\"draws\":\"{s}\",\"frames\":{d},\"warmup\":{d}," ++
            "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
            "\"gpu_median_ns\":{d},\"gpu_p10_ns\":{d},\"gpu_p90_ns\":{d},\"gpu_min_ns\":{d},\"gpu_max_ns\":{d}," ++
            "\"pixels_drawn_max\":{d},\"records\":{d},\"records_uploaded_min\":{d},\"records_uploaded_max\":{d}}}\n",
        .{
            argv[1],                     if (is_whole) "whole" else "damage", frames,
            warmup,                      percentile(samples, 50),             percentile(samples, 10),
            percentile(samples, 90),     samples[0],                          samples[samples.len - 1],
            percentile(gpu_samples, 50), percentile(gpu_samples, 10),         percentile(gpu_samples, 90),
            gpu_samples[0],              gpu_samples[gpu_samples.len - 1],    pixels_drawn,
            records_drawn,               fewest_uploaded,                     most_uploaded,
        },
    );
    try stdout.interface.flush();
}
