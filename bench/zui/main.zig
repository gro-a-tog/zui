//! Times how long zui takes to build one frame of the grid scene, and
//! prints one JSON object with the same fields the gpui side prints.
//!
//! The `text` variant runs on the testing text stack, whose glyphs are
//! boxes. A frame that shows text it showed before asks a text stack
//! nothing, so the stack does not enter the time, and the JSON says how
//! many calls the measured frames made.
//!
//! One sample is one `window.frame()` after the state change, on the testing
//! backend: the bodies, layout, paint and compose, and nothing of a GPU. In
//! the `scroll` variant the change is a turn of the wheel, and the sample
//! holds the `window.dispatch` that hands it over as well.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const grid = @import("grid.zig");
const table = @import("table.zig");

const usage = "usage: zui-bench <small|large> <rebuild|one-cell|text|scroll> <frames> <warmup> [styled|plain]\n" ++
    "       zui-bench table <frames> <warmup>";

/// The exit code for a variant this program knows of and does not run.
const not_implemented = 3;

const Args = struct {
    size: []const u8,
    grid: grid.Grid,
    variant_name: []const u8,
    variant: grid.Variant,
    frames: usize,
    warmup: usize,
    style: grid.Style,

    const ParseError = error{ Usage, NotImplemented };

    fn parse(args: []const []const u8) ParseError!Args {
        if (args.len < 4 or args.len > 5) return error.Usage;
        const sizes: std.StaticStringMap(grid.Grid) = .initComptime(.{ .{ "small", grid.Grid.small }, .{ "large", grid.Grid.large } });
        const variants: std.StaticStringMap(grid.Variant) = .initComptime(.{ .{ "rebuild", .rebuild }, .{ "one-cell", .one_cell }, .{ "text", .text }, .{ "scroll", .scroll } });
        const variant = variants.get(args[1]) orelse return error.Usage;
        const frames = std.fmt.parseInt(usize, args[2], 10) catch return error.Usage;
        if (frames == 0) return error.Usage;
        const size = sizes.get(args[0]) orelse return error.Usage;
        // `bench/scenes.md` defines `text` for the small grid only, whose
        // cells are as high as a line.
        if (variant == .text and !std.meta.eql(size, grid.Grid.small)) return error.NotImplemented;
        return .{
            .size = args[0],
            .grid = size,
            .variant_name = args[1],
            .variant = variant,
            .frames = frames,
            .warmup = std.fmt.parseInt(usize, args[3], 10) catch return error.Usage,
            .style = if (args.len == 5) std.meta.stringToEnum(grid.Style, args[4]) orelse return error.Usage else .styled,
        };
    }
};

/// The sample below which `percent` of the sorted samples fall, as the gpui
/// side computes it.
fn percentile(sorted: []const u64, percent: usize) u64 {
    return sorted[@max(std.math.divCeil(usize, sorted.len * percent, 100) catch unreachable, 1) - 1];
}

fn fail(comptime format: []const u8, args: anytype) noreturn {
    std.debug.print("zui-bench: " ++ format ++ "\n", args);
    std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    if (argv.len > 1 and std.mem.eql(u8, argv[1], "table")) {
        if (argv.len != 4) fail("{s}", .{usage});
        const frames = std.fmt.parseInt(usize, argv[2], 10) catch fail("{s}", .{usage});
        const warmup = std.fmt.parseInt(usize, argv[3], 10) catch fail("{s}", .{usage});
        if (frames == 0) fail("{s}", .{usage});
        return table.run(gpa, io, frames, warmup);
    }
    const args = Args.parse(argv[1..]) catch |err| switch (err) {
        error.Usage => fail("{s}", .{usage}),
        error.NotImplemented => {
            std.debug.print("zui-bench: the {s} variant is not implemented for the {s} grid\n", .{ argv[2], argv[1] });
            std.process.exit(not_implemented);
        },
    };

    var state: grid.State = try .init(gpa, args.grid, args.style);
    defer state.deinit(gpa);
    const Window = zui.testing.Window;
    var window: Window = switch (args.variant) {
        .rebuild => try .init(gpa, io, grid.Whole, .{ .state = &state }, grid.window_options),
        .one_cell => try .init(gpa, io, grid.ByRow, .{ .state = &state }, grid.window_options),
        .text => try .init(gpa, io, grid.Labelled, .{ .state = &state }, grid.window_options),
        .scroll => try .init(gpa, io, grid.Scrolled, .{ .state = &state }, grid.window_options),
    };
    defer window.deinit();
    // A wheel reaches only what a frame laid out, so the first frame comes
    // before the first turn.
    var scroller: grid.Scroller = .init(args.grid);
    const is_scroll = args.variant == .scroll;
    if (is_scroll) try window.frame();

    const samples = try gpa.alloc(u64, args.frames);
    defer gpa.free(samples);
    var measured: ?Window.FrameStats = null;
    var text_work: TextWork = .of(&window);
    for (0..args.warmup + args.frames) |frame| {
        if (frame == args.warmup) text_work = .of(&window);
        state.advance(args.variant, frame);
        const turn: zui.input.Event = .{ .scroll = .{ .position = grid.scroll_point, .delta = .{ .y = if (is_scroll) scroller.next() else 0 } } };
        if (!is_scroll) window.invalidate();

        const start = Io.Clock.awake.now(io);
        if (is_scroll) try window.dispatch(turn);
        try window.frame();
        const elapsed = start.durationTo(Io.Clock.awake.now(io));

        if (frame < args.warmup) continue;
        samples[frame - args.warmup] = @intCast(elapsed.toNanoseconds());
        const stats = window.core.stats;
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a measured frame did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
    }
    const stats = measured.?;
    // What the measured frames asked of the text stack and the glyph atlas.
    // A text that was shown before asks nothing of either.
    const after: TextWork = .of(&window);
    const stack_calls = after.stack_calls - text_work.stack_calls;
    const atlas_lookups = after.atlas_lookups - text_work.atlas_lookups;

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const has_text = args.variant == .text;
    const glyphs = grid.countOf(records, .glyph);
    if (glyphs != if (has_text) state.labelGlyphs() else 0) fail("the scene holds {d} glyphs", .{glyphs});
    const views = window.core.by_key.count();
    const draws = args.warmup + args.frames + @intFromBool(is_scroll);
    if (window.renderer.draws != draws) fail("{d} frames were drawn, not {d}", .{ window.renderer.draws, draws });
    // The rows moved up by as much as the wheel scrolled them, from the
    // container's padding.
    if (records[0].rect.y != args.grid.root_pad - scroller.offset) fail("the first row is at {d} after a scroll to {d}", .{ records[0].rect.y, scroller.offset });

    std.mem.sort(u64, samples, {}, std.sort.asc(u64));
    var buffer: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    try stdout.interface.print(
        "{{\"lib\":\"zui\",\"scene\":\"grid\",\"size\":\"{s}\",\"variant\":\"{s}\",\"style\":\"{t}\",\"frames\":{d},\"warmup\":{d}," ++
            "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
            "\"elements\":{d},\"quads\":{d},\"colors_match\":{},\"rows_rendered_per_frame\":{?d}," ++
            "\"views\":{d},\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d},\"placements\":{d}," ++
            "\"glyph_sprites\":{d},\"font\":{s},\"text_stack_calls\":{d},\"atlas_lookups\":{d}}}\n",
        .{
            args.size,                               args.variant_name,                                                            @as(grid.Style, args.style),
            args.frames,                             args.warmup,                                                                  percentile(samples, 50),
            percentile(samples, 10),                 percentile(samples, 90),                                                      samples[0],
            samples[samples.len - 1],                args.grid.elements() + @intFromBool(is_scroll),                               grid.countOf(records, .quad),
            grid.matches(&state, records, has_text), @as(?u32, if (args.variant == .one_cell) stats.views_rendered - 1 else null), views,
            stats.views_rendered,                    stats.layouts,                                                                stats.segments_painted,
            stats.placements,                        glyphs,                                                                       @as([]const u8, if (has_text) "\"zui.testing.Text\"" else "null"),
            stack_calls,                             atlas_lookups,
        },
    );
    try stdout.interface.flush();
}

/// How much a window asked of its text stack and its glyph atlas so far.
const TextWork = struct {
    stack_calls: usize,
    atlas_lookups: u64,

    fn of(window: *const zui.testing.Window) TextWork {
        const stack = &window.text.stack;
        return .{
            .stack_calls = stack.match_calls + stack.shape_calls + stack.rasterize_calls,
            .atlas_lookups = window.text.atlas.lookups,
        };
    }
};

test {
    _ = grid;
    _ = table;
}

test "arguments parse as the gpui side's do, and text is for the small grid only" {
    const parsed = try Args.parse(&.{ "large", "one-cell", "100", "10", "plain" });
    try std.testing.expectEqual(grid.Grid.large, parsed.grid);
    try std.testing.expectEqual(.one_cell, parsed.variant);
    try std.testing.expectEqual(100, parsed.frames);
    try std.testing.expectEqual(10, parsed.warmup);
    try std.testing.expectEqual(.plain, parsed.style);
    try std.testing.expectEqual(.styled, (try Args.parse(&.{ "small", "rebuild", "1", "0" })).style);

    try std.testing.expectEqual(.text, (try Args.parse(&.{ "small", "text", "300", "30" })).variant);
    try std.testing.expectError(error.NotImplemented, Args.parse(&.{ "large", "text", "300", "30" }));
    try std.testing.expectEqual(.scroll, (try Args.parse(&.{ "large", "scroll", "100", "10" })).variant);
    try std.testing.expectError(error.Usage, Args.parse(&.{ "small", "scrolled", "300", "30" }));
    try std.testing.expectError(error.Usage, Args.parse(&.{ "tiny", "rebuild", "300", "30" }));
    try std.testing.expectError(error.Usage, Args.parse(&.{ "small", "rebuild", "0", "30" }));
    try std.testing.expectError(error.Usage, Args.parse(&.{ "small", "rebuild", "300" }));
    try std.testing.expectError(error.Usage, Args.parse(&.{ "small", "rebuild", "300", "30", "fancy" }));
}

test percentile {
    const sorted: [10]u64 = .{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 };
    try std.testing.expectEqual(5, percentile(&sorted, 50));
    try std.testing.expectEqual(1, percentile(&sorted, 10));
    try std.testing.expectEqual(9, percentile(&sorted, 90));
    try std.testing.expectEqual(1, percentile(&sorted, 0));
}
