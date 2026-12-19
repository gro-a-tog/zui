//! A window whose GPU has no memory for its Vulkan renderer, made so by
//! the failures that `Renderer.Context.injectFailures` injects into the
//! renderer's build, and never by filling the GPU's memory, which the
//! owner's desktop and games share.
//!
//! Each window is headless: its frames drawn on the CPU stay in the CPU's
//! image, where a test reads them, as the window's shared buffer would
//! show them, and those the GPU draws stay in an image of the Vulkan
//! renderer's own, which `readPixels` reads back. A software renderer of
//! the test's own draws every frame too, and is what both are held to, as
//! `src/backend/vulkan/software_test.zig` holds the Vulkan renderer to it.
//!
//! Modelled on `src/backend/vulkan/backdrop_test.zig`, which draws a
//! window's frames with two renderers and compares the pictures.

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

/// What the window shows, which a test changes from one frame to the next.
const State = struct {
    /// The frame's number, written out, so that a later frame uploads
    /// glyphs that no frame before it did.
    count: u32 = 0,
};

/// A page of text and boxes, with a color glyph, so that its frames upload
/// to both atlases.
const Page = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const count = props.state.count;
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(10), .gap = 6, .background = .rgb(0xf4f1ea) });
        defer ui.close(root);
        ui.print("frame {d}", .{count}, .{ .size = 14, .color = .rgb(0x1f2933) });
        ui.write("\u{1F600} hello", .{ .size = 12, .color = .rgb(0x334155) });
        const row = ui.open(.{ .direction = .row, .gap = 4 });
        defer ui.close(row);
        for (0..4) |index| ui.close(ui.open(.{
            .width = .{ .fixed = 18 },
            .height = .{ .fixed = 12 },
            .radius = .all(4),
            .background = if (index == count % 4) .rgb(0xdc2626) else .rgb(0x2563eb),
        }));
    }
};

/// How large the window is, in logical pixels.
const window_size: zui.geometry.Size = .{ .w = 120, .h = 80 };

/// The loop of a window, which waits for the wake that the renderer hands
/// over once the context's thread has built the Vulkan renderer.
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
};

/// A window of `Page` on the testing backend, whose frames the native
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
        frames.* = .{ .window = undefined, .reference = undefined };
        frames.window = try .init(gpa, io, Page, .{ .state = &frames.state }, .{ .size = window_size, .background = .rgb(0xffffff), .has_damage = true });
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
};

test "today a window whose Vulkan renderer fails to build ends with the build's error, its CPU's renderer gone" {
    var context: Renderer.Context = try .init(gpa, io);
    defer context.deinit();
    context.injectFailures(.{ .builds = 1 });
    var frames: Frames = undefined;
    try frames.init();
    defer frames.deinit();
    var renderer: Renderer = try .init(gpa, io, &context, .headless, frames.size());
    defer renderer.deinit();
    renderer.setWake(&frames.loop.wake);

    try frames.draw(&renderer);
    try frames.loop.waitForWake();
    try testing.expect(renderer.needsRedraw());
    try testing.expectError(error.OutOfDeviceMemory, renderer.redraw(frames.scene()));
    try testing.expect(renderer.stand_in.?.software == null);
}
