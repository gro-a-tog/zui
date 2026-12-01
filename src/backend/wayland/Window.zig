//! One window: a `wl_surface` in its part as an `xdg_toplevel`, with the
//! objects that give it a frame and a scale.
//!
//! A window lives at one address from `create` to `destroy`, because its
//! listeners hold a pointer to it.

const Window = @This();

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const posix = std.posix;

const protocols = @import("wayland_protocols");
const wl = protocols.client.wl;
const wp = protocols.client.wp;
const xdg = protocols.client.xdg;
const zxdg = protocols.client.zxdg;
const zui = @import("zui");
const geometry = zui.geometry;
const input = zui.input;

const Connection = @import("Connection.zig");
const libwayland = @import("ffi/libwayland.zig");
const listen = @import("listen.zig").listen;

connection: *Connection,
number: input.WindowId,
wl_surface: *wl.Surface,
xdg_surface: *xdg.Surface,
toplevel: *xdg.Toplevel,
decoration: ?*zxdg.ToplevelDecorationV1,
/// Shows a buffer at the window's logical size, whatever the buffer's own.
viewport: ?*wp.Viewport,
fractional_scale: ?*wp.FractionalScaleV1,
/// The request for a frame that the compositor has not answered yet.
frame_callback: ?*wl.Callback = null,
/// Whether a commit of the window's own has carried `frame_callback`. One
/// that `requestFrameOnPresent` made waits for a commit that the window
/// does not see, the renderer's present.
is_frame_committed: bool = false,
/// The buffer that `fill` attached last.
fill_buffer: ?*wl.Buffer = null,
/// The size in logical pixels.
extent: Extent,
/// What the compositor proposed in the group of events that its next
/// `xdg_surface.configure` ends.
proposed: Proposed = .{},
/// The scale, in 120ths as the fractional-scale protocol counts it.
scale_120: u32 = 120,
/// The scale the compositor was last told the buffers have. It takes 1
/// until told, and only a window with no viewport tells it.
buffer_scale: u31 = 1,
/// Whether the compositor has configured the window. Before that the
/// window may show nothing and its size is only the one asked for.
is_configured: bool = false,
/// Whether the compositor has stopped showing the window, as of the last
/// configure.
is_suspended: bool = false,
/// Whether the compositor draws the window as the one its user works in,
/// as of the last configure. xdg-shell promises no keyboard with it, and
/// `Seat` follows the keyboard.
is_activated: bool = false,
/// Whether the window has the keyboard's focus, as its last `focus` event
/// said, or null before it has said.
is_focused: ?bool = null,
/// The shape the pointer takes over the window.
cursor: zui.backend.Cursor = .default,
/// What the window asks of the input method. Null keeps it off.
text_input: ?input.TextInput = null,

/// A size in whole pixels.
pub const Extent = struct {
    width: u31,
    height: u31,

    /// The size in device pixels of `extent` logical pixels at `scale_120`,
    /// rounded half up as the fractional-scale protocol says, and never
    /// empty.
    pub fn scaled(extent: Extent, scale_120: u32) Extent {
        return .{
            .width = @intCast(@max(1, (@as(u64, extent.width) * scale_120 + 60) / 120)),
            .height = @intCast(@max(1, (@as(u64, extent.height) * scale_120 + 60) / 120)),
        };
    }
};

/// What one group of configure events proposes.
const Proposed = struct {
    /// The size in logical pixels. A zero leaves that dimension to the
    /// window.
    extent: Extent = .{ .width = 0, .height = 0 },
    /// Whether the compositor stops showing the window.
    is_suspended: bool = false,
    /// Whether the compositor activates the window.
    is_activated: bool = false,
};

pub const FillError = Allocator.Error || posix.MemFdCreateError || Io.File.SetLengthError || posix.MMapError || error{
    /// The compositor has no `wl_shm`.
    ShmUnsupported,
};

pub fn create(connection: *Connection, options: zui.backend.WindowOptions) Allocator.Error!*Window {
    const gpa = connection.gpa;
    const window = try gpa.create(Window);
    errdefer gpa.destroy(window);
    try connection.windows.ensureUnusedCapacity(gpa, 1);

    const title = try gpa.dupeSentinel(u8, options.title, 0);
    defer gpa.free(title);

    const wl_surface = try connection.compositor.?.createSurface();
    errdefer wl_surface.destroy();
    const xdg_surface = try connection.wm_base.?.getXdgSurface(wl_surface);
    errdefer xdg_surface.destroy();
    const toplevel = try xdg_surface.getToplevel();
    errdefer toplevel.destroy();
    const decoration = if (connection.decoration_manager) |manager| try manager.getToplevelDecoration(toplevel) else null;
    errdefer if (decoration) |object| object.destroy();
    const viewport = if (connection.viewporter) |viewporter| try viewporter.getViewport(wl_surface) else null;
    errdefer if (viewport) |object| object.destroy();
    // A scale that is not a whole number needs the viewport: the buffer's
    // size is then no whole multiple of the window's.
    const fractional_scale = if (viewport == null) null else if (connection.fractional_scale_manager) |manager|
        try manager.getFractionalScale(wl_surface)
    else
        null;

    window.* = .{
        .connection = connection,
        .number = @fromBackingInt(connection.next_window_id),
        .wl_surface = wl_surface,
        .xdg_surface = xdg_surface,
        .toplevel = toplevel,
        .decoration = decoration,
        .viewport = viewport,
        .fractional_scale = fractional_scale,
        .extent = .{
            .width = @max(1, std.math.lossyCast(u31, @round(options.size.w))),
            .height = @max(1, std.math.lossyCast(u31, @round(options.size.h))),
        },
    };
    connection.next_window_id += 1;
    connection.windows.appendAssumeCapacity(window);

    listen(xdg_surface, window, onXdgSurface);
    listen(toplevel, window, onToplevel);
    if (fractional_scale) |object| {
        listen(object, window, onFractionalScale);
    } else {
        listen(wl_surface, window, onSurface);
    }

    toplevel.setTitle(title);
    toplevel.setAppId(connection.app_id);
    if (decoration) |object| object.setMode(.server_side);
    // A commit with no buffer asks the compositor to configure the window.
    wl_surface.commit();
    return window;
}

pub fn destroy(window: *Window) void {
    const connection = window.connection;
    connection.forget(window);
    if (window.frame_callback) |callback| callback.destroy();
    if (window.fill_buffer) |buffer| buffer.destroy();
    if (window.fractional_scale) |object| object.destroy();
    if (window.viewport) |object| object.destroy();
    // The protocol wants the decoration gone before its toplevel.
    if (window.decoration) |object| object.destroy();
    window.toplevel.destroy();
    window.xdg_surface.destroy();
    window.wl_surface.destroy();
    connection.gpa.destroy(window);
}

pub fn id(window: *const Window) input.WindowId {
    return window.number;
}

/// The size in logical pixels. Until the first `resize` event it is the
/// size the window was opened with.
pub fn size(window: *const Window) geometry.Size {
    return .{ .w = @floatFromInt(window.extent.width), .h = @floatFromInt(window.extent.height) };
}

/// How many device pixels one logical pixel covers in each direction.
pub fn scale(window: *const Window) f32 {
    return @as(f32, @floatFromInt(window.scale_120)) / 120;
}

/// The size in device pixels, which is the size to give the window's
/// buffers.
pub fn pixelSize(window: *const Window) [2]u32 {
    const pixels = window.extent.scaled(window.scale_120);
    return .{ pixels.width, pixels.height };
}

pub fn surface(window: *Window) zui.backend.Surface {
    return libwayland.toBackend(window.connection.display, window.wl_surface);
}

/// Whether the compositor has stopped showing the window, as when another
/// window covers it or the screen is locked. xdg-shell says so from
/// version 6 on, so a window is shown always on a compositor that offers an
/// older one or never suspends a window. `wait` returns when the compositor
/// shows the window again.
pub fn isSuspended(window: *const Window) bool {
    return window.is_suspended;
}

/// Asks the compositor to say when it will take another frame. A
/// `frame_ready` event follows, once, however often this is called before
/// it. A window that has shown nothing yet gets none, so draw the first
/// frame on the first `resize`.
///
/// This commits the surface, because a compositor only hears the request
/// with a commit, and one made after the frame was drawn would otherwise
/// wait for the next frame that never comes. So it also sends a request
/// that `requestFrameOnPresent` left for a present that never came.
pub fn requestFrame(window: *Window) void {
    if (window.frame_callback == null) window.askFrame() catch |err| return window.connection.fail(err);
    if (window.is_frame_committed) return;
    window.wl_surface.commit();
    window.is_frame_committed = true;
}

/// Asks the compositor to say when it takes the frame that the window's
/// renderer presents next, as `requestFrame` asks for any frame. A
/// `frame_ready` event follows, once. The request waits for the next commit
/// of the surface, which the present makes, so call this before handing
/// the renderer the frame. A request already on its way stays the only
/// one.
///
/// A driver that presents in FIFO order waits in each present for the
/// compositor to take the frame before, and a compositor takes no frame of
/// a window it hides. A renderer that gets its next frame only once the
/// answer has come never waits there, however long the window stays
/// hidden, and the rest of the app goes on.
///
/// A frame that reaches no present, because it showed nothing new or its
/// present failed, carries nothing: `requestFrame` then sends the request.
/// Call that only once the renderer is done with the frame, since a commit
/// from this thread in the middle of a present would show the present's
/// buffer early.
pub fn requestFrameOnPresent(window: *Window) void {
    if (window.frame_callback != null) return;
    window.askFrame() catch |err| return window.connection.fail(err);
}

/// Makes a request for a frame that the next commit carries.
fn askFrame(window: *Window) Allocator.Error!void {
    assert(window.frame_callback == null);
    const callback = try window.wl_surface.frame();
    listen(callback, window, onFrame);
    window.frame_callback = callback;
    window.is_frame_committed = false;
}

/// Makes `wait` return. Any thread may call this.
/// Puts a copy of `text` on `selection`, as of the last input event the
/// seat reported. Nothing happens where the compositor lacks the selection.
pub fn copy(window: *Window, selection: input.Selection, text: []const u8) Allocator.Error!void {
    const connection = window.connection;
    try connection.selections.copy(selection, text, connection.seat.serial);
}

/// Asks for the text on `selection`. A `paste` event for the window follows
/// once the other client has written all of it, with empty text when the
/// selection holds none or the compositor lacks it.
pub fn requestPaste(window: *Window, selection: input.Selection) void {
    window.connection.selections.requestPaste(window.number, selection);
}

/// Turns the input method on for the window, with its caret, or off with
/// null. It is on only while the compositor has put it on this window.
pub fn setTextInput(window: *Window, text_input: ?input.TextInput) void {
    window.text_input = text_input;
    if (window.connection.input_method.focus == window) window.connection.input_method.update();
}

pub fn wake(window: *Window) void {
    window.connection.wake.set();
}

/// Gives the pointer `shape` while it is over the window, at once when it
/// is there now and each time it enters, through `wp_cursor_shape_v1`. A
/// compositor without that protocol keeps its own image.
pub fn setCursor(window: *Window, shape: zui.backend.Cursor) void {
    window.cursor = shape;
    window.connection.seat.showCursor(window);
}

/// Shows `color` over the whole window, from memory shared with the
/// compositor. Its alpha is ignored. A window appears on screen with its
/// first buffer, so this shows a window that no renderer draws yet.
///
/// The compositor rejects a buffer on a window it has not configured, so
/// call this after the window's first `resize` event, and again after each
/// later one.
pub fn fill(window: *Window, color: geometry.Color) FillError!void {
    assert(window.is_configured);
    const connection = window.connection;
    const shm = connection.shm orelse return error.ShmUnsupported;
    const pixels = window.extent.scaled(window.scale_120);
    // `wl_shm` counts bytes in an `i32`.
    const stride = std.math.mul(u31, 4, pixels.width) catch return error.FileTooBig;
    const len = std.math.mul(u31, stride, pixels.height) catch return error.FileTooBig;

    const fd = try posix.memfd_create("zui-fill", std.os.linux.MFD.CLOEXEC);
    const file: Io.File = .{ .handle = fd, .flags = .{ .nonblocking = false } };
    defer file.close(connection.io);
    try file.setLength(connection.io, len);
    {
        const bytes = try posix.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, fd, 0);
        defer posix.munmap(bytes);
        @memset(std.mem.bytesAsSlice([4]u8, bytes), .{ color.b, color.g, color.r, 0xff });
    }

    const pool = try shm.createPool(fd, len);
    defer pool.destroy();
    const buffer = try pool.createBuffer(0, pixels.width, pixels.height, stride, .xrgb8888);

    window.wl_surface.attach(buffer, 0, 0);
    // All of the buffer differs from the last one. A surface older than
    // version 4 has no `damage_buffer`, and takes the same in its own
    // coordinates.
    const all = std.math.maxInt(i32);
    if (window.wl_surface.getVersion() >= 4) {
        window.wl_surface.damageBuffer(0, 0, all, all);
    } else {
        window.wl_surface.damage(0, 0, all, all);
    }
    window.wl_surface.commit();
    if (window.fill_buffer) |old| old.destroy();
    window.fill_buffer = buffer;
}

/// A configure proposes a size in logical pixels, and a zero leaves that
/// dimension to the window. The `xdg_surface.configure` that follows ends
/// the group of events that describe the window's new state.
fn onToplevel(window: *Window, event: xdg.Toplevel.Event) void {
    switch (event) {
        .configure => |configure| {
            const states = configure.states.slice(xdg.Toplevel.State);
            window.proposed = .{
                .extent = .{
                    .width = std.math.lossyCast(u31, configure.width),
                    .height = std.math.lossyCast(u31, configure.height),
                },
                .is_suspended = std.mem.findScalar(xdg.Toplevel.State, states, .suspended) != null,
                .is_activated = std.mem.findScalar(xdg.Toplevel.State, states, .activated) != null,
            };
        },
        .close => window.connection.push(window, .close_requested),
        .configure_bounds, .wm_capabilities => {},
    }
}

fn onXdgSurface(window: *Window, event: xdg.Surface.Event) void {
    switch (event) {
        .configure => |configure| {
            window.xdg_surface.ackConfigure(configure.serial);
            window.configured();
        },
    }
}

/// Takes on what the group of events that a configure ends proposed.
fn configured(window: *Window) void {
    const proposed = window.proposed;
    // An app draws nothing while the window is suspended, so what changed
    // meanwhile waits for a turn of its loop.
    if (window.is_suspended and !proposed.is_suspended) window.wake();
    window.is_suspended = proposed.is_suspended;
    window.is_activated = proposed.is_activated;
    const extent: Extent = .{
        .width = if (proposed.extent.width != 0) proposed.extent.width else window.extent.width,
        .height = if (proposed.extent.height != 0) proposed.extent.height else window.extent.height,
    };
    if (!window.is_configured or !std.meta.eql(extent, window.extent)) {
        window.is_configured = true;
        window.extent = extent;
        window.resized();
    }
    window.reportFocus();
}

/// Reports the window's focus with a `focus` event, the first time and
/// whenever it differs from the last report. The window has the focus
/// while the compositor activates it or the seat's keyboard is on it: a
/// compositor that says nothing of the one still sends the other, and cage
/// sends both.
pub fn reportFocus(window: *Window) void {
    const is_focused = window.is_activated or window.connection.seat.keyboard_focus == window;
    if (window.is_focused == is_focused) return;
    window.is_focused = is_focused;
    window.connection.push(window, .{ .focus = is_focused });
}

/// The scale to draw at comes in 120ths: 180 is one and a half.
fn onFractionalScale(window: *Window, event: wp.FractionalScaleV1.Event) void {
    switch (event) {
        .preferred_scale => |preferred| window.setScale(preferred.scale),
    }
}

/// A surface of version 6 says which integer scale it prefers. An older
/// one never does, and the window keeps the scale 1.
fn onSurface(window: *Window, event: wl.Surface.Event) void {
    switch (event) {
        .preferred_buffer_scale => |preferred| window.setScale(120 * std.math.lossyCast(u32, @max(1, preferred.factor))),
        .enter, .leave, .preferred_buffer_transform => {},
    }
}

fn onFrame(window: *Window, event: wl.Callback.Event) void {
    switch (event) {
        .done => {
            window.frame_callback.?.destroy();
            window.frame_callback = null;
            window.connection.push(window, .frame_ready);
        },
    }
}

fn setScale(window: *Window, scale_120: u32) void {
    if (scale_120 == window.scale_120) return;
    window.scale_120 = scale_120;
    // The first configure reports the scale along with the size.
    if (window.is_configured) window.resized();
}

/// Tells the compositor how the window's buffers map to its logical size,
/// and reports the size and the scale. The mapping takes effect with the
/// next commit, which is the one that brings a buffer of the new size.
fn resized(window: *Window) void {
    if (window.viewport) |viewport| {
        viewport.setDestination(window.extent.width, window.extent.height);
    } else {
        // With no viewport the scale is a whole number.
        const buffer_scale: u31 = @intCast(window.scale_120 / 120);
        if (buffer_scale != window.buffer_scale) {
            window.wl_surface.setBufferScale(buffer_scale);
            window.buffer_scale = buffer_scale;
        }
    }
    window.connection.push(window, .{ .resize = .{ .size = window.size(), .scale = window.scale() } });
}

test "Extent.scaled rounds half up" {
    const extent: Extent = .{ .width = 1280, .height = 721 };
    try std.testing.expectEqual(extent, extent.scaled(120));
    try std.testing.expectEqual(Extent{ .width = 2560, .height = 1442 }, extent.scaled(240));
    // 721 logical pixels at one and a half are 1081.5 device pixels.
    try std.testing.expectEqual(Extent{ .width = 1920, .height = 1082 }, extent.scaled(180));
    // 721 at one and a quarter are 901.25.
    try std.testing.expectEqual(Extent{ .width = 1600, .height = 901 }, extent.scaled(150));
    const dot: Extent = .{ .width = 1, .height = 1 };
    try std.testing.expectEqual(dot, dot.scaled(30));
}

const display_test = @import("test.zig");

test "a scale that is not a whole number" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "fractional scale" });
    defer platform.closeWindow(window);
    const first = try display_test.expectEvent(&platform, window, .resize);
    // Only a viewport shows a buffer one and a half times the window's size.
    if (window.viewport == null) return error.SkipZigTest;

    // The compositor of the tests has no fractional-scale global, so this
    // hands the window what a `wp_fractional_scale_v1` would report.
    onFractionalScale(window, .{ .preferred_scale = .{ .scale = 180 } });
    const scaled = try display_test.expectEvent(&platform, window, .resize);
    try std.testing.expectEqual(first.size, scaled.size);
    try std.testing.expectEqual(1.5, scaled.scale);
    try std.testing.expectEqual(1.5, window.scale());
    const expected = window.extent.scaled(180);
    try std.testing.expectEqual([2]u32{ expected.width, expected.height }, window.pixelSize());
    try std.testing.expect(window.pixelSize()[0] > window.extent.width);

    // The same scale again is no news.
    onFractionalScale(window, .{ .preferred_scale = .{ .scale = 180 } });
    try display_test.expectNoEvent(&platform, window, .resize);

    // The compositor takes the larger buffer and still sends frames. This
    // comes last: once the window shows, the compositor of the tests says
    // which whole-number scale it prefers, and that would undo the scale
    // set by hand.
    try window.fill(.rgb(0x663399));
    window.requestFrame();
    try display_test.expectEvent(&platform, window, .frame_ready);
}

/// The array of states that an `xdg_toplevel.configure` carries. It points
/// at `states`.
fn statesArray(states: []xdg.Toplevel.State) wl.Array {
    const bytes = std.mem.sliceAsBytes(states);
    return .{ .size = bytes.len, .alloc = bytes.len, .data = bytes.ptr };
}

test "a suspended window, and the wait that ends when it is shown again" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "suspended" });
    defer platform.closeWindow(window);
    const first = try display_test.expectEvent(&platform, window, .resize);
    try std.testing.expect(!window.isSuspended());

    // cage 0.3.1 offers xdg-shell 5, which cannot suspend a window, so this
    // hands the window what 6 would: an `xdg_toplevel.configure` whose
    // states hold `suspended`, and the end of the group, which the listener
    // of `xdg_surface.configure` reaches once it has acknowledged the group
    // to the compositor.
    var hidden = [_]xdg.Toplevel.State{ .activated, .suspended };
    var hidden_states = statesArray(&hidden);
    onToplevel(window, .{ .configure = .{ .width = 0, .height = 0, .states = &hidden_states } });
    try std.testing.expect(!window.isSuspended());
    window.configured();
    try std.testing.expect(window.isSuspended());
    try std.testing.expectEqual(first.size, window.size());
    try display_test.expectNoEvent(&platform, window, .resize);

    var shown = [_]xdg.Toplevel.State{.activated};
    var shown_states = statesArray(&shown);
    onToplevel(window, .{ .configure = .{ .width = 0, .height = 0, .states = &shown_states } });
    window.configured();
    try std.testing.expect(!window.isSuspended());
    // The window has no event to report, so only its coming back ends this.
    var envelopes: [4]input.Envelope = undefined;
    const start = Io.Clock.awake.now(std.testing.io);
    while (try platform.wait(display_test.milliseconds(5000), &envelopes) != 0) {}
    try std.testing.expect(start.untilNow(std.testing.io, .awake).toMilliseconds() < 2000);
}

test "a configure that activates the window reports the focus, and one that does not reports its loss" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "activated" });
    defer platform.closeWindow(window);
    // The first configure says the focus along with the size. A window that
    // has shown nothing has neither the compositor's activation nor the
    // keyboard.
    _ = try display_test.expectEvent(&platform, window, .resize);
    try std.testing.expect(!try display_test.expectEvent(&platform, window, .focus));

    // The compositor of the tests activates no window that shows nothing,
    // so this hands the window the configures of one that it does: the
    // states, and the end of the group.
    var active = [_]xdg.Toplevel.State{ .maximized, .activated };
    var active_states = statesArray(&active);
    onToplevel(window, .{ .configure = .{ .width = 0, .height = 0, .states = &active_states } });
    window.configured();
    try std.testing.expect(try display_test.expectEvent(&platform, window, .focus));
    // A configure that changes nothing of it is no news.
    onToplevel(window, .{ .configure = .{ .width = 0, .height = 0, .states = &active_states } });
    window.configured();
    try display_test.expectNoEvent(&platform, window, .focus);

    var inactive = [_]xdg.Toplevel.State{.maximized};
    var inactive_states = statesArray(&inactive);
    onToplevel(window, .{ .configure = .{ .width = 0, .height = 0, .states = &inactive_states } });
    window.configured();
    try std.testing.expect(!try display_test.expectEvent(&platform, window, .focus));
    try display_test.expectNoEvent(&platform, window, .resize);
}

/// Hands out events until the last `focus` event of each of `windows` has
/// said what `expected` says at the same index, and fails when five seconds
/// pass first. Other events are dropped.
fn expectFocus(platform: *@import("Platform.zig"), windows: []const *const Window, expected: []const bool) !void {
    var reported: [4]?bool = @splat(null);
    const deadline = display_test.milliseconds(5000).toDeadline(std.testing.io);
    var envelopes: [1]input.Envelope = undefined;
    while (true) {
        var is_done = true;
        for (reported[0..windows.len], expected) |said, wanted| is_done = is_done and said == wanted;
        if (is_done) return;
        if (try platform.wait(deadline, &envelopes) == 0) return error.TestExpectedEvent;
        const envelope = envelopes[0];
        if (envelope.event != .focus) continue;
        for (windows, 0..) |window, i| {
            if (window.id() == envelope.window) reported[i] = envelope.event.focus;
        }
    }
}

test "the newest window that shows has the focus, and the one under it has it again when that closes" {
    var platform = try display_test.connect();
    defer platform.deinit();
    if (platform.connection.seat.proxy == null) return error.SkipZigTest;
    const window = try platform.openWindow(.{ .title = "under" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    // A window that shows something is mapped, and cage gives it the
    // keyboard and activates it.
    try window.fill(.rgb(0x445566));
    try expectFocus(&platform, &.{window}, &.{true});

    const cover = try platform.openWindow(.{ .title = "cover" });
    {
        errdefer platform.closeWindow(cover);
        _ = try display_test.expectEvent(&platform, cover, .resize);
        try cover.fill(.rgb(0x663399));
        try expectFocus(&platform, &.{ window, cover }, &.{ false, true });
        try std.testing.expectEqual(cover, platform.connection.seat.keyboard_focus);
    }
    platform.closeWindow(cover);
    try expectFocus(&platform, &.{window}, &.{true});
    try std.testing.expectEqual(window, platform.connection.seat.keyboard_focus);
}

// That is what a window that cage 0.3.1 covers gets: cage offers xdg-shell
// 5, so it cannot say that it hides the window, and it answers no frame
// callback of the window until it shows it again. A driver that presents in
// FIFO mode waits in each present for the answer to the frame before, so a
// loop that handed the renderer frames at its own pace blocked behind the
// worker until the window showed again, as
// .audit/probes/hidden-windows/findings.md records. The loop now asks with
// `requestFrameOnPresent` before each frame and draws the next only once
// the answer has come, so a covered window draws once more and waits.
test "a window that another covers is not told, and gets no frame until it shows again" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "covered" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    try window.fill(.rgb(0x445566));
    window.requestFrame();
    try display_test.expectEvent(&platform, window, .frame_ready);

    // cage shows the newest window and nothing under it.
    const cover = try platform.openWindow(.{ .title = "cover" });
    {
        errdefer platform.closeWindow(cover);
        _ = try display_test.expectEvent(&platform, cover, .resize);
        try cover.fill(.rgb(0x663399));
        try display_test.roundtrip(&platform);
        window.requestFrame();
        try display_test.expectNoEvent(&platform, window, .frame_ready);
        try std.testing.expect(!window.isSuspended());
    }
    platform.closeWindow(cover);
    try display_test.expectEvent(&platform, window, .frame_ready);
}

test "a request that a present is to carry waits for the next commit, and requestFrame sends one that none carried" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "on present" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    try window.fill(.rgb(0x336699));
    window.requestFrame();
    try display_test.expectEvent(&platform, window, .frame_ready);

    // Nothing commits the surface, so the compositor has not heard it.
    window.requestFrameOnPresent();
    try display_test.roundtrip(&platform);
    try display_test.expectNoEvent(&platform, window, .frame_ready);
    // The commit that brings the next buffer carries it, as a present's
    // does, and a second request before the answer adds none.
    window.requestFrameOnPresent();
    try window.fill(.rgb(0x663399));
    try display_test.expectEvent(&platform, window, .frame_ready);
    try display_test.expectNoEvent(&platform, window, .frame_ready);

    // A frame that reached no present: the window commits the request
    // itself, once.
    window.requestFrameOnPresent();
    window.requestFrame();
    window.requestFrame();
    try display_test.expectEvent(&platform, window, .frame_ready);
    try display_test.expectNoEvent(&platform, window, .frame_ready);
}
