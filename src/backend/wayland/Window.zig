//! One window: a `wl_surface` as an `xdg_toplevel`, with the objects that
//! give it a frame and a scale. A group of configure events reaches the app
//! as one `state` event, and xdg-foreign's handle puts the portal's dialogs
//! above it. Idle inhibition, the bell and the icon need their globals. A
//! window lives at one address, since its listeners point at it.

const Window = @This();

const std = @import("std");
const assert = std.safety.assert;
const Allocator = std.mem.Allocator;
const Io = std.Io;

const protocols = @import("wayland_protocols");
const wl = protocols.client.wl;
const wp = protocols.client.wp;
const xdg = protocols.client.xdg;
const zwp = protocols.client.zwp;
const zxdg = protocols.client.zxdg;
const zui = @import("zui");
const geometry = zui.geometry;
const input = zui.input;
const windowing = zui.windowing;

const Backdrop = @import("Backdrop.zig");
const Connection = @import("Connection.zig");
const Icon = @import("Icon.zig");
const Presentation = @import("Presentation.zig");
const SharedImage = @import("SharedImage.zig");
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
/// The frames whose presentation the window waits to hear of.
presentation: Presentation = .{},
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
/// Who draws the decorations, as the compositor last configured them. A
/// window with no decoration object draws its own.
decorations: windowing.Decorations,
/// What the compositor lets the window ask for, as `wm_capabilities` last
/// said. A compositor that never says lets it ask for everything.
controls: windowing.Controls = .all,
/// The state the window last reported, or null before it has.
reported: ?windowing.State = null,
/// The displays the surface is on.
entered: windowing.DisplaySet = .empty,
/// The token that a request for attention waits for.
activation_token: ?*xdg.ActivationTokenV1 = null,
/// The window's toplevel as xdg-foreign exports it, or null on a
/// compositor without `zxdg_exporter_v2`.
exported: ?*zxdg.ExportedV2 = null,
/// `wayland:` and the handle that `zxdg_exported_v2.handle` gave, which
/// `windowIdentifier` hands out, or empty until the handle comes.
identifier: std.ArrayList(u8) = .empty,
/// The shape the pointer takes over the window.
cursor: zui.backend.Cursor = .default,
/// Whether the window's user types, which hides the pointer over it until
/// it moves.
is_cursor_hidden: bool = false,
/// What the window asks of the input method. Null keeps it off.
text_input: ?input.TextInput = null,
/// What the window asks of the compositor behind its page.
backdrop: Backdrop = .{},
/// The inhibitor that keeps the screen awake while the surface shows, from
/// a hold of the app's to its release.
idle_inhibitor: ?*zwp.IdleInhibitorV1 = null,
/// The window's icon, which goes again at each new list of sizes and each
/// new scale.
icon: Icon = .{},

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
    /// Every state the configure named.
    state: windowing.State = .{},
};

pub const FillError = SharedImage.AttachError || error{
    /// The compositor has no `wl_shm`.
    ShmUnsupported,
    /// The window's pixels take more bytes than `wl_shm` counts.
    FileTooBig,
};

pub fn create(connection: *Connection, options: zui.backend.WindowOptions) Allocator.Error!*Window {
    const gpa = connection.gpa;
    const window = try gpa.create(Window);
    errdefer gpa.destroy(window);
    try connection.windows.ensureUnusedCapacity(gpa, 1);

    const title = try gpa.dupeSentinel(u8, options.title, 0);
    defer gpa.free(title);
    const app_id = if (options.app_id) |named| try gpa.dupeSentinel(u8, named, 0) else null;
    defer if (app_id) |owned| gpa.free(owned);
    var icon: Icon = .{};
    errdefer icon.deinit(gpa);
    try icon.copy(gpa, options.icon);

    const wl_surface = try connection.compositor.?.createSurface();
    errdefer wl_surface.destroy();
    const xdg_surface = try connection.wm_base.?.getXdgSurface(wl_surface);
    errdefer xdg_surface.destroy();
    const toplevel = try xdg_surface.getToplevel();
    errdefer toplevel.destroy();
    // A toplevel with no decoration object draws its own, as xdg-decoration
    // says, so an app that asks for zui's decorations makes none.
    const decoration = if (options.decorations == .client) null else if (connection.decoration_manager) |manager|
        try manager.getToplevelDecoration(toplevel)
    else
        null;
    errdefer if (decoration) |object| object.destroy();
    const viewport = if (connection.viewporter) |viewporter| try viewporter.getViewport(wl_surface) else null;
    errdefer if (viewport) |object| object.destroy();
    // A scale that is not a whole number needs the viewport: the buffer's
    // size is then no whole multiple of the window's.
    const fractional_scale = if (viewport == null) null else if (connection.fractional_scale_manager) |manager|
        try manager.getFractionalScale(wl_surface)
    else
        null;
    errdefer if (fractional_scale) |object| object.destroy();
    // The compositor sends the handle at once, so it is there by the first
    // configure, before any body can ask for a dialog.
    const exported = if (connection.exporter) |exporter| try exporter.exportToplevel(wl_surface) else null;

    window.* = .{
        .connection = connection,
        .number = @fromBackingInt(connection.next_window_id),
        .wl_surface = wl_surface,
        .xdg_surface = xdg_surface,
        .toplevel = toplevel,
        .decoration = decoration,
        .decorations = if (decoration == null) .client else .server,
        .viewport = viewport,
        .fractional_scale = fractional_scale,
        .exported = exported,
        .icon = icon,
        .extent = .{
            .width = @max(1, std.math.lossyCast(u31, @round(options.size.w))),
            .height = @max(1, std.math.lossyCast(u31, @round(options.size.h))),
        },
    };
    connection.next_window_id += 1;
    connection.windows.appendAssumeCapacity(window);

    listen(xdg_surface, window, onXdgSurface);
    listen(toplevel, window, onToplevel);
    // The surface says which displays it is on, and, with no fractional
    // scale, which scale it prefers.
    listen(wl_surface, window, onSurface);
    if (fractional_scale) |object| listen(object, window, onFractionalScale);

    toplevel.setTitle(title);
    toplevel.setAppId(if (app_id) |owned| owned.ptr else connection.app_id.ptr);
    if (options.parent) |parent| for (connection.windows.items) |other| {
        if (other.number == parent) toplevel.setParent(other.toplevel);
    };
    const fixed: ?geometry.Size = if (options.is_resizable) null else options.size;
    if (fixed orelse options.min_size) |least| toplevel.setMinSize(wholePixels(least.w), wholePixels(least.h));
    if (fixed orelse options.max_size) |most| toplevel.setMaxSize(wholePixels(most.w), wholePixels(most.h));
    if (options.maximized) toplevel.setMaximized();
    if (options.fullscreen) toplevel.setFullscreen(null);
    // The commit below carries it, before the window shows.
    if (window.icon.kind != .none) window.icon.apply(connection, toplevel, 1) catch |err| connection.fail(err);
    if (decoration) |object| {
        listen(object, window, onDecoration);
        object.setMode(.server_side);
    }
    if (exported) |object| listen(object, window, onExported);
    // A commit with no buffer asks the compositor to configure the window.
    wl_surface.commit();
    return window;
}

pub fn destroy(window: *Window) void {
    const connection = window.connection;
    connection.forget(window);
    if (window.activation_token) |token| token.destroy();
    if (window.exported) |exported| exported.destroy();
    if (window.idle_inhibitor) |inhibitor| inhibitor.destroy();
    window.icon.deinit(connection.gpa);
    window.backdrop.deinit();
    window.identifier.deinit(connection.gpa);
    if (window.frame_callback) |callback| callback.destroy();
    window.presentation.deinit();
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
/// frame on the first `resize`. This commits the surface, since the
/// compositor hears the request only with a commit.
pub fn requestFrame(window: *Window) void {
    if (window.frame_callback == null) window.askFrame() catch |err| return window.connection.fail(err);
    if (window.is_frame_committed) return;
    window.wl_surface.commit();
    window.is_frame_committed = true;
}

/// Asks the compositor to say when it takes the frame that the window's
/// renderer presents next. A `frame_ready` event follows, once. Call it
/// before handing the renderer the frame, so that the present's commit
/// carries it: a renderer that waits for the answer never blocks in a FIFO
/// present while the compositor hides the window. A frame that reaches no
/// present carries nothing, and `requestFrame` then sends the request once
/// the renderer is done with the frame.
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
    try Presentation.request(window);
}

/// The identifier by which the desktop portal puts a dialog above the
/// window, in the form its "Window Identifiers" give: `wayland:` and the
/// handle xdg-foreign exported. It is empty on a compositor without
/// xdg-foreign and until the compositor has sent the handle, and the slice
/// holds until the window is destroyed.
pub fn windowIdentifier(window: *Window) []const u8 {
    return window.identifier.items;
}

fn onExported(window: *Window, event: zxdg.ExportedV2.Event) void {
    switch (event) {
        .handle => |exported| {
            const gpa = window.connection.gpa;
            const handle = std.mem.span(exported.handle);
            window.identifier.clearRetainingCapacity();
            window.identifier.ensureTotalCapacity(gpa, prefix.len + handle.len) catch |err| return window.connection.fail(err);
            window.identifier.appendSliceAssumeCapacity(prefix);
            window.identifier.appendSliceAssumeCapacity(handle);
        },
    }
}

/// What "Window Identifiers" of the XDG desktop portal put before a
/// Wayland handle.
const prefix = "wayland:";

/// Puts a copy of `text` on `selection`, as of the last input event the
/// seat reported. Nothing happens where the compositor lacks the selection.
pub fn copy(window: *Window, selection: input.Selection, text: []const u8) Allocator.Error!void {
    const connection = window.connection;
    try connection.selections.copy(selection, .text, text, connection.seat.serial);
}

/// Asks for the text on `selection`. A `paste` event for the window follows
/// once the other client has written all of it, with empty text when the
/// selection holds none or the compositor lacks it.
pub fn requestPaste(window: *Window, selection: input.Selection) void {
    window.requestPasteOf(selection, .initOne(.text), .best);
}

/// Puts a copy of `bytes`, a picture or files as `content` says, on
/// `selection`, as `copy` puts text there.
pub fn copyContent(window: *Window, selection: input.Selection, content: zui.desktop.Content, bytes: []const u8) Allocator.Error!void {
    const connection = window.connection;
    try connection.selections.copy(selection, content, bytes, connection.seat.serial);
}

/// Asks for what is on `selection`, of the kind among `accepted` that it
/// has and `order` takes, as `zui.desktop.bestContent` chooses. A `paste`
/// event of that kind follows, or one of empty text when the selection
/// holds none of them.
pub fn requestPasteOf(window: *Window, selection: input.Selection, accepted: zui.desktop.Contents, order: zui.desktop.PasteOrder) void {
    window.connection.selections.requestPaste(window.number, selection, accepted, order);
}

/// Hands the compositor a drag of `bytes`, files or text as `offer` says,
/// that left the window, with `wl_data_device.start_drag` and the serial
/// of the press that started it. The compositor takes the pointer, which
/// ends the window's own drag, and carries the drag on to whatever program
/// the user takes it to.
pub fn startDrag(window: *Window, offer: input.Event.Offer, bytes: []const u8) Allocator.Error!void {
    const connection = window.connection;
    try connection.selections.drags.start(window, offer, bytes, connection.seat.press_serial);
}

/// Turns the input method on for the window, with its caret, or off with
/// null. It is on only while the compositor has put it on this window.
pub fn setTextInput(window: *Window, text_input: ?input.TextInput) void {
    window.text_input = text_input;
    if (window.connection.input_method.focus == window) window.connection.input_method.update();
}

/// Asks the compositor for `backdrop` behind the window's page, from the
/// surface's next commit, with the region it blurs rounded by
/// `corner_radius` logical pixels while the window floats. What the
/// compositor cannot do it leaves out, as `windowing.Backdrop` says, and
/// the window's `state` says whether it blurs.
pub fn setBackdrop(window: *Window, backdrop: windowing.Backdrop, corner_radius: f32) Allocator.Error!void {
    window.backdrop.asked = backdrop;
    window.backdrop.corner_radius = corner_radius;
    try window.applyBackdrop();
    if (window.is_configured) window.reportState();
}

/// Sends what the window's backdrop needs at its size and state now.
fn applyBackdrop(window: *Window) Allocator.Error!void {
    try window.backdrop.apply(window.connection, window.wl_surface, window.extent.width, window.extent.height, window.proposed.state.isFloating());
}

/// Takes the way to blur that the compositor offers now, which changed.
pub fn followBackdrop(window: *Window) void {
    window.applyBackdrop() catch |err| window.connection.fail(err);
    if (window.is_configured) window.reportState();
}

/// Makes `wait` return. Any thread may call this.
pub fn wake(window: *Window) void {
    window.connection.wake.set();
}

/// Gives the pointer `shape` while it is over the window, at once when it
/// is there now and each time it enters, through `wp_cursor_shape_v1`. A
/// compositor without that protocol keeps its own image.
pub fn setCursor(window: *Window, shape: zui.backend.Cursor) void {
    window.cursor = shape;
    // A hidden pointer takes the shape when it shows again.
    if (!window.is_cursor_hidden) window.connection.seat.showCursor(window);
}

/// Hides the pointer while it is over the window, as a text field does
/// while its user types, or shows it again in the shape `setCursor` gave
/// it.
pub fn setCursorHidden(window: *Window, is_hidden: bool) void {
    window.is_cursor_hidden = is_hidden;
    window.connection.seat.showCursor(window);
}

/// Asks the compositor for what `request` names, through the xdg-shell
/// request of the same name. A move, a resize and the window menu take the
/// serial of the seat's last input event, which is the press that starts
/// them when the app asks in the event of the press or of a drag that
/// follows it, and do nothing on a compositor with no seat.
pub fn control(window: *Window, request: windowing.Request) Allocator.Error!void {
    const toplevel = window.toplevel;
    const seat = &window.connection.seat;
    switch (request) {
        .title => |text| {
            const title = try window.connection.gpa.dupeSentinel(u8, text, 0);
            defer window.connection.gpa.free(title);
            toplevel.setTitle(title);
        },
        .fullscreen => |is_fullscreen| if (is_fullscreen) toplevel.setFullscreen(null) else toplevel.unsetFullscreen(),
        .maximized => |is_maximized| if (is_maximized) toplevel.setMaximized() else toplevel.unsetMaximized(),
        .minimize => toplevel.setMinimized(),
        .attention => try window.requestAttention(),
        .move => if (seat.proxy) |proxy| toplevel.move(proxy, seat.serial),
        .resize => |edge| if (seat.proxy) |proxy| toplevel.resize(proxy, seat.serial, resizeEdge(edge)),
        .menu => |at| if (seat.proxy) |proxy| toplevel.showWindowMenu(proxy, seat.serial, wholePixels(at.x), wholePixels(at.y)),
        .awake => |is_awake| try window.keepAwake(is_awake),
        .bell => if (window.connection.system_bell) |bell| bell.ring(window.wl_surface),
        .icon => |icon| try window.icon.set(window.connection, toplevel, icon, window.iconScale()),
    }
}

/// Whether the compositor keeps the screen awake for the window, which it
/// does with an inhibitor of idle-inhibit. Where it cannot, the app asks
/// the desktop portal, as `zui.backend.keepsAwake` says.
pub fn keepsAwake(window: *const Window) bool {
    return window.connection.idle_inhibit_manager != null;
}

/// Makes the inhibitor that keeps the screen awake while the window's
/// surface shows, or destroys it, unless the window has or lacks one
/// already: the holds of the app make one inhibitor however many they are.
fn keepAwake(window: *Window, is_awake: bool) Allocator.Error!void {
    const manager = window.connection.idle_inhibit_manager orelse return;
    if (is_awake == (window.idle_inhibitor != null)) return;
    if (is_awake) {
        window.idle_inhibitor = try manager.createInhibitor(window.wl_surface);
    } else {
        window.idle_inhibitor.?.destroy();
        window.idle_inhibitor = null;
    }
}

/// The whole number of device pixels to a logical pixel, rounded up, at
/// which a picture of the window's icon goes besides 1.
fn iconScale(window: *const Window) u31 {
    return @intCast((window.scale_120 + 119) / 120);
}

/// Asks xdg-activation for a token for the window, which the compositor
/// hands back in `done`, and then asks it to activate the window with it.
/// A compositor that will not activate it shows the user that it wants
/// attention. One request waits at a time.
fn requestAttention(window: *Window) Allocator.Error!void {
    const activation = window.connection.activation orelse return;
    if (window.activation_token != null) return;
    const token = try activation.getActivationToken();
    listen(token, window, onActivationToken);
    window.activation_token = token;
    window.commitToken(token);
}

/// Asks for `token` as one that this window makes from the seat's last
/// input event, which `done` answers.
fn commitToken(window: *const Window, token: *xdg.ActivationTokenV1) void {
    token.setSurface(window.wl_surface);
    const seat = &window.connection.seat;
    // wlroots refuses a token that names a seat whose focus is elsewhere.
    if (seat.proxy) |proxy| {
        if (seat.keyboard_focus == window or seat.pointer_focus == window) token.setSerial(seat.serial, proxy);
    }
    token.commit();
}

/// A token of xdg-activation that another program raises its window with,
/// made from the seat's last input event. It is empty where the compositor
/// has no xdg-activation or gives none within a round trip, for which this
/// waits.
///
/// Caller owns returned memory.
pub fn activationToken(window: *Window, allocator: Allocator) Allocator.Error![]const u8 {
    const connection = window.connection;
    const activation = connection.activation orelse return "";
    // A queue of its own, so that no other event is handled in the wait.
    const queue = try connection.display.createQueue();
    defer queue.destroy();
    const token = try activation.getActivationToken();
    defer token.destroy();
    token.setQueue(queue);
    const Taken = struct {
        allocator: Allocator,
        token: Allocator.Error![]const u8 = "",

        fn onToken(taken: *@This(), event: xdg.ActivationTokenV1.Event) void {
            switch (event) {
                .done => |done| taken.token = taken.allocator.dupe(u8, std.mem.span(done.token)),
            }
        }
    };
    var taken: Taken = .{ .allocator = allocator };
    listen(token, &taken, Taken.onToken);
    window.commitToken(token);
    // A lost connection leaves the token empty, and `wait` reports it.
    _ = connection.display.roundtripQueue(queue);
    return taken.token;
}

fn onActivationToken(window: *Window, event: xdg.ActivationTokenV1.Event) void {
    switch (event) {
        .done => |done| {
            window.connection.activation.?.activate(done.token, window.wl_surface);
            window.activation_token.?.destroy();
            window.activation_token = null;
        },
    }
}

/// Asks the compositor to raise the window and give it the keyboard, with
/// a token that something else was given for it: the launcher that started
/// the program, or the desktop when a person acted on a notification.
/// `requestAttention` asks with a token of the window's own, which a
/// compositor answers only by marking the window. A compositor without
/// xdg-activation does nothing.
pub fn activate(window: *Window, token: []const u8) Allocator.Error!void {
    const activation = window.connection.activation orelse return;
    const gpa = window.connection.gpa;
    // The protocol takes a string that ends in a zero byte.
    const terminated = try gpa.dupeSentinel(u8, token, 0);
    defer gpa.free(terminated);
    activation.activate(terminated, window.wl_surface);
}

/// The edge as xdg-shell numbers it.
fn resizeEdge(edge: windowing.ResizeEdge) xdg.Toplevel.ResizeEdge {
    return switch (edge) {
        .top => .top,
        .bottom => .bottom,
        .left => .left,
        .right => .right,
        .top_left => .top_left,
        .top_right => .top_right,
        .bottom_left => .bottom_left,
        .bottom_right => .bottom_right,
    };
}

/// `logical` rounded to whole logical pixels, as xdg-shell counts them.
fn wholePixels(logical: f32) i32 {
    return std.math.lossyCast(i32, @round(logical));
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
    const shm = window.connection.shm orelse return error.ShmUnsupported;
    const pixels = window.extent.scaled(window.scale_120);
    const buffer = try SharedImage.attach(window.connection.io, shm, window.wl_surface, pixels.width, pixels.height, null, color, fillPixels);
    if (window.fill_buffer) |old| old.destroy();
    window.fill_buffer = buffer;
}

fn fillPixels(color: geometry.Color, pixels: [][4]u8) wl.Shm.Format {
    @memset(pixels, .{ color.b, color.g, color.r, 0xff });
    return .xrgb8888;
}

/// A configure proposes a size in logical pixels, and a zero leaves that
/// dimension to the window. The `xdg_surface.configure` that follows ends
/// the group of events that describe the window's new state.
fn onToplevel(window: *Window, event: xdg.Toplevel.Event) void {
    switch (event) {
        .configure => |configure| {
            const states = configure.states.slice(xdg.Toplevel.State);
            const state = stateOf(states);
            window.proposed = .{
                .extent = .{
                    .width = std.math.lossyCast(u31, configure.width),
                    .height = std.math.lossyCast(u31, configure.height),
                },
                .is_suspended = state.suspended,
                .is_activated = state.activated,
                .state = state,
            };
        },
        .close => window.connection.push(window, .close_requested),
        .wm_capabilities => |capabilities| window.controls = controlsOf(capabilities.capabilities.slice(xdg.Toplevel.WmCapabilities)),
        .configure_bounds => {},
    }
}

/// The states that an `xdg_toplevel.configure` names.
fn stateOf(states: []const xdg.Toplevel.State) windowing.State {
    var state: windowing.State = .{};
    for (states) |each| switch (each) {
        .maximized => state.maximized = true,
        .fullscreen => state.fullscreen = true,
        .resizing => state.resizing = true,
        .activated => state.activated = true,
        .tiled_left => state.tiled_left = true,
        .tiled_right => state.tiled_right = true,
        .tiled_top => state.tiled_top = true,
        .tiled_bottom => state.tiled_bottom = true,
        .suspended => state.suspended = true,
        _ => {},
    };
    return state;
}

/// What `wm_capabilities` lists. An empty list allows everything, as
/// xdg-shell says.
fn controlsOf(capabilities: []const xdg.Toplevel.WmCapabilities) windowing.Controls {
    if (capabilities.len == 0) return .all;
    var controls: windowing.Controls = .{ .window_menu = false, .maximize = false, .fullscreen = false, .minimize = false };
    for (capabilities) |each| switch (each) {
        .window_menu => controls.window_menu = true,
        .maximize => controls.maximize = true,
        .fullscreen => controls.fullscreen = true,
        .minimize => controls.minimize = true,
        _ => {},
    };
    return controls;
}

/// The compositor chose who draws the decorations. It takes effect with
/// the configure that ends the group.
fn onDecoration(window: *Window, event: zxdg.ToplevelDecorationV1.Event) void {
    switch (event) {
        .configure => |configure| window.decorations = switch (configure.mode) {
            .server_side => .server,
            else => .client,
        },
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
    window.reportState();
    const extent: Extent = .{
        .width = if (proposed.extent.width != 0) proposed.extent.width else window.extent.width,
        .height = if (proposed.extent.height != 0) proposed.extent.height else window.extent.height,
    };
    if (!window.is_configured or !std.meta.eql(extent, window.extent)) {
        window.is_configured = true;
        window.extent = extent;
        window.resized();
    }
    // A new size, or a window that starts or stops floating, changes the
    // region it blurs.
    window.applyBackdrop() catch |err| window.connection.fail(err);
    window.reportFocus();
}

/// Reports the window's state with a `state` event, the first time and
/// whenever it differs from the last report.
fn reportState(window: *Window) void {
    var state = window.proposed.state;
    state.decorations = window.decorations;
    state.controls = window.controls;
    state.blurred = window.backdrop.isBlurred(window.connection);
    if (window.reported == state) return;
    window.reported = state;
    window.connection.push(window, .{ .state = state });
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
///
/// The surface also says which displays it is on.
fn onSurface(window: *Window, event: wl.Surface.Event) void {
    switch (event) {
        // A fractional scale says it better.
        .preferred_buffer_scale => |preferred| if (window.fractional_scale == null) {
            window.setScale(120 * std.math.lossyCast(u32, @max(1, preferred.factor)));
        },
        .enter => |entered| {
            const display = window.connection.outputs.idOf(entered.output) orelse return;
            if (window.entered.add(display)) window.connection.push(window, .{ .displays = window.entered });
        },
        .leave => |left| {
            const display = window.connection.outputs.idOf(left.output) orelse return;
            if (window.entered.remove(display)) window.connection.push(window, .{ .displays = window.entered });
        },
        .preferred_buffer_transform => {},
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
    window.icon.rescale(window.connection, window.toplevel, window.iconScale()) catch |err| window.connection.fail(err);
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
const FakeCompositor = @import("FakeCompositor.zig");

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
    return wlArray(xdg.Toplevel.State, states);
}

/// An array of the wire protocol that points at `items`.
fn wlArray(comptime T: type, items: []T) wl.Array {
    const bytes = std.mem.sliceAsBytes(items);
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
    // hands the window what version 6 would send.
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
    var envelopes: [4]input.Envelope = undefined;
    while (try platform.wait(display_test.milliseconds(100), &envelopes) != 0) {}
    onToplevel(window, .{ .configure = .{ .width = 0, .height = 0, .states = &shown_states } });
    window.configured();
    try std.testing.expect(!window.isSuspended());
    const start = Io.Clock.awake.now(std.testing.io);
    const count = try platform.wait(display_test.milliseconds(5000), &envelopes);
    try std.testing.expect(start.untilNow(std.testing.io, .awake).toMilliseconds() < 2000);
    try std.testing.expectEqual(1, count);
    try std.testing.expect(!envelopes[0].event.state.suspended);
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

// cage 0.3.1 offers xdg-shell 5, so it cannot say that it hides a window,
// and it answers no frame callback until it shows the window again. A loop
// that asks with `requestFrameOnPresent` and draws only once the answer
// comes draws a covered window once more and waits, where a FIFO present
// would block.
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

test "a configure's states, the decorations the compositor chose and what it allows reach the app as one state event" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "state" });
    defer platform.closeWindow(window);
    const first = try display_test.expectEvent(&platform, window, .state);
    try std.testing.expectEqual(window.decorations, first.decorations);

    // What a compositor that tiles sends of a window it put on the left,
    // whose decorations it leaves to the window.
    var capabilities = [_]xdg.Toplevel.WmCapabilities{ .maximize, .minimize };
    var capabilities_array = wlArray(xdg.Toplevel.WmCapabilities, &capabilities);
    var states = [_]xdg.Toplevel.State{ .maximized, .activated, .tiled_left };
    var states_array = statesArray(&states);
    onToplevel(window, .{ .wm_capabilities = .{ .capabilities = &capabilities_array } });
    onToplevel(window, .{ .configure = .{ .width = 0, .height = 0, .states = &states_array } });
    onDecoration(window, .{ .configure = .{ .mode = .client_side } });
    window.configured();
    const state = try display_test.expectEvent(&platform, window, .state);
    try std.testing.expect(state.maximized and state.activated and state.tiled_left);
    try std.testing.expect(!state.fullscreen and !state.isFloating());
    try std.testing.expectEqual(.client, state.decorations);
    try std.testing.expectEqual(windowing.Controls{ .window_menu = false, .maximize = true, .fullscreen = false, .minimize = true }, state.controls);

    onToplevel(window, .{ .configure = .{ .width = 0, .height = 0, .states = &states_array } });
    window.configured();
    try display_test.expectNoEvent(&platform, window, .state);
}

test "a window that asks for zui's decorations makes no decoration object and draws its own" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "client side", .decorations = .client });
    defer platform.closeWindow(window);
    try std.testing.expectEqual(null, window.decoration);
    const state = try display_test.expectEvent(&platform, window, .state);
    try std.testing.expectEqual(.client, state.decorations);
}

test "the platform lists the compositor's display, and a window that shows says it is on it" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "displays" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    try display_test.roundtrip(&platform);
    const known = platform.displays();
    try std.testing.expect(known.list.len >= 1);
    try std.testing.expect(known.generation != 0);
    const display = known.list[0];
    try std.testing.expect(display.name.len != 0);
    try std.testing.expect(display.pixel_width != 0 and display.pixel_height != 0);
    try std.testing.expect(display.bounds.w > 0 and display.scale > 0);

    try std.testing.expectEqual(0, window.entered.len);
    try window.fill(.rgb(0x445566));
    const on = try display_test.expectEvent(&platform, window, .displays);
    try std.testing.expect(on.contains(display.id));
}

test "a request for attention takes a token from xdg-activation and activates the window with it, and does nothing without" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "attention" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    try window.control(.attention);
    try std.testing.expectEqual(platform.connection.activation != null, window.activation_token != null);
    const waiting = window.activation_token;
    try window.control(.attention);
    try std.testing.expectEqual(waiting, window.activation_token);
    // The compositor answers with `done`, and the window hands the token
    // to `activate` and lets it go.
    try display_test.roundtrip(&platform);
    try display_test.roundtrip(&platform);
    try std.testing.expectEqual(null, window.activation_token);
}

test "a token from elsewhere goes to xdg-activation where the compositor has it, and the connection holds either way" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "activate" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    try window.activate("a-token-the-compositor-never-gave");
    // A compositor answers the round trip after the request, so a token
    // it never gave was no protocol error. One without xdg-activation
    // was sent nothing.
    try display_test.roundtrip(&platform);
    try display_test.roundtrip(&platform);
    try std.testing.expectEqual(null, window.activation_token);
}

test "fullscreen goes to the compositor, and comes back as the window's state" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "fullscreen", .min_size = .{ .w = 200, .h = 100 } });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    try window.fill(.rgb(0x445566));
    try window.control(.{ .title = "fullscreen now" });
    try window.control(.{ .fullscreen = true });
    while (!(try display_test.expectEvent(&platform, window, .state)).fullscreen) {}
    try window.control(.{ .fullscreen = false });
    while ((try display_test.expectEvent(&platform, window, .state)).fullscreen) {}
}

test "a window's identifier for the desktop portal is the handle xdg-foreign exported" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "exported" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    try std.testing.expectEqual(platform.connection.exporter != null, window.exported != null);
    if (window.exported == null) {
        try std.testing.expectEqualStrings("", zui.desktop.windowIdentifier(window));
    } else {
        try display_test.roundtrip(&platform);
        const identifier = zui.desktop.windowIdentifier(window);
        try std.testing.expect(std.mem.startsWith(u8, identifier, prefix) and identifier.len > prefix.len);
    }

    // cage 0.3.1 offers no `zxdg_exporter_v2`, so this hands the window what
    // `zxdg_exported_v2.handle` brings. A second handle takes the place of the
    // first.
    onExported(window, .{ .handle = .{ .handle = "first" } });
    onExported(window, .{ .handle = .{ .handle = "8c1f5e2a-7b1d-4c55-9e43-0f6a2d9b7e10" } });
    try std.testing.expectEqualStrings("wayland:8c1f5e2a-7b1d-4c55-9e43-0f6a2d9b7e10", zui.desktop.windowIdentifier(window));
}

test "a window holds the screen awake with one inhibitor on its surface, which goes with the hold and with the window" {
    var session: display_test.Session = undefined;
    try session.start(.{ .idle_inhibit = true });
    defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    const window = try session.platform.openWindow(.{ .title = "awake", .size = .{ .w = 320, .h = 200 } });
    try std.testing.expect(window.keepsAwake());

    try window.control(.{ .awake = true });
    try window.control(.{ .awake = true });
    const held = try session.logged();
    defer std.testing.allocator.free(held);
    try display_test.expectInOrder(held, &.{ "wl_registry.bind zwp_idle_inhibit_manager_v1 1", "zwp_idle_inhibit_manager_v1.create_inhibitor surface" });
    try std.testing.expectEqual(1, display_test.countLines(held, "zwp_idle_inhibit_manager_v1.create_inhibitor"));

    try window.control(.{ .awake = false });
    try window.control(.{ .awake = false });
    const released = try session.logged();
    defer std.testing.allocator.free(released);
    try std.testing.expectEqual(1, display_test.countLines(released[held.len..], "zwp_idle_inhibitor_v1.destroy"));
    try std.testing.expectEqual(0, display_test.countLines(released[held.len..], "zwp_idle_inhibit_manager_v1.create_inhibitor"));

    try window.control(.{ .awake = true });
    session.platform.closeWindow(window);
    const closed = try session.logged();
    defer std.testing.allocator.free(closed);
    try display_test.expectInOrder(closed[released.len..], &.{ "zwp_idle_inhibit_manager_v1.create_inhibitor surface", "zwp_idle_inhibitor_v1.destroy" });
}

test "a window rings the compositor's bell with its surface" {
    var session: display_test.Session = undefined;
    try session.start(.{ .system_bell = true });
    defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    const window = try session.platform.openWindow(.{ .title = "bell", .size = .{ .w = 320, .h = 200 } });
    defer session.platform.closeWindow(window);
    try window.control(.bell);
    try window.control(.bell);
    const log = try session.logged();
    defer std.testing.allocator.free(log);
    try display_test.expectInOrder(log, &.{ "wl_registry.bind xdg_system_bell_v1 1", "xdg_system_bell_v1.ring surface", "xdg_system_bell_v1.ring surface" });
}

test "a request for attention names the seat only where the window has its focus" {
    const with_seat = "xdg_activation_token_v1.set_serial seat";
    for ([_]FakeCompositor.Offers.PointerPlace{ .in_window, .elsewhere }) |place| {
        errdefer std.debug.print("{t}\n", .{place});
        var session: display_test.Session = undefined;
        try session.start(.{ .activation = place });
        defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
        const window = try session.platform.openWindow(.{ .title = "attention", .size = .{ .w = 320, .h = 200 } });
        defer session.platform.closeWindow(window);
        // The window asks for its pointer in the first round trip, and the
        // pointer enters it in the second.
        try display_test.roundtrip(&session.platform);
        try display_test.roundtrip(&session.platform);
        try window.control(.attention);
        // The token comes with the first round trip, and goes to `activate`
        // before the second.
        try display_test.roundtrip(&session.platform);
        const log = try session.logged();
        defer std.testing.allocator.free(log);
        try display_test.expectInOrder(log, &.{ "xdg_activation_token_v1.set_surface surface", "xdg_activation_token_v1.commit", "xdg_activation_v1.activate token surface" });
        try std.testing.expectEqual(@intFromBool(place == .in_window), display_test.countLines(log, with_seat));
    }
}

test "a window gets a token for another program within a round trip, and none without xdg-activation" {
    const gpa = std.testing.allocator;
    for ([_]?FakeCompositor.Offers.PointerPlace{ .in_window, null }) |place| {
        errdefer std.debug.print("{any}\n", .{place});
        var session: display_test.Session = undefined;
        try session.start(.{ .activation = place });
        defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
        const window = try session.platform.openWindow(.{ .title = "link", .size = .{ .w = 320, .h = 200 } });
        defer session.platform.closeWindow(window);
        try display_test.roundtrip(&session.platform);
        try display_test.roundtrip(&session.platform);
        const token = try window.activationToken(gpa);
        defer gpa.free(token);
        try std.testing.expectEqualStrings(if (place == null) "" else "token", token);
        const log = try session.logged();
        defer gpa.free(log);
        if (place != null) try display_test.expectInOrder(log, &.{ "xdg_activation_token_v1.set_surface surface", "xdg_activation_token_v1.set_serial seat", "xdg_activation_token_v1.commit" });
        // The window keeps its place: the token is for another program.
        try std.testing.expectEqual(0, display_test.countLines(log, "xdg_activation_v1.activate"));
    }
}

test "a compositor with none of the three protocols: the window binds none, keeps nothing awake, and its hold, bell and icon send nothing" {
    var session: display_test.Session = undefined;
    try session.start(.{});
    defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    const window = try session.platform.openWindow(.{ .title = "plain", .size = .{ .w = 320, .h = 200 }, .icon = .{ .name = "media-playback-start" } });
    defer session.platform.closeWindow(window);
    // The app holds the screen awake through the desktop instead.
    try std.testing.expect(!window.keepsAwake());
    try window.control(.{ .awake = true });
    try window.control(.bell);
    const pixels: [4 * 4 * 4]u8 = @splat(0xff);
    try window.control(.{ .icon = .{ .picture = .{ .width = 4, .height = 4, .pixels = &pixels } } });
    try window.control(.{ .icon = null });
    try window.control(.{ .awake = false });
    const log = try session.logged();
    defer std.testing.allocator.free(log);
    for ([_][]const u8{ "wl_registry.bind zwp_idle_inhibit_manager_v1", "wl_registry.bind xdg_system_bell_v1", "wl_registry.bind xdg_toplevel_icon_manager_v1", "wl_registry.bind wl_shm", "zwp_idle_inhibit", "xdg_system_bell", "xdg_toplevel_icon" }) |start| {
        try display_test.expectNoLine(log, start);
    }
}

/// The frame of a window with no GPU and no font, on the platform of this
/// directory, for a test of what an app's frames ask of the compositor.
const PlainBackend = struct {
    pub const Platform = @import("Platform.zig");
    pub const Renderer = zui.testing.Backend.Renderer;
    pub const Text = zui.testing.Backend.Text;
};

/// A root view that shows one video.
const Screen = struct {
    pub const Props = struct { player: *zui.video.Player };

    pub fn render(_: *Screen, ui: *zui.Ui, props: Props) !void {
        ui.video(props.player, .{}, .{});
    }
};

/// Turns the loop of `app` until the fake has logged `count` lines that
/// start with `start`, and fails when five seconds pass first.
fn pollUntil(app: anytype, fake: *FakeCompositor, start: []const u8, count: usize) !void {
    const io = std.testing.io;
    const deadline = Io.Clock.awake.now(io).addDuration(.fromSeconds(5));
    while (true) {
        const log = try fake.logged(std.testing.allocator);
        defer std.testing.allocator.free(log);
        if (display_test.countLines(log, start) >= count) return;
        if (Io.Clock.awake.now(io).compare(.gt, deadline)) {
            std.debug.print("no {d} lines \"{s}\" in:\n{s}", .{ count, start, log });
            return error.TestExpectedLine;
        }
        try app.poll(display_test.milliseconds(20));
    }
}

test "a video that plays holds an inhibitor through its window's app, and one that pauses lets it go, with nothing for the program to call" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const player = try zui.video.Player.createMade(gpa, io, .{ .width = 20, .height = 10, .count = 500 });
    defer player.destroy();
    var session: display_test.Session = undefined;
    try session.serve(.{ .idle_inhibit = true, .answers_frames = true });
    const App = zui.App(PlainBackend);
    var app = App.init(gpa, io, .{ .app_id = "dev.zui.test", .display = session.display }) catch |err| {
        session.cancel();
        return err;
    };
    defer {
        app.deinit();
        session.end() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    }
    _ = try app.openWindow(Screen, .{ .player = player }, .{ .size = .{ .w = 100, .h = 60 } });

    // The window draws the video, paused: the commit that opens it, and the
    // one of the frame's request, which the fake answers. Turns of the loop
    // after it make no inhibitor.
    try pollUntil(&app, &session.fake, "wl_surface.commit", 2);
    for (0..5) |_| try app.poll(display_test.milliseconds(20));
    const paused = try session.fake.logged(gpa);
    defer gpa.free(paused);
    try display_test.expectNoLine(paused, "zwp_idle_inhibit_manager_v1.create_inhibitor");

    player.play();
    try pollUntil(&app, &session.fake, "zwp_idle_inhibit_manager_v1.create_inhibitor surface", 1);
    player.pause();
    try pollUntil(&app, &session.fake, "zwp_idle_inhibitor_v1.destroy", 1);
    const log = try session.fake.logged(gpa);
    defer gpa.free(log);
    try std.testing.expectEqual(1, display_test.countLines(log, "zwp_idle_inhibit_manager_v1.create_inhibitor"));
}
