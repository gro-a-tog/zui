//! Times the Vulkan renderer and prints a JSON object of the median and spread
//! of a turn and of its `draw`, the GPU's time, and the instructions of the
//! app's thread. `median_ns` is the CPU's part of a draw.
//!
//!     vulkan-bench <rebuild|one-cell|still|wall|backdrop|fade|blink|text|boxes|cards> <frames> <warmup> [whole]
//!
//! `rebuild` changes every cell each frame, `one-cell` one, `still` none,
//! `wall` turns the tiles of `wall.zig`, `backdrop` moves the pointer over
//! glass, `fade` moves a color of the chat window of `chat.zig` on, `blink`
//! shows and hides the caret in the popover of `popover.zig`, `text`, `boxes`
//! and `cards` are the still pages of `looks.zig`, and `whole` draws all of
//! every frame in place of its damage.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const grid = @import("grid");
const Renderer = @import("vulkan");
const chat = @import("chat.zig");
const looks = @import("looks.zig");
const popover = @import("popover.zig");
const wall = @import("wall.zig");

const usage = "usage: vulkan-bench <rebuild|one-cell|still|wall|backdrop|fade|blink|text|boxes|cards> <frames> <warmup> [whole]";

const Variant = enum { rebuild, one_cell, still, wall, backdrop, fade, blink, text, boxes, cards };

/// The chat client's shell over a wallpaper: an element that fills the
/// window and carries `backdrop-filter: blur(23px) saturate(125%)` over
/// stripes, and holds a list whose row under the pointer shows a lighter
/// background, as a hover does. A frame moves the pointer to another row,
/// which changes two rows inside the shell and nothing behind it.
const Shell = struct {
    pub const Props = struct { hovered: *const usize };

    pub const size: zui.geometry.Size = .{ .w = 1280, .h = 720 };
    pub const rows = 16;

    const blur = [_]zui.style.Filter{ .{ .blur = 23 }, .{ .saturate = 1.25 } };
    const stripes = [_]zui.style.Background{.{ .image = .{ .linear = .{ .angle = 60, .repeating = true, .stops = &.{
        .{ .color = .rgb(0x1d4ed8), .at = .pixels(0) },  .{ .color = .rgb(0x1d4ed8), .at = .pixels(40) },
        .{ .color = .rgb(0xf59e0b), .at = .pixels(40) }, .{ .color = .rgb(0xf59e0b), .at = .pixels(80) },
    } } } }};

    pub fn render(_: *Shell, ui: *zui.Ui, props: Props) !void {
        const wallpaper = ui.open(.{ .width = .fill, .height = .fill, .backgrounds = &stripes });
        defer ui.close(wallpaper);
        const shell = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(24), .gap = 4, .background = .rgba(0xffffff40), .backdrop_filter = &blur });
        defer ui.close(shell);
        for (0..rows) |row| {
            const is_hovered = row == props.hovered.*;
            const line = ui.open(.{ .direction = .row, .gap = 12, .padding = .all(6), .width = .{ .fixed = 420 }, .radius = .all(8), .background = if (is_hovered) .rgba(0xffffff80) else .rgba(0xffffff1a) });
            defer ui.close(line);
            ui.close(ui.open(.{ .width = .{ .fixed = 24 }, .height = .{ .fixed = 24 }, .radius = .all(12), .background = .rgb(0x334155) }));
            ui.close(ui.open(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 10 }, .radius = .all(5), .background = .rgba(0x0f172ab0) }));
        }
    }
};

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
        std.safety.assert(n == @sizeOf(u64));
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
    const variants: std.StaticStringMap(Variant) = .initComptime(.{ .{ "rebuild", .rebuild }, .{ "one-cell", .one_cell }, .{ "still", .still }, .{ "wall", .wall }, .{ "backdrop", .backdrop }, .{ "fade", .fade }, .{ "blink", .blink }, .{ "text", .text }, .{ "boxes", .boxes }, .{ "cards", .cards } });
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
    // Each use of damage asks first, so that this file also builds against a
    // tree from before damage, to compare the two.
    const has_damage = @hasField(@TypeOf(options), "has_damage");
    if (has_damage) options.has_damage = true;
    if (variant == .wall) {
        options.size = wall.size;
        options.background = wall.background;
    }
    if (variant == .backdrop) options.size = Shell.size;
    if (variant == .fade) {
        options.size = chat.size;
        options.sheet = chat.sheet;
    }
    if (variant == .blink) {
        options.size = popover.size;
        options.sheet = popover.sheet;
    }
    if (variant == .text or variant == .boxes or variant == .cards) {
        options.size = looks.size;
        options.sheet = looks.sheet;
    }
    var turn: f32 = 0;
    var hovered: usize = 0;
    var has_caret = false;
    var window: Window = switch (variant) {
        .rebuild => try .init(gpa, io, grid.Whole, .{ .state = &state }, options),
        .one_cell, .still => try .init(gpa, io, grid.ByRow, .{ .state = &state }, options),
        .wall => try .init(gpa, io, wall.Wall, .{ .turn = &turn }, options),
        .backdrop => try .init(gpa, io, Shell, .{ .hovered = &hovered }, options),
        .fade => try .init(gpa, io, chat.Page, .{}, options),
        .blink => try .init(gpa, io, popover.Page, .{ .has_caret = &has_caret }, options),
        .text => try .init(gpa, io, looks.Text, .{}, options),
        .boxes => try .init(gpa, io, looks.Boxes, .{}, options),
        .cards => try .init(gpa, io, looks.Cards, .{}, options),
    };
    defer window.deinit();
    try window.frame();
    if (variant == .fade) try window.dispatch(.{ .pointer_move = chat.pointer });

    const size: [2]u32 = .{ @round(options.size.w), @round(options.size.h) };
    var context: Renderer.Context = try .init(gpa, io);
    defer context.deinit();
    var renderer: Renderer = try .init(gpa, io, &context, .headless, size);
    defer renderer.deinit();
    // The window gives its glyphs to its own renderer alone, so this one's
    // atlas holds noise where theirs are.
    {
        const scene = &window.core.scene;
        const page: zui.scene.AtlasRect = .{ .x = 0, .y = 0, .w = zui.scene.atlas_page_size, .h = zui.scene.atlas_page_size / 8 };
        var prng: std.Random.DefaultPrng = .init(0);
        try scene.uploads.append(gpa, .{ .format = .a8, .page = 0, .rect = page, .start = 0 });
        prng.random().bytes(try scene.upload_bytes.addManyAsSlice(gpa, @as(usize, page.w) * page.h));
        try renderer.draw(scene);
        scene.uploads.clearRetainingCapacity();
        scene.upload_bytes.clearRetainingCapacity();
        if (has_damage) scene.damage.clear();
    }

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
            .still, .text, .boxes, .cards => {},
            .wall => turn = @as(f32, @floatFromInt(frame % 300)) / 300,
            .backdrop => hovered = frame % Shell.rows,
            .blink => has_caret = !has_caret,
            .fade => {
                try window.runTimers(.fromNanoseconds(@as(i96, frame) * std.time.ns_per_s));
                try window.runFrameTimers();
            },
        }
        if (variant != .fade) window.invalidate();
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
    const scene_name: []const u8, const size_name: []const u8 = switch (variant) {
        .rebuild, .one_cell, .still => .{ "grid", "large" },
        .wall => .{ "wall", "probe" },
        .backdrop => .{ "shell", "window" },
        .fade => .{ "chat", "window" },
        .blink => .{ "popover", "window" },
        .text, .boxes, .cards => .{ "looks", "window" },
    };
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
            scene_name,                       size_name,
            argv[1],                          if (is_whole) "whole" else "damage",
            frames,                           warmup,
            percentile(samples, 50),          percentile(samples, 10),
            percentile(samples, 90),          samples[0],
            samples[samples.len - 1],         percentile(turns, 50),
            percentile(turns, 10),            percentile(turns, 90),
            percentile(gpu_samples, 50),      percentile(gpu_samples, 10),
            percentile(gpu_samples, 90),      gpu_samples[0],
            gpu_samples[gpu_samples.len - 1], pixels_drawn,
            records_drawn,                    fewest_uploaded,
            most_uploaded,                    percentile(instructions, 50),
            instructions[0],                  instructions[instructions.len - 1],
        },
    );
    try stdout.interface.flush();
}
