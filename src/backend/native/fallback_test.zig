//! A window whose GPU has no memory for its Vulkan renderer or an image, by
//! failures that `Renderer.Context.injectFailures` injects, never by filling
//! the GPU's memory, which the desktop shares. A software renderer of the
//! test's own holds the CPU's frames byte for byte and the GPU's within one
//! step of a channel.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const io = testing.io;
const Io = std.Io;
const zui = @import("zui");
const Ui = zui.Ui;
// The annotations are for the linter, which takes a name it cannot follow
// into another module for a value.
const Renderer: type = @import("native").Renderer;
const Software: type = zui.software.Renderer;
const Vulkan: type = @import("vulkan");
const wayland = @import("wayland");

/// What the window shows, which a test changes from one frame to the next.
const State = struct {
    /// The frame's number, written out, so that a later frame uploads
    /// glyphs that no frame before it did.
    number: u32 = 0,
    /// Which of the four boxes is red. A frame that changes only this
    /// uploads nothing.
    lit: u32 = 0,
    /// Whether the row of boxes is inverted by a filter, which makes an
    /// effect group and so needs a layer.
    is_inverted: bool = false,
};

/// A page of text and boxes, with a color glyph, so that its frames upload
/// to both atlases.
const Page = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const state = props.state;
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 6, .background = .rgb(0xf4f1ea) });
        defer ui.close(root);
        ui.print("frame {d}", .{state.number}, .{ .size = 14, .color = .rgb(0x1f2933) });
        ui.write("\u{1F600} hello", .{ .size = 12, .color = .rgb(0x334155) });
        const row = ui.open(.{ .direction = .row, .gap = 4, .filter = if (state.is_inverted) &invert else &.{} });
        defer ui.close(row);
        for (0..4) |index| ui.close(ui.open(.{
            .width = .{ .fixed = 18 },
            .height = .{ .fixed = 12 },
            .radius = .all(4),
            .background = if (index == state.lit % 4) .rgb(0xdc2626) else .rgb(0x2563eb),
        }));
    }
};

const invert = [_]zui.style.Filter{.{ .invert = 1 }};

/// A box under a sheet of glass, which blurs what lies under it.
const Glass = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Glass, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(30), .background = .rgb(0xf4f1ea) });
        defer ui.close(root);
        ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 16 }, .background = if (props.state.lit % 2 == 0) .rgb(0x2563eb) else .rgb(0xdc2626) }));
        ui.close(ui.open(.{ .position = .absolute, .inset = &.{ .left = .{ .fixed = 0 }, .top = .{ .fixed = 0 } }, .width = .{ .fixed = window_size.w }, .height = .{ .fixed = window_size.h }, .backdrop_filter = &.{.{ .blur = 4 }} }));
    }
};

/// How large the window is, in logical pixels.
const window_size: zui.geometry.Size = .{ .w = 120, .h = 80 };

/// The most a channel of the GPU's picture may differ from the CPU's, as
/// `src/backend/vulkan/software_test.zig` allows.
const tolerance = 1;

/// The loop of a window, which waits for the wake that the renderer hands
/// over once the context's thread or a retry has built the Vulkan
/// renderer.
const Loop = struct {
    wake: zui.input.Wake = .init(notify),
    is_woken: Io.Event = .unset,

    fn notify(wake: *zui.input.Wake, woken_io: Io) void {
        const loop: *Loop = @fieldParentPtr("wake", wake);
        loop.is_woken.set(woken_io);
    }

    /// Waits until the renderer wakes the window, for ten seconds at most.
    fn waitForWake(loop: *Loop) !void {
        try loop.is_woken.waitTimeout(io, .{ .duration = .{ .raw = .fromSeconds(10), .clock = .awake } });
        loop.is_woken.reset();
    }

    /// Draws the window's last frame again whenever the renderer says the
    /// GPU can, as the app's loop does after a wake, until the GPU has
    /// taken the window over.
    fn untilTakenOver(loop: *Loop, renderer: *Renderer, drawn: *const zui.scene.Scene) !void {
        while (renderer.vulkan == null) {
            try loop.waitForWake();
            if (renderer.needsRedraw()) try renderer.redraw(drawn);
        }
    }
};

/// A window of a page on the testing backend, whose frames the native
/// renderer under test draws, and a software renderer of the test's own
/// beside it.
const Frames = struct {
    state: State = .{},
    window: zui.testing.Window,
    reference: Software,
    loop: Loop = .{},

    /// Lays out the first frame. `frames` stays where it is, since the
    /// window's root points at its state.
    fn init(frames: *Frames) !void {
        return frames.initPage(Page);
    }

    /// `init` for a window that shows `View`.
    fn initPage(frames: *Frames, comptime View: type) !void {
        frames.* = .{ .window = undefined, .reference = undefined };
        frames.window = try .init(gpa, io, View, .{ .state = &frames.state }, .{ .size = window_size, .background = .rgb(0xffffff), .has_damage = true });
        errdefer frames.window.deinit();
        _ = try frames.window.core.update(&frames.window.text);
        frames.reference = try .init(gpa, io, .headless, frames.size());
    }

    fn deinit(frames: *Frames) void {
        frames.reference.deinit();
        frames.window.deinit();
    }

    /// The window's size in device pixels.
    fn size(frames: *const Frames) [2]u32 {
        return frames.window.core.scene.pixelSize();
    }

    fn scene(frames: *Frames) *const zui.scene.Scene {
        return &frames.window.core.scene;
    }

    /// Draws the frame with `renderer` and with the reference, and empties
    /// its uploads and its damage, as a window's frame does once its
    /// renderer has taken them.
    fn draw(frames: *Frames, renderer: *Renderer) !void {
        try renderer.draw(frames.scene());
        try frames.reference.draw(frames.scene());
        const drawn = &frames.window.core.scene;
        drawn.uploads.clearRetainingCapacity();
        drawn.upload_bytes.clearRetainingCapacity();
        drawn.damage.clear();
    }

    /// Lays out the next frame, with the next number and the next box lit.
    fn advance(frames: *Frames) !void {
        frames.state.number += 1;
        try frames.light();
    }

    /// Lays out the next frame with only the next box lit.
    fn light(frames: *Frames) !void {
        frames.state.lit += 1;
        frames.window.invalidate();
        _ = try frames.window.core.update(&frames.window.text);
    }

    /// Holds what `renderer` shows to what the reference drew: byte for
    /// byte while `drawer` is the CPU, and within `tolerance` once it is
    /// the GPU.
    fn expectShown(frames: *Frames, renderer: *Renderer, drawer: Drawer) !void {
        try testing.expectEqual(drawer, drawerOf(renderer));
        const pixels = try shown(renderer);
        defer gpa.free(pixels);
        const expected = frames.reference.pixels();
        switch (drawer) {
            .cpu => try testing.expectEqualSlices(u8, expected, pixels),
            .gpu => try testing.expect(largestDifference(expected, pixels) <= tolerance),
        }
    }
};

/// Which renderer draws a window's frames.
const Drawer = enum { cpu, gpu };

fn drawerOf(renderer: *const Renderer) Drawer {
    return if (renderer.vulkan != null) .gpu else .cpu;
}

/// What the window shows, row by row from the top, with straight alpha:
/// the CPU's image, or what the GPU drew. The caller frees it.
fn shown(renderer: *Renderer) ![]u8 {
    if (renderer.vulkan) |*vulkan| {
        const pixels = try vulkan.readPixels(gpa);
        @TypeOf(vulkan.*).unpremultiply(pixels);
        return pixels;
    }
    return gpa.dupe(u8, renderer.stand_in.?.software.pixels());
}

/// The most that a channel of `a` differs from the same channel of `b`.
fn largestDifference(a: []const u8, b: []const u8) u8 {
    var largest: u8 = 0;
    for (a, b) |x, y| largest = @max(largest, @max(x, y) - @min(x, y));
    return largest;
}

/// Keeps the GPU's driver loaded from the first test to the end of the
/// process. NVIDIA's takes static TLS with each load that glibc never gives
/// back, and beside the validation layer a process has room for 14 loads.
var driver: ?Vulkan.Context = null;

/// A context whose retries wait a millisecond, and twice as long after
/// each failure, so that a test waits for no seconds.
fn initContext() !Renderer.Context {
    if (driver == null) driver = try .init(gpa, io);
    var context: Renderer.Context = try .init(gpa, io);
    context.first_retry = .fromMilliseconds(1);
    return context;
}

/// Starts a window on `context`, draws its first frame on the CPU, and
/// lets the context's thread build its Vulkan renderer and wake it.
fn startWindow(frames: *Frames, context: *Renderer.Context) !Renderer {
    var renderer: Renderer = try .init(gpa, io, context, .headless, frames.size());
    errdefer renderer.deinit();
    try testing.expectEqual(.cpu, drawerOf(&renderer));
    return renderer;
}

test "a window whose Vulkan renderer fails to build keeps drawing on the CPU, and its frames stay the CPU's renderer's" {
    // The window warns of the fallback that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var context = try initContext();
    defer context.deinit();
    context.injectFailures(.{ .builds = std.math.maxInt(u32) });
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer = try startWindow(&frames, &context);
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);

    try frames.draw(&renderer);
    try frames.expectShown(&renderer, .cpu);
    try frames.loop.waitForWake();
    try testing.expect(renderer.needsRedraw());
    try renderer.redraw(frames.scene());
    try frames.expectShown(&renderer, .cpu);

    for (0..5) |_| {
        try frames.loop.waitForWake();
        if (renderer.needsRedraw()) try renderer.redraw(frames.scene());
        try frames.expectShown(&renderer, .cpu);
        try frames.advance();
        try frames.draw(&renderer);
        try frames.expectShown(&renderer, .cpu);
    }
    try testing.expect(renderer.failures >= 3);
}

test "when the injected failures stop, the GPU takes the window over, and the picture stays the CPU's within one step" {
    // The window warns of the fallback that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var context = try initContext();
    defer context.deinit();
    context.injectFailures(.{ .builds = std.math.maxInt(u32) });
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer = try startWindow(&frames, &context);
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);

    try frames.draw(&renderer);
    try frames.loop.waitForWake();
    try renderer.redraw(frames.scene());
    for (0..3) |_| {
        try frames.advance();
        try frames.draw(&renderer);
    }
    try frames.expectShown(&renderer, .cpu);
    const on_cpu = try shown(&renderer);
    defer gpa.free(on_cpu);

    context.injectFailures(.{});
    try frames.loop.untilTakenOver(&renderer, frames.scene());
    try frames.expectShown(&renderer, .gpu);
    const on_gpu = try shown(&renderer);
    defer gpa.free(on_gpu);
    try testing.expect(largestDifference(on_cpu, on_gpu) <= tolerance);
    try testing.expectEqual(null, renderer.stand_in);

    for (0..2) |_| {
        try frames.advance();
        try frames.draw(&renderer);
        try frames.expectShown(&renderer, .gpu);
    }
}

test "a window whose Vulkan renderer never fails takes over at the first frame after it is built" {
    var context = try initContext();
    defer context.deinit();
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer = try startWindow(&frames, &context);
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);

    try frames.draw(&renderer);
    try frames.expectShown(&renderer, .cpu);
    try frames.loop.waitForWake();
    try testing.expect(renderer.needsRedraw());
    try renderer.redraw(frames.scene());
    try frames.expectShown(&renderer, .gpu);
    try testing.expectEqual(null, renderer.stand_in);
    try testing.expectEqual(0, renderer.failures);

    var second_frames: Frames = undefined;
    try second_frames.init();
    defer second_frames.deinit();
    var second = try Renderer.init(gpa, io, &context, .headless, second_frames.size());
    defer second.deinit();
    try testing.expectEqual(.gpu, drawerOf(&second));
}

test "a window whose first frame comes before the build takes over at its next frame" {
    var context = try initContext();
    defer context.deinit();
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer = try startWindow(&frames, &context);
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);

    try frames.draw(&renderer);
    try frames.loop.waitForWake();
    try frames.advance();
    try frames.draw(&renderer);
    try frames.expectShown(&renderer, .gpu);
    try testing.expectEqual(null, renderer.stand_in);
}

test "a steady frame allocates nothing, on the CPU while the GPU fails and on the GPU after" {
    // The window warns of the fallback that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var context = try initContext();
    defer context.deinit();
    // The retry waits for as long as the test runs, and the window's
    // `deinit` stops it in its wait.
    context.first_retry = .fromSeconds(3600);
    context.injectFailures(.{ .builds = 1 });

    var on_cpu: testing.FailingAllocator = .init(gpa, .{});
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer: Renderer = try .init(on_cpu.allocator(), io, &context, .headless, frames.size());
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);
    try frames.draw(&renderer);
    try frames.loop.waitForWake();
    try renderer.redraw(frames.scene());
    try expectSteady(&frames, &renderer, &on_cpu, .cpu);

    var on_gpu: testing.FailingAllocator = .init(gpa, .{});
    var second_frames: Frames = undefined;
    try second_frames.init();
    defer second_frames.deinit();
    var second: Renderer = try .init(on_gpu.allocator(), io, &context, .headless, second_frames.size());
    defer second.deinit();
    try expectSteady(&second_frames, &second, &on_gpu, .gpu);
}

/// Draws frames that change only which box is lit until they are warm,
/// then holds each next one to allocating nothing.
fn expectSteady(frames: *Frames, renderer: *Renderer, counting: *testing.FailingAllocator, drawer: Drawer) !void {
    for (0..4) |_| {
        try frames.light();
        try frames.draw(renderer);
    }
    for (0..3) |_| {
        try frames.light();
        const before = counting.*;
        try frames.draw(renderer);
        try frames.expectShown(renderer, drawer);
        try testing.expectEqual(before.allocations, counting.allocations);
        try testing.expectEqual(before.deallocations, counting.deallocations);
        try testing.expectEqual(before.allocated_bytes, counting.allocated_bytes);
        try testing.expectEqual(before.freed_bytes, counting.freed_bytes);
    }
}

test "a first draw that fails once the swapchain exists puts the window back on the CPU, and a retry takes it over" {
    // The window warns of the fallback that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var context = try initContext();
    defer context.deinit();
    context.injectFailures(.{ .first_draws = 1 });
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer = try startWindow(&frames, &context);
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);

    try frames.draw(&renderer);
    try frames.loop.waitForWake();
    try renderer.redraw(frames.scene());
    try frames.expectShown(&renderer, .cpu);
    try testing.expectEqual(1, renderer.failures);
    try frames.advance();
    try frames.draw(&renderer);
    try frames.expectShown(&renderer, .cpu);

    try frames.loop.untilTakenOver(&renderer, frames.scene());
    try frames.expectShown(&renderer, .gpu);
}

test "a window opened once the context is up draws on the CPU when its Vulkan renderer fails to build, and a retry takes it over" {
    // The window warns of the fallback that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var context = try initContext();
    defer context.deinit();
    var first_frames: Frames = undefined;
    try first_frames.init();
    defer first_frames.deinit();
    var first = try startWindow(&first_frames, &context);
    defer first.deinit();
    first.setWake(&first_frames.loop.wake);
    try first_frames.draw(&first);
    try first_frames.loop.untilTakenOver(&first, first_frames.scene());

    context.injectFailures(.{ .builds = 1 });
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer = try startWindow(&frames, &context);
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);
    try frames.draw(&renderer);
    try frames.expectShown(&renderer, .cpu);
    try frames.loop.untilTakenOver(&renderer, frames.scene());
    try frames.expectShown(&renderer, .gpu);
}

test "a renderer with no wake, as a pop-up's, draws on the CPU while its Vulkan renderer fails, and takes over at a frame after a retry" {
    // The window warns of the fallback that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var context = try initContext();
    defer context.deinit();
    context.injectFailures(.{ .builds = 1 });
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer = try startWindow(&frames, &context);
    defer renderer.deinit();

    try frames.draw(&renderer);
    try frames.expectShown(&renderer, .cpu);
    var tries: u32 = 0;
    while (drawerOf(&renderer) == .cpu) : (tries += 1) {
        try testing.expect(tries < 1000);
        try io.sleep(.fromMilliseconds(5), .awake);
        try frames.advance();
        try frames.draw(&renderer);
    }
    try frames.expectShown(&renderer, .gpu);
}

test "with an io that runs no task beside the loop, a window builds its Vulkan renderer itself at a frame after the wait" {
    // The window warns of the fallback that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var context = try initContext();
    defer context.deinit();
    context.injectFailures(.{ .builds = 1 });
    // The window's `io`, whose `concurrent` fails each time, as that of a
    // program with no thread beside its loop. The context keeps its own.
    var alone: Io.Threaded = .init(gpa, .{ .concurrent_limit = .nothing });
    defer alone.deinit();
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer: Renderer = try .init(gpa, alone.io(), &context, .headless, frames.size());
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);

    try frames.draw(&renderer);
    try frames.loop.waitForWake();
    try renderer.redraw(frames.scene());
    try frames.expectShown(&renderer, .cpu);
    var tries: u32 = 0;
    while (drawerOf(&renderer) == .cpu) : (tries += 1) {
        try testing.expect(tries < 1000);
        try io.sleep(.fromMilliseconds(5), .awake);
        try frames.light();
        try frames.draw(&renderer);
    }
    try frames.expectShown(&renderer, .gpu);
}

test "an error that no wait clears reaches the app" {
    var context = try initContext();
    defer context.deinit();
    context.injectFailures(.{ .builds = 1, .err = error.DeviceLost });
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer = try startWindow(&frames, &context);
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);

    try frames.draw(&renderer);
    try frames.loop.waitForWake();
    try testing.expectError(error.DeviceLost, renderer.redraw(frames.scene()));
    try testing.expectEqual(0, renderer.failures);
}

test "a window that goes while its retry waits stops the retry" {
    // The window warns of the fallback that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var context = try initContext();
    defer context.deinit();
    context.first_retry = .fromSeconds(3600);
    context.injectFailures(.{ .builds = 1 });
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer = try startWindow(&frames, &context);
    var is_gone = false;
    errdefer if (!is_gone) renderer.deinit();
    renderer.setWake(&frames.loop.wake);

    try frames.draw(&renderer);
    try frames.loop.waitForWake();
    try renderer.redraw(frames.scene());
    try testing.expectEqual(.cpu, drawerOf(&renderer));
    const start: Io.Clock.Timestamp = .now(io, .awake);
    renderer.deinit();
    is_gone = true;
    try testing.expect(start.untilNow(io).raw.nanoseconds < std.time.ns_per_s);
}

/// The most a channel of the GPU's picture of an effect group may differ
/// from the CPU's, as `src/backend/vulkan/effects_test.zig` allows: the GPU
/// keeps a group's texture in bytes, and the CPU in floats.
const group_tolerance = 2;

test "a window the GPU took over keeps its last picture while the GPU has no room for a layer, and a try after the wake draws what it declared" {
    // The Vulkan renderer warns of the lack of room that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var context = try initContext();
    defer context.deinit();
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer = try startWindow(&frames, &context);
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);
    try frames.draw(&renderer);
    try frames.loop.untilTakenOver(&renderer, frames.scene());
    try frames.advance();
    try frames.draw(&renderer);
    try frames.expectShown(&renderer, .gpu);
    const last = try shown(&renderer);
    defer gpa.free(last);
    renderer.vulkan.?.first_retry = .fromMilliseconds(1);

    // The filter's group needs a layer, which the GPU has no room for at
    // the draw and at the first try.
    context.injectFailures(.{ .images = 2 });
    frames.state.is_inverted = true;
    try frames.advance();
    try frames.draw(&renderer);
    try testing.expect(renderer.vulkan.?.isHolding());
    const held = try shown(&renderer);
    defer gpa.free(held);
    try testing.expectEqualSlices(u8, last, held);
    try frames.advance();
    try frames.draw(&renderer);

    while (renderer.vulkan.?.isHolding()) {
        try frames.loop.waitForWake();
        if (renderer.needsRedraw()) try renderer.redraw(frames.scene());
    }
    try testing.expectEqual(0, context.shared.injected.images.load(.monotonic));
    const pixels = try shown(&renderer);
    defer gpa.free(pixels);
    try testing.expect(largestDifference(frames.reference.pixels(), pixels) <= group_tolerance);
}

test "a first draw that the GPU has no room for an atlas keeps the window on the CPU, and a retry takes it over" {
    // The window warns of the fallback that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    var context = try initContext();
    defer context.deinit();
    context.injectFailures(.{ .images = 1 });
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer = try startWindow(&frames, &context);
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);

    try frames.draw(&renderer);
    try frames.loop.waitForWake();
    try testing.expect(renderer.needsRedraw());
    try renderer.redraw(frames.scene());
    try frames.expectShown(&renderer, .cpu);
    try testing.expectEqual(1, renderer.failures);
    try frames.loop.untilTakenOver(&renderer, frames.scene());
    try frames.expectShown(&renderer, .gpu);
}

test "a change under a backdrop filter damages the window as far as the blur spreads it, while the CPU draws" {
    // The window warns of the fallback that the test causes.
    testing.log_level = .err;
    defer testing.log_level = .warn;
    // `icon_sizes` brings `wl_shm`, which the CPU's image needs.
    var session: wayland.testing.Session = undefined;
    try session.start(.{ .icon_sizes = &.{} });
    defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    const window = try session.platform.openWindow(.{ .title = "glass", .size = window_size });
    defer session.platform.closeWindow(window);
    _ = try wayland.testing.expectEvent(&session.platform, window, .resize);

    var context = try initContext();
    defer context.deinit();
    context.injectFailures(.{ .builds = std.math.maxInt(u32) });
    var frames: Frames = undefined;
    try frames.initPage(Glass);
    defer frames.deinit();
    var renderer: Renderer = try .init(gpa, io, &context, window.surface(), frames.size());
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);
    try frames.draw(&renderer);
    const before = try shown(&renderer);
    defer gpa.free(before);
    const first = try session.logged();
    defer gpa.free(first);

    try frames.light();
    try frames.draw(&renderer);
    try frames.expectShown(&renderer, .cpu);
    const log = try session.logged();
    defer gpa.free(log);
    var told: zui.scene.Damage = .{};
    var lines = std.mem.tokenizeScalar(u8, log[first.len..], '\n');
    while (lines.next()) |line| {
        var numbers = std.mem.tokenizeScalar(u8, std.mem.cutPrefix(u8, line, "wl_surface.damage_buffer ") orelse continue, ' ');
        var rect: [4]u32 = undefined;
        for (&rect) |*number| number.* = try std.fmt.parseInt(u32, numbers.next().?, 10);
        told.add(.{ .x = rect[0], .y = rect[1], .w = rect[2], .h = rect[3] });
    }
    const width = frames.size()[0];
    const after = std.mem.bytesAsSlice([4]u8, renderer.stand_in.?.software.pixels());
    var changed: usize = 0;
    for (std.mem.bytesAsSlice([4]u8, before), after, 0..) |was, is, index| {
        if (std.mem.eql(u8, &was, &is)) continue;
        changed += 1;
        try testing.expect(told.holds(.{ .x = @intCast(index % width), .y = @intCast(index / width), .w = 1, .h = 1 }));
    }
    // The box alone is 30 by 16.
    try testing.expect(changed > 30 * 16);
}
