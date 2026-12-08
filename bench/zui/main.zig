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
const builtin = @import("builtin");
const Io = std.Io;
const zui = @import("zui");
const Baseline = @import("Baseline.zig");
const Counter = @import("Counter.zig");
const Samples = @import("Samples.zig");
const gradients = @import("gradients.zig");
const grid = @import("grid.zig");
const paragraph = @import("paragraph.zig");
const sheet = @import("sheet.zig");
const table = @import("table.zig");

const usage = "usage: zui-bench <small|large> <rebuild|one-cell|text|scroll> <frames> <warmup> [styled|plain]\n" ++
    "       zui-bench table <frames> <warmup>\n" ++
    "       zui-bench paragraph <cold|warm|unchanged> <frames> <warmup>\n" ++
    "       zui-bench sheet <apply|class|hover> <frames> <warmup>\n" ++
    "       zui-bench gradients <frames> <warmup>\n" ++
    "       zui-bench check <baseline> [<new baseline> [all|gains]]";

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

fn fail(comptime format: []const u8, args: anytype) noreturn {
    std.debug.print("zui-bench: " ++ format ++ "\n", args);
    std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    if (argv.len > 1 and std.mem.eql(u8, argv[1], "check")) {
        if (argv.len < 3 or argv.len > 5) fail("{s}", .{usage});
        const update: Update = if (argv.len == 5) std.meta.stringToEnum(Update, argv[4]) orelse fail("{s}", .{usage}) else .all;
        return check(gpa, io, argv[2], if (argv.len >= 4) argv[3] else null, update);
    }
    // Without a counter the program still times frames, and prints null
    // for the instructions.
    var counter: ?Counter = Counter.init() catch null;
    defer if (counter) |*open| open.deinit();

    if (argv.len > 1 and std.mem.eql(u8, argv[1], "table")) {
        if (argv.len != 4) fail("{s}", .{usage});
        const frames = std.fmt.parseInt(usize, argv[2], 10) catch fail("{s}", .{usage});
        const warmup = std.fmt.parseInt(usize, argv[3], 10) catch fail("{s}", .{usage});
        if (frames == 0) fail("{s}", .{usage});
        return table.run(gpa, io, frames, warmup, counter);
    }
    if (argv.len > 1 and std.mem.eql(u8, argv[1], "paragraph")) {
        if (argv.len != 5) fail("{s}", .{usage});
        const variant = std.meta.stringToEnum(paragraph.Variant, argv[2]) orelse fail("{s}", .{usage});
        const frames = std.fmt.parseInt(usize, argv[3], 10) catch fail("{s}", .{usage});
        const warmup = std.fmt.parseInt(usize, argv[4], 10) catch fail("{s}", .{usage});
        if (frames == 0) fail("{s}", .{usage});
        return paragraph.run(gpa, io, variant, frames, warmup, counter);
    }
    if (argv.len > 1 and std.mem.eql(u8, argv[1], "sheet")) {
        if (argv.len != 5) fail("{s}", .{usage});
        const variant = std.meta.stringToEnum(sheet.Variant, argv[2]) orelse fail("{s}", .{usage});
        const frames = std.fmt.parseInt(usize, argv[3], 10) catch fail("{s}", .{usage});
        const warmup = std.fmt.parseInt(usize, argv[4], 10) catch fail("{s}", .{usage});
        if (frames == 0) fail("{s}", .{usage});
        return sheet.run(gpa, io, variant, frames, warmup, counter);
    }
    if (argv.len > 1 and std.mem.eql(u8, argv[1], "gradients")) {
        if (argv.len != 4) fail("{s}", .{usage});
        const frames = std.fmt.parseInt(usize, argv[2], 10) catch fail("{s}", .{usage});
        const warmup = std.fmt.parseInt(usize, argv[3], 10) catch fail("{s}", .{usage});
        if (frames == 0) fail("{s}", .{usage});
        return gradients.run(gpa, io, frames, warmup, counter);
    }
    const args = Args.parse(argv[1..]) catch |err| switch (err) {
        error.Usage => fail("{s}", .{usage}),
        error.NotImplemented => {
            std.debug.print("zui-bench: the {s} variant is not implemented for the {s} grid\n", .{ argv[2], argv[1] });
            std.process.exit(not_implemented);
        },
    };
    const run = try measureGrid(gpa, io, args, try .init(io, counter, .{}));
    const time = run.time;
    const instructions = run.instructions;

    var buffer: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buffer);
    try stdout.interface.print(
        "{{\"lib\":\"zui\",\"scene\":\"grid\",\"size\":\"{s}\",\"variant\":\"{s}\",\"style\":\"{t}\",\"frames\":{d},\"warmup\":{d}," ++
            "\"median_ns\":{d},\"p10_ns\":{d},\"p90_ns\":{d},\"min_ns\":{d},\"max_ns\":{d}," ++
            "\"median_instructions\":{?d},\"min_instructions\":{?d},\"max_instructions\":{?d}," ++
            "\"elements\":{d},\"quads\":{d},\"colors_match\":{},\"rows_rendered_per_frame\":{?d}," ++
            "\"views\":{d},\"views_rendered_per_frame\":{d},\"layouts_per_frame\":{d},\"segments_painted_per_frame\":{d},\"placements\":{d}," ++
            "\"glyph_sprites\":{d},\"font\":{s},\"text_stack_calls\":{d},\"atlas_lookups\":{d}}}\n",
        .{
            args.size,                                       args.variant_name,                                  @as(grid.Style, args.style),
            args.frames,                                     args.warmup,                                        time.median,
            time.p10,                                        time.p90,                                           time.min,
            time.max,                                        if (instructions) |spread| spread.median else null, if (instructions) |spread| spread.min else null,
            if (instructions) |spread| spread.max else null, args.grid.elements() + @intFromBool(run.is_scroll), run.quads,
            run.colors_match,                                run.rows_rendered,                                  run.views,
            run.stats.views_rendered,                        run.stats.layouts,                                  run.stats.segments_painted,
            run.stats.placements,                            run.glyphs,                                         @as([]const u8, if (args.variant == .text) "\"zui.testing.Text\"" else "null"),
            run.stack_calls,                                 run.atlas_lookups,
        },
    );
    try stdout.interface.flush();
}

/// What `measureGrid` saw: how the frames spread, what each did, and the
/// scene the last one left.
const GridRun = struct {
    time: Samples.Spread,
    instructions: ?Samples.Spread,
    stats: zui.testing.Window.FrameStats,
    is_scroll: bool,
    quads: usize,
    colors_match: bool,
    /// The rows whose view ran in a frame of `one-cell`.
    rows_rendered: ?u32,
    views: usize,
    glyphs: usize,
    /// What the measured frames asked of the text stack and the glyph
    /// atlas. A text that was shown before asks nothing of either.
    stack_calls: usize,
    atlas_lookups: u64,
};

/// Measures `args.frames` frames of the grid with `meter` after
/// `args.warmup` more. It fails the program when a frame did other work
/// than the first, or the scene is not the one the state describes.
fn measureGrid(gpa: std.mem.Allocator, io: Io, args: Args, meter: Samples.Meter) !GridRun {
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

    var samples: Samples = .{};
    defer samples.deinit(gpa);
    try samples.ensureTotalCapacity(gpa, args.frames);
    var measured: ?Window.FrameStats = null;
    var text_work: TextWork = .of(&window);
    for (0..args.warmup + args.frames) |frame| {
        if (frame == args.warmup) text_work = .of(&window);
        state.advance(args.variant, frame);
        const turn: zui.input.Event = .{ .scroll = .{ .position = grid.scroll_point, .delta = .{ .y = if (is_scroll) scroller.next() else 0 } } };
        if (!is_scroll) window.invalidate();

        const mark = try meter.start();
        if (is_scroll) try window.dispatch(turn);
        try window.frame();
        const sample = try meter.stop(mark);

        if (frame < args.warmup) continue;
        try samples.append(gpa, sample);
        const stats = window.core.stats;
        if (measured) |first| {
            if (!std.meta.eql(first, stats)) fail("a measured frame did other work than the first: {any} then {any}", .{ first, stats });
        } else measured = stats;
    }
    const stats = measured.?;
    const after: TextWork = .of(&window);

    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const has_text = args.variant == .text;
    const glyphs = grid.countOf(records, .glyph);
    if (glyphs != if (has_text) state.labelGlyphs() else 0) fail("the scene holds {d} glyphs", .{glyphs});
    const draws = args.warmup + args.frames + @intFromBool(is_scroll);
    if (window.renderer.draws != draws) fail("{d} frames were drawn, not {d}", .{ window.renderer.draws, draws });
    // The rows moved up by as much as the wheel scrolled them, from the
    // container's padding.
    if (records[0].rect.y != args.grid.root_pad - scroller.offset) fail("the first row is at {d} after a scroll to {d}", .{ records[0].rect.y, scroller.offset });

    return .{
        .time = samples.time(),
        .instructions = samples.instructionSpread(),
        .stats = stats,
        .is_scroll = is_scroll,
        .quads = grid.countOf(records, .quad),
        .colors_match = grid.matches(&state, records, has_text),
        .rows_rendered = if (args.variant == .one_cell) stats.views_rendered - 1 else null,
        .views = window.core.by_key.count(),
        .glyphs = glyphs,
        .stack_calls = after.stack_calls - text_work.stack_calls,
        .atlas_lookups = after.atlas_lookups - text_work.atlas_lookups,
    };
}

/// The frames `check` times of each size of the grid, of the table, of the
/// paragraph and of the gradients, after a tenth as many to warm up. The
/// grid's are the ones `bench/run.sh` gives it.
const check_frames: std.StaticStringMap(usize) = .initComptime(.{ .{ "small", 300 }, .{ "large", 100 }, .{ "table", 300 }, .{ "paragraph", 50 }, .{ "gradients", 300 } });

/// What `check` writes as the new baseline: every count it measured, for a
/// cost a commit means, or each scene's lower count, for a gain, so that a
/// gain goes in with no cost beside it.
const Update = enum { all, gains };

/// Measures the instructions per frame of every scene, compares them with
/// the baseline at `baseline_path`, and fails the program when a scene
/// costs more than the baseline allows. With `update_path`, it writes the
/// new baseline there, as `update` says, and does not fail.
fn check(gpa: std.mem.Allocator, io: Io, baseline_path: []const u8, update_path: ?[]const u8, update: Update) !void {
    var counter = Counter.init() catch |err|
        fail("no counter of instructions could be opened ({t}), so there is nothing to check. Counting needs /proc/sys/kernel/perf_event_paranoid at 2 or lower, and a CPU or virtual machine that counts instructions.", .{err});
    defer counter.deinit();
    const meter: Samples.Meter = try .init(io, counter, .{ .is_timed = false });

    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var scenes: std.ArrayList(Baseline.Scene) = .empty;
    for ([_][]const u8{ "small", "large" }) |size| {
        const frames = check_frames.get(size).?;
        var frames_text: [20]u8 = undefined;
        var warmup_text: [20]u8 = undefined;
        for ([_][]const u8{ "rebuild", "one-cell", "text", "scroll" }) |variant| {
            for ([_][]const u8{ "styled", "plain" }) |style| {
                const args = Args.parse(&.{
                    size,
                    variant,
                    std.mem.print(&frames_text, "{d}", .{frames}) catch unreachable,
                    std.mem.print(&warmup_text, "{d}", .{frames / 10}) catch unreachable,
                    style,
                }) catch |err| switch (err) {
                    error.NotImplemented => continue,
                    error.Usage => unreachable,
                };
                const run = try measureGrid(gpa, io, args, meter);
                try scenes.append(arena, .{
                    .name = try arena.print("grid {s} {s} {s}", .{ size, variant, style }),
                    .instructions_per_frame = run.instructions.?.median,
                });
            }
        }
    }
    const table_frames = check_frames.get("table").?;
    var table_run = try table.measure(gpa, io, table_frames, table_frames / 10, meter);
    defer table_run.deinit(gpa);
    try scenes.append(arena, .{ .name = "table inside", .instructions_per_frame = table_run.inside.samples.instructionSpread().?.median });
    try scenes.append(arena, .{ .name = "table past", .instructions_per_frame = table_run.past.samples.instructionSpread().?.median });
    const paragraph_frames = check_frames.get("paragraph").?;
    for ([_]paragraph.Variant{ .cold, .warm, .unchanged }) |variant| {
        const measured = try paragraph.measure(gpa, io, variant, paragraph_frames, paragraph_frames / 10, meter);
        try scenes.append(arena, .{
            .name = try arena.print("paragraph {t}", .{variant}),
            .instructions_per_frame = measured.instructions.?.median,
        });
    }
    for ([_]sheet.Variant{ .apply, .class, .hover }) |variant| {
        const frames = sheet.checkFrames(variant);
        const measured = try sheet.measure(gpa, io, variant, frames, frames / 10, meter);
        try scenes.append(arena, .{
            .name = try arena.print("sheet {t}", .{variant}),
            .instructions_per_frame = measured.instructions.?.median,
        });
    }
    const gradients_frames = check_frames.get("gradients").?;
    const moved = try gradients.measure(gpa, io, gradients_frames, gradients_frames / 10, meter);
    try scenes.append(arena, .{ .name = "gradients radius", .instructions_per_frame = moved.instructions.?.median });
    const now: Baseline = .{ .zig_version = builtin.zig_version_string, .cpu = builtin.cpu.model.name, .scenes = scenes.items };

    const baseline = try loadBaseline(gpa, io, arena, baseline_path);
    var out_buffer: [4096]u8 = undefined;
    var out = Io.File.stdout().writer(io, &out_buffer);
    var failures: Io.Writer.Allocating = .init(gpa);
    defer failures.deinit();
    const verdict = try baseline.check(now, &out.interface, &failures.writer);
    try out.interface.flush();

    if (update_path) |path| {
        var file = try Io.Dir.cwd().createFile(io, path, .{});
        defer file.close(io);
        var file_buffer: [4096]u8 = undefined;
        var writer = file.writer(io, &file_buffer);
        const written = switch (update) {
            .all => now,
            .gains => baseline.gains(now, arena) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Incomparable => fail("the baseline was measured by a program another compiler built, or one built for another CPU, so its counts and this run's do not compare. Record every count with `zig build bench-check -Dupdate` in a commit of its own.", .{}),
            },
        };
        try written.write(&writer.interface);
        try writer.interface.flush();
        switch (update) {
            .all => std.debug.print("zui-bench: wrote the counts of {d} scenes as the new baseline. Commit {s} with the change that moved them, and say why in the message.\n", .{ now.scenes.len, baseline_path }),
            .gains => std.debug.print("zui-bench: wrote each scene's lower count, the baseline's or this run's, as the new baseline, and no cost. Commit {s} with the change that gained them, and say why in the message.\n", .{baseline_path}),
        }
        return;
    }
    if (verdict.isPass()) {
        std.debug.print("zui-bench: every one of {d} scenes is within {d}% of {s}\n", .{ now.scenes.len, Baseline.tolerance_percent, baseline_path });
        if (verdict.cheaper != 0) std.debug.print("zui-bench: {d} of {d} scenes cost less than {s} by more than {d}%. Record the gain with `zig build bench-check -Dgains`, which writes only what costs less, so that a later change cannot spend it unnoticed.\n", .{ verdict.cheaper, now.scenes.len, baseline_path, Baseline.tolerance_percent });
        return;
    }
    std.debug.print("zui-bench: {d} of {d} scenes fail against {s}, which allows {d}% more than its counts:\n{s}" ++
        "If the cost is meant, run `zig build bench-check -Dupdate` and commit {s} in the commit that causes it, with the reason in its message.\n", .{
        verdict.over + verdict.new + verdict.gone, now.scenes.len, baseline_path, Baseline.tolerance_percent, failures.written(), baseline_path,
    });
    if (!std.mem.eql(u8, baseline.zig_version, now.zig_version) or !std.mem.eql(u8, baseline.cpu, now.cpu)) {
        std.debug.print("The compiler or the CPU differs from the baseline's, as the line above the failures says. Record the counts of master with this compiler in a commit of their own first, and check again.\n", .{});
    }
    std.process.exit(1);
}

/// Reads the baseline at `path`, or an empty one when there is no file, so
/// that the first run with `-Dupdate` can write it.
fn loadBaseline(gpa: std.mem.Allocator, io: Io, arena: std.mem.Allocator, path: []const u8) !Baseline {
    const source = Io.Dir.cwd().readFileAllocOptions(io, path, arena, .limited(1 << 20), .of(u8), 0) catch |err| switch (err) {
        error.FileNotFound => return .empty,
        else => |e| return e,
    };
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    return Baseline.parse(gpa, arena, source, &diagnostics) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => fail("{f}", .{diagnostics.fmt(path)}),
    };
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
    _ = Baseline;
    _ = Counter;
    _ = Samples;
    _ = gradients;
    _ = grid;
    _ = paragraph;
    _ = sheet;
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
