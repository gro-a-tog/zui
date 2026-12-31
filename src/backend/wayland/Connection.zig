//! The connection to the compositor and what one platform's windows share:
//! the globals, the seat, the events `wait` returns, and the descriptor that
//! wakes it. It keeps one address, since listeners point at it. `wait`
//! blocks in `ppoll`, not `std.Io`, since libwayland reads the socket under
//! its own lock. An event's text points into `texts` until the next `wait`.

const Connection = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const posix = std.posix;
const log = std.log.scoped(.wayland);

const protocols = @import("wayland_protocols");
const ext = protocols.client.ext;
const org = protocols.client.org;
const wl = protocols.client.wl;
const wp = protocols.client.wp;
const xdg = protocols.client.xdg;
const zwp = protocols.client.zwp;
const zxdg = protocols.client.zxdg;
const zui = @import("zui");
const input = zui.input;

const libwayland = @import("ffi/libwayland.zig");
const Icon = @import("Icon.zig");
const InputMethod = @import("InputMethod.zig");
const listen = @import("listen.zig").listen;
const Outputs = @import("Outputs.zig");
const Popup = @import("Popup.zig");
const Presentation = @import("Presentation.zig");
const Seat = @import("Seat.zig");
const Selections = @import("Selections.zig");
const Transfers = @import("Transfers.zig");
const Wake = @import("Wake.zig");
const Window = @import("Window.zig");

gpa: Allocator,
io: Io,
/// The application's name for the compositor. Every window carries it.
app_id: [:0]const u8,
display: *wl.Display,
registry: *wl.Registry,
wake: Wake,

// The globals. A compositor without the first two cannot show a window, so
// `create` fails without them and they are set from then on.
compositor: ?*wl.Compositor = null,
wm_base: ?*xdg.WmBase = null,
shm: ?*wl.Shm = null,
decoration_manager: ?*zxdg.DecorationManagerV1 = null,
fractional_scale_manager: ?*wp.FractionalScaleManagerV1 = null,
viewporter: ?*wp.Viewporter = null,
/// Gives the pointer a shape by name. Without it the pointer over a window
/// keeps whatever image the compositor gave it.
cursor_shape_manager: ?*wp.CursorShapeManagerV1 = null,
/// Lets a window ask for attention. Without it the request does nothing.
activation: ?*xdg.ActivationV1 = null,
/// Gives each window a handle that another client, such as the desktop
/// portal, names it by to put a dialog above it. Without it a window has
/// no handle.
exporter: ?*zxdg.ExporterV2 = null,
/// Blurs what lies behind a see-through window, while
/// `background_effects` holds `blur`. `Backdrop` takes it over
/// `blur_manager`.
background_effect_manager: ?*ext.BackgroundEffectManagerV1 = null,
/// What `background_effect_manager` last said it can do.
background_effects: ext.BackgroundEffectManagerV1.Capability = .{},
/// KDE's blur behind a window.
blur_manager: ?*org.KdeKwinBlurManager = null,
/// Says when each frame of a window reached the screen. Without it a
/// window reports no `presented` event.
presentation: ?*wp.Presentation = null,
/// The clock the times of `presentation` are on, as its `clock_id` named
/// it, a clock id of `clock_gettime`.
presentation_clock: ?u32 = null,
/// Keeps the screen awake while a window's surface shows. Without it a
/// window leaves a hold of the screen to the desktop portal.
idle_inhibit_manager: ?*zwp.IdleInhibitManagerV1 = null,
/// Rings the desktop's bell. Without it a window rings nothing.
system_bell: ?*xdg.SystemBellV1 = null,
/// Gives a window an icon. Without it each window shows the icon of the
/// program's desktop file.
icon_manager: ?*xdg.ToplevelIconManagerV1 = null,
/// The edges of the square icons `icon_manager` asked for, as its last
/// `done` ended the list, and the list it names before the next `done`.
icon_sizes: std.ArrayList(u31) = .empty,
icon_sizes_next: std.ArrayList(u31) = .empty,
/// The displays.
outputs: Outputs,
/// The generation of the displays when `wait` last returned.
told_generation: u32 = 0,

seat: Seat,
/// The clipboard and the primary selection of the seat.
selections: Selections,
/// The pipes that carry the text of pastes and copies.
transfers: Transfers,
input_method: InputMethod,

windows: std.ArrayList(*Window) = .empty,
/// The pop-up windows that are open. Their ids come from `next_window_id`
/// too.
popups: std.ArrayList(*Popup) = .empty,
next_window_id: u32 = 0,
/// What the listeners reported and `wait` has not handed out yet.
events: std.Deque(Queued) = .empty,
/// The bytes of the queued events that carry text, and of the events the
/// last `wait` handed out.
texts: std.ArrayList(u8) = .empty,
/// How many queued events carry text.
queued_texts: usize = 0,
/// What `pump` polls: the display, the wake, and each pipe in flight.
poll_fds: std.ArrayList(posix.pollfd) = .empty,
/// A listener cannot return an error. The first one that fails leaves the
/// error here, and the next `wait` returns it.
failure: ?Allocator.Error = null,

/// An event that waits for `wait`, and where its text is in `texts`.
const Queued = struct {
    envelope: input.Envelope,
    text: ?struct { start: usize, len: usize } = null,
};

pub const Options = struct {
    /// Names the application to the compositor, which groups windows and
    /// finds the desktop entry by it. The desktop portal finds that entry too,
    /// and only then may a click on a notification raise a window.
    app_id: []const u8 = "zui",
    /// The display to connect to: the name of a socket in the runtime
    /// directory, or an absolute path. Null leaves the choice to
    /// libwayland, which reads `WAYLAND_DISPLAY`.
    display: ?[]const u8 = null,
};

pub const CreateError = Allocator.Error || DisplayError || Wake.InitError || error{
    /// No compositor answers at the name given, or the environment names
    /// none.
    NoDisplay,
    /// The compositor has no `wl_compositor` or no `xdg_wm_base`, and so
    /// no way to show a window.
    ProtocolUnsupported,
};

pub const WaitError = Allocator.Error || DisplayError || error{SystemResources} || posix.UnexpectedError;

/// The connection is dead after either of these.
pub const DisplayError = error{
    /// The compositor closed the connection, or the socket failed.
    ConnectionLost,
    /// The compositor rejected a request. The log says which.
    ProtocolError,
};

pub fn create(gpa: Allocator, io: Io, options: Options) CreateError!*Connection {
    const connection = try gpa.create(Connection);
    errdefer gpa.destroy(connection);

    const app_id = try gpa.dupeSentinel(u8, options.app_id, 0);
    errdefer gpa.free(app_id);

    const display = display: {
        const name = if (options.display) |name| try gpa.dupeSentinel(u8, name, 0) else null;
        defer if (name) |owned| gpa.free(owned);
        break :display wl.Display.connect(if (name) |owned| owned.ptr else null) catch return error.NoDisplay;
    };
    errdefer display.disconnect();

    var wake: Wake = try .init();
    errdefer wake.deinit();

    const registry = try display.getRegistry();
    connection.* = .{
        .gpa = gpa,
        .io = io,
        .app_id = app_id,
        .display = display,
        .registry = registry,
        .wake = wake,
        .seat = .init(connection),
        .outputs = .init(gpa, &connection.failure),
        .selections = .init(connection),
        .transfers = .init(gpa, io),
        .input_method = .{ .connection = connection },
    };
    errdefer connection.destroyGlobals();
    listen(registry, connection, onRegistry);

    // The compositor answers the registry with every global it has.
    if (display.roundtrip() != .SUCCESS) return connection.displayError();
    if (connection.failure) |err| return err;
    // And with what each display, the background effect manager and the icon
    // manager say of themselves, so that the first window finds it.
    if (connection.outputs.outputs.items.len != 0 or connection.background_effect_manager != null or connection.icon_manager != null) {
        if (display.roundtrip() != .SUCCESS) return connection.displayError();
        if (connection.failure) |err| return err;
        connection.told_generation = connection.outputs.generation;
    }
    if (connection.compositor == null or connection.wm_base == null) {
        const missing = if (connection.compositor == null) wl.Compositor.interface else xdg.WmBase.interface;
        log.err("the compositor offers no {s}", .{missing.name});
        return error.ProtocolUnsupported;
    }
    return connection;
}

/// Closes every window that is still open, and the connection.
pub fn destroy(connection: *Connection) void {
    const gpa = connection.gpa;
    while (connection.windows.items.len != 0) {
        connection.windows.items[connection.windows.items.len - 1].destroy();
    }
    connection.windows.deinit(gpa);
    connection.popups.deinit(gpa);
    connection.events.deinit(gpa);
    connection.texts.deinit(gpa);
    connection.poll_fds.deinit(gpa);
    connection.transfers.deinit();
    connection.destroyGlobals();
    connection.wake.deinit();
    connection.display.disconnect();
    gpa.free(connection.app_id);
    gpa.destroy(connection);
}

fn destroyGlobals(connection: *Connection) void {
    connection.selections.deinit(connection.gpa);
    connection.input_method.deinit(connection.gpa);
    connection.seat.deinit();
    connection.outputs.deinit();
    if (connection.icon_manager) |manager| manager.destroy();
    connection.icon_sizes.deinit(connection.gpa);
    connection.icon_sizes_next.deinit(connection.gpa);
    if (connection.system_bell) |bell| bell.destroy();
    if (connection.idle_inhibit_manager) |manager| manager.destroy();
    if (connection.presentation) |presentation| presentation.destroy();
    if (connection.blur_manager) |manager| manager.destroy();
    if (connection.background_effect_manager) |manager| manager.destroy();
    if (connection.exporter) |exporter| exporter.destroy();
    if (connection.activation) |activation| activation.destroy();
    if (connection.cursor_shape_manager) |manager| manager.destroy();
    if (connection.viewporter) |viewporter| viewporter.destroy();
    if (connection.fractional_scale_manager) |manager| manager.destroy();
    if (connection.decoration_manager) |manager| manager.destroy();
    if (connection.shm) |shm| shm.destroy();
    if (connection.wm_base) |wm_base| wm_base.destroy();
    if (connection.compositor) |compositor| compositor.destroy();
    connection.registry.destroy();
}

/// Blocks until an event arrives, a window is woken, the displays change, or
/// `timeout` passes. Writes the events to `out`, oldest first, and returns
/// how many. Events that do not fit stay for the next call.
pub fn wait(connection: *Connection, timeout: Io.Timeout, out: []input.Envelope) WaitError!usize {
    // The text of the events the last call handed out is done with.
    if (connection.queued_texts == 0) connection.texts.clearRetainingCapacity();
    const deadline = timeout.toTimestamp(connection.io);
    while (true) {
        const round = try connection.pump(deadline);
        if (connection.events.len != 0 or round != .dispatched) break;
        // A display that came, went or changed is news to an app, which
        // reads the list after each `wait`.
        if (connection.outputs.generation != connection.told_generation) break;
    }
    connection.told_generation = connection.outputs.generation;
    var count: usize = 0;
    while (count < out.len) : (count += 1) {
        const queued = connection.events.popFront() orelse break;
        out[count] = queued.envelope;
        const text = queued.text orelse continue;
        connection.queued_texts -= 1;
        setText(&out[count].event, connection.texts.items[text.start..][0..text.len]);
    }
    return count;
}

/// Queues `event` for `wait` to hand out.
pub fn push(connection: *Connection, window: *const Window, event: input.Event) void {
    connection.pushId(window.id(), event);
}

/// Queues `event` of the window or the pop-up with `id`.
pub fn pushId(connection: *Connection, id: input.WindowId, event: input.Event) void {
    connection.events.pushBack(connection.gpa, .{ .envelope = .{ .window = id, .event = event } }) catch |err| connection.fail(err);
}

/// Queues `event`, which carries text, for `wait` to hand out with a copy
/// of `text` in place of what it carries.
pub fn pushText(connection: *Connection, window: input.WindowId, event: input.Event, text: []const u8) void {
    const gpa = connection.gpa;
    connection.events.ensureUnusedCapacity(gpa, 1) catch |err| return connection.fail(err);
    const start = connection.texts.items.len;
    connection.texts.appendSlice(gpa, text) catch |err| return connection.fail(err);
    connection.events.pushBackAssumeCapacity(.{
        .envelope = .{ .window = window, .event = event },
        .text = .{ .start = start, .len = text.len },
    });
    connection.queued_texts += 1;
}

/// Points the text that `event` carries at `text`.
fn setText(event: *input.Event, text: []const u8) void {
    switch (event.*) {
        .commit => |*committed| committed.* = text,
        .preedit => |*preedit| preedit.text = text,
        .paste => |*pasted| pasted.text = text,
        .drop => |*dropped| dropped.bytes = text,
        else => unreachable,
    }
}

/// Queues the paste that a pipe brought, or empty text when it failed, or
/// hands the drags the data of a drop.
pub fn arrive(connection: *Connection, arrival: Transfers.Arrival) void {
    switch (arrival.purpose) {
        .paste => |selection| connection.pushRepaired(arrival.window, .{ .paste = .{ .selection = selection, .text = "" } }, arrival.text orelse ""),
        .content => |wanted| Selections.arrive(connection, arrival.window, wanted, arrival.text orelse ""),
        .drop => connection.selections.drags.arrive(arrival.text),
    }
}

/// Queues `event`, which carries text, with a copy of `text` that is UTF-8.
/// Text that another client sends need not be UTF-8, and what is not
/// reaches the window as UTF-8 with each bad sequence replaced.
pub fn pushRepaired(connection: *Connection, window: input.WindowId, event: input.Event, text: []const u8) void {
    if (std.unicode.utf8ValidateSlice(text)) return connection.pushText(window, event, text);
    var repaired: std.Io.Writer.Allocating = .init(connection.gpa);
    defer repaired.deinit();
    repaired.writer.print("{f}", .{std.unicode.fmtUtf8(text)}) catch return connection.fail(error.OutOfMemory);
    connection.pushText(window, event, repaired.written());
}

/// Keeps an error that a listener or a request ran into, for the next
/// `wait` to return.
pub fn fail(connection: *Connection, err: Allocator.Error) void {
    if (connection.failure == null) connection.failure = err;
}

/// Drops what the connection knows about `popup`, which is closing, and the
/// events that name it.
pub fn forgetPopup(connection: *Connection, popup: *Popup) void {
    const index = std.mem.findScalar(*Popup, connection.popups.items, popup).?;
    _ = connection.popups.swapRemove(index);
    connection.seat.forgetSurface(popup.wl_surface);
    connection.dropEvents(popup.id());
}

/// Drops what the connection knows about `window`, which is closing.
pub fn forget(connection: *Connection, window: *Window) void {
    // A pop-up goes before the window it belongs to.
    var i = connection.popups.items.len;
    while (i != 0) {
        i -= 1;
        if (connection.popups.items[i].parent == window) connection.popups.items[i].destroy();
    }
    const index = std.mem.findScalar(*Window, connection.windows.items, window).?;
    _ = connection.windows.swapRemove(index);
    connection.seat.forget(window);
    connection.selections.drags.forget(window);
    connection.transfers.forget(window.id());
    connection.input_method.forget(window);

    connection.dropEvents(window.id());
}

/// Drops the queued events of the window or pop-up with `id`, which is
/// closing: no event may name one after it closed.
fn dropEvents(connection: *Connection, id: input.WindowId) void {
    var remaining = connection.events.len;
    while (remaining != 0) : (remaining -= 1) {
        const queued = connection.events.popFront().?;
        if (queued.envelope.window != id) {
            connection.events.pushBackAssumeCapacity(queued);
        } else if (queued.text != null) {
            connection.queued_texts -= 1;
        }
    }
}

const Round = enum {
    /// Listeners ran, or the sleep ended early. Nothing says to stop.
    dispatched,
    woken,
    timed_out,
};

/// One round of libwayland's way to read a display that other threads may
/// read too: send what is buffered, sleep until the compositor or a wake
/// has something or `deadline` passes, read, and call the listeners.
fn pump(connection: *Connection, deadline: ?Io.Clock.Timestamp) WaitError!Round {
    const display = connection.display;
    const io = connection.io;

    while (!display.prepareRead()) try connection.dispatch();
    // From here this thread owes libwayland one read or one cancel.
    var owes_read = true;
    defer if (owes_read) display.cancelRead();

    const poll_fds = &connection.poll_fds;
    poll_fds.clearRetainingCapacity();
    try poll_fds.ensureTotalCapacity(connection.gpa, 2 + connection.transfers.pipes.items.len);
    poll_fds.appendAssumeCapacity(.{ .fd = display.getFd(), .events = posix.POLL.IN, .revents = 0 });
    poll_fds.appendAssumeCapacity(.{ .fd = connection.wake.fd, .events = posix.POLL.IN, .revents = 0 });
    connection.transfers.appendPollFds(poll_fds);
    const fds = poll_fds.items;
    switch (display.flush()) {
        .SUCCESS => {},
        // The socket is full. Sleep until it has room as well, and the
        // next round sends the rest.
        .AGAIN => fds[0].events |= posix.POLL.OUT,
        else => return connection.displayError(),
    }

    const sleep: ?posix.timespec = sleep: {
        // Events that the dispatch above queued go out now, and this round
        // only collects what else is ready.
        if (connection.events.len != 0) break :sleep .{ .sec = 0, .nsec = 0 };
        // So does a change of the displays, which queues no event.
        if (connection.outputs.generation != connection.told_generation) break :sleep .{ .sec = 0, .nsec = 0 };
        var left: ?i96 = if (deadline) |until| until.durationFromNow(io).raw.nanoseconds else null;
        // A held key repeats on time even when the caller would sleep on.
        if (connection.seat.nextRepeat()) |next| {
            const until_repeat = Io.Clock.awake.now(io).durationTo(next).nanoseconds;
            left = if (left) |nanoseconds| @min(nanoseconds, until_repeat) else until_repeat;
        }
        const nanoseconds = @max(0, left orelse break :sleep null);
        break :sleep .{
            .sec = std.math.lossyCast(isize, @divFloor(nanoseconds, std.time.ns_per_s)),
            .nsec = @intCast(@mod(nanoseconds, std.time.ns_per_s)),
        };
    };
    _ = posix.ppoll(fds, if (sleep) |*timespec| timespec else null, null) catch |err| switch (err) {
        // A signal ended the sleep. The caller's loop starts another.
        error.SignalInterrupt => return .dispatched,
        else => |e| return e,
    };
    // Before the listeners run, which may start more pipes.
    connection.transfers.service(fds[2..], connection, arrive);

    if (fds[0].revents & (posix.POLL.IN | posix.POLL.ERR | posix.POLL.HUP) != 0) {
        owes_read = false;
        if (display.readEvents() != .SUCCESS) return connection.displayError();
    }
    try connection.dispatch();
    connection.seat.repeat(Io.Clock.awake.now(io));

    if (fds[1].revents != 0) {
        connection.wake.reset();
        return .woken;
    }
    if (deadline) |until| {
        if (until.durationFromNow(io).raw.nanoseconds <= 0) return .timed_out;
    }
    return .dispatched;
}

/// Calls the listeners of the events libwayland has read.
fn dispatch(connection: *Connection) (Allocator.Error || DisplayError)!void {
    if (connection.display.dispatchPending() != .SUCCESS) return connection.displayError();
    if (connection.failure) |err| {
        connection.failure = null;
        return err;
    }
}

/// Says why the display failed: logs the reason, and returns it as the
/// error the caller hands on. libwayland keeps the reason once any of its
/// calls has failed.
fn displayError(connection: *Connection) DisplayError {
    if (connection.display.getError() != @backingInt(posix.E.PROTO)) {
        log.err("the connection to the compositor is lost", .{});
        return error.ConnectionLost;
    }
    const protocol_error = libwayland.protocolError(connection.display);
    log.err("the compositor rejected a request: error {d} on {s}#{d}", .{
        protocol_error.code,
        protocol_error.interface orelse "an unknown object",
        protocol_error.id,
    });
    return error.ProtocolError;
}

fn onRegistry(connection: *Connection, event: wl.Registry.Event) void {
    switch (event) {
        .global => |global| connection.bind(global) catch |err| connection.fail(err),
        .global_remove => |removed| {
            if (connection.seat.proxy != null and connection.seat.name == removed.name) {
                connection.selections.detach(connection.gpa);
                connection.input_method.detach();
            }
            connection.seat.remove(removed.name);
            // A compositor need not say that a window left a display that
            // went away.
            if (connection.outputs.remove(removed.name)) |gone| {
                for (connection.windows.items) |window| {
                    if (window.entered.remove(gone)) connection.push(window, .{ .displays = window.entered });
                }
            }
        },
    }
}

/// One thing the compositor offers: its number in the registry, the name
/// of its interface, and the newest version of it the compositor speaks.
const Global = @FieldType(wl.Registry.Event, "global");

/// Binds `global` if the platform uses it and has none of its kind yet.
/// zig-wayland binds the version the compositor offers or the newest one
/// the build generated, whichever is older.
fn bind(connection: *Connection, global: Global) Allocator.Error!void {
    const registry = connection.registry;
    if (offers(global, wl.Compositor)) {
        if (connection.compositor == null) connection.compositor = try registry.bind(global.name, wl.Compositor, global.version);
    } else if (offers(global, xdg.WmBase)) {
        if (connection.wm_base != null) return;
        const wm_base = try registry.bind(global.name, xdg.WmBase, global.version);
        listen(wm_base, connection, onWmBase);
        connection.wm_base = wm_base;
    } else if (offers(global, wl.Shm)) {
        if (connection.shm == null) connection.shm = try registry.bind(global.name, wl.Shm, global.version);
    } else if (offers(global, zxdg.DecorationManagerV1)) {
        if (connection.decoration_manager == null) connection.decoration_manager = try registry.bind(global.name, zxdg.DecorationManagerV1, global.version);
    } else if (offers(global, wp.FractionalScaleManagerV1)) {
        if (connection.fractional_scale_manager == null) connection.fractional_scale_manager = try registry.bind(global.name, wp.FractionalScaleManagerV1, global.version);
    } else if (offers(global, wp.Viewporter)) {
        if (connection.viewporter == null) connection.viewporter = try registry.bind(global.name, wp.Viewporter, global.version);
    } else if (offers(global, wp.CursorShapeManagerV1)) {
        if (connection.cursor_shape_manager == null) connection.cursor_shape_manager = try registry.bind(global.name, wp.CursorShapeManagerV1, global.version);
    } else if (offers(global, xdg.ActivationV1)) {
        if (connection.activation == null) connection.activation = try registry.bind(global.name, xdg.ActivationV1, global.version);
    } else if (offers(global, zxdg.ExporterV2)) {
        if (connection.exporter == null) connection.exporter = try registry.bind(global.name, zxdg.ExporterV2, global.version);
    } else if (offers(global, ext.BackgroundEffectManagerV1)) {
        if (connection.background_effect_manager != null) return;
        const manager = try registry.bind(global.name, ext.BackgroundEffectManagerV1, global.version);
        listen(manager, connection, onBackgroundEffectManager);
        connection.background_effect_manager = manager;
    } else if (offers(global, org.KdeKwinBlurManager)) {
        if (connection.blur_manager == null) connection.blur_manager = try registry.bind(global.name, org.KdeKwinBlurManager, global.version);
    } else if (offers(global, wp.Presentation)) {
        try Presentation.bind(connection, global.name, global.version);
    } else if (offers(global, zwp.IdleInhibitManagerV1)) {
        if (connection.idle_inhibit_manager == null) connection.idle_inhibit_manager = try registry.bind(global.name, zwp.IdleInhibitManagerV1, global.version);
    } else if (offers(global, xdg.SystemBellV1)) {
        if (connection.system_bell == null) connection.system_bell = try registry.bind(global.name, xdg.SystemBellV1, global.version);
    } else if (offers(global, xdg.ToplevelIconManagerV1)) {
        try Icon.bind(connection, global.name, global.version);
    } else if (offers(global, wl.Output)) {
        try connection.outputs.add(registry, global.name, global.version);
    } else if (offers(global, zxdg.OutputManagerV1)) {
        try connection.outputs.bindManager(registry, global.name, global.version);
    } else if (offers(global, wl.Seat)) {
        try connection.seat.bind(registry, global.name, global.version);
        try connection.attachSeat();
    } else if (offers(global, wl.DataDeviceManager)) {
        try connection.selections.clipboard.bind(registry, global.name, global.version);
        try connection.attachSeat();
    } else if (offers(global, zwp.PrimarySelectionDeviceManagerV1)) {
        try connection.selections.primary.bind(registry, global.name, global.version);
        try connection.attachSeat();
    } else if (offers(global, zwp.TextInputManagerV3)) {
        try connection.input_method.bind(registry, global.name, global.version);
        try connection.attachSeat();
    }
}

/// Makes what follows the seat, once the seat and the global it comes from
/// are both bound, in whichever order the registry named them.
fn attachSeat(connection: *Connection) Allocator.Error!void {
    const seat = connection.seat.proxy orelse return;
    try connection.selections.attach(seat);
    try connection.input_method.attach(seat);
}

/// Whether `global` is of the interface that the object type `T` speaks.
fn offers(global: Global, comptime T: type) bool {
    return std.mem.orderZ(u8, global.interface, T.interface.name) == .eq;
}

/// The compositor says what it can do behind a window once the manager is
/// bound, and again whenever that changes. Without `blur` it blurs
/// nothing it was asked to, so each window takes the next way.
fn onBackgroundEffectManager(connection: *Connection, event: ext.BackgroundEffectManagerV1.Event) void {
    switch (event) {
        .capabilities => |said| {
            connection.background_effects = said.flags;
            for (connection.windows.items) |window| window.followBackdrop();
        },
    }
}

fn onWmBase(connection: *Connection, event: xdg.WmBase.Event) void {
    switch (event) {
        .ping => |ping| connection.wm_base.?.pong(ping.serial),
    }
}

/// The window that shows `surface`, if one of this connection's does.
pub fn windowOf(connection: *const Connection, surface: ?*wl.Surface) ?*Window {
    const wanted = surface orelse return null;
    for (connection.windows.items) |window| {
        if (window.wl_surface == wanted) return window;
    }
    return null;
}

/// The window whose input `surface` takes, and where the surface's origin
/// is in that window: its own surface at no offset, or one of its pop-ups
/// where the compositor put it.
pub fn inputOf(connection: *const Connection, surface: ?*wl.Surface) ?Input {
    if (connection.windowOf(surface)) |window| return .{ .window = window, .offset = .{} };
    const wanted = surface orelse return null;
    for (connection.popups.items) |popup| {
        if (popup.wl_surface == wanted) return .{ .window = popup.parent, .offset = popup.corner() };
    }
    return null;
}

pub const Input = struct {
    window: *Window,
    offset: zui.geometry.Point,
};

const display_test = @import("test.zig");

test offers {
    const seat: Global = .{ .name = 7, .interface = "wl_seat", .version = 9 };
    try std.testing.expect(offers(seat, wl.Seat));
    try std.testing.expect(!offers(seat, wl.Shm));

    const decoration: Global = .{ .name = 11, .interface = "zxdg_decoration_manager_v1", .version = 1 };
    try std.testing.expect(offers(decoration, zxdg.DecorationManagerV1));
    try std.testing.expect(offers(.{ .name = 1, .interface = "wl_compositor", .version = 6 }, wl.Compositor));
    try std.testing.expect(offers(.{ .name = 2, .interface = "xdg_wm_base", .version = 6 }, xdg.WmBase));
    try std.testing.expect(offers(.{ .name = 3, .interface = "wp_fractional_scale_manager_v1", .version = 1 }, wp.FractionalScaleManagerV1));
    try std.testing.expect(offers(.{ .name = 4, .interface = "wp_viewporter", .version = 1 }, wp.Viewporter));
    try std.testing.expect(offers(.{ .name = 5, .interface = "wp_cursor_shape_manager_v1", .version = 1 }, wp.CursorShapeManagerV1));
    try std.testing.expect(offers(.{ .name = 26, .interface = "wl_output", .version = 4 }, wl.Output));
    try std.testing.expect(offers(.{ .name = 18, .interface = "zxdg_output_manager_v1", .version = 3 }, zxdg.OutputManagerV1));
    try std.testing.expect(offers(.{ .name = 30, .interface = "xdg_activation_v1", .version = 1 }, xdg.ActivationV1));
    try std.testing.expect(offers(.{ .name = 31, .interface = "zxdg_exporter_v2", .version = 1 }, zxdg.ExporterV2));
    try std.testing.expect(offers(.{ .name = 40, .interface = "ext_background_effect_manager_v1", .version = 1 }, ext.BackgroundEffectManagerV1));
    try std.testing.expect(offers(.{ .name = 41, .interface = "org_kde_kwin_blur_manager", .version = 1 }, org.KdeKwinBlurManager));
    try std.testing.expect(offers(.{ .name = 9, .interface = "zwp_idle_inhibit_manager_v1", .version = 1 }, zwp.IdleInhibitManagerV1));
    try std.testing.expect(offers(.{ .name = 42, .interface = "xdg_system_bell_v1", .version = 1 }, xdg.SystemBellV1));
    try std.testing.expect(offers(.{ .name = 43, .interface = "xdg_toplevel_icon_manager_v1", .version = 1 }, xdg.ToplevelIconManagerV1));
}

test "a display that goes away leaves the windows that were on it" {
    var platform = try display_test.connect();
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "display gone" });
    defer platform.closeWindow(window);
    _ = try display_test.expectEvent(&platform, window, .resize);
    try window.fill(.rgb(0x445566));
    const on = try display_test.expectEvent(&platform, window, .displays);
    const display = on.slice()[0];
    const before = platform.displays();

    // The compositor of the tests keeps its display, so this hands the
    // connection what its registry would say if it went.
    onRegistry(platform.connection, .{ .global_remove = .{ .name = @backingInt(display) } });
    const left = try display_test.expectEvent(&platform, window, .displays);
    try std.testing.expect(!left.contains(display));
    const after = platform.displays();
    try std.testing.expect(after.generation != before.generation);
    try std.testing.expectEqual(before.list.len - 1, after.list.len);
}

test "a change of the displays that a renderer read from the socket ends the wait" {
    const io = std.testing.io;
    var session: display_test.Session = undefined;
    try session.start(.{ .changes_display = true });
    defer session.stop() catch |err| std.debug.panic("the fake compositor failed: {t}", .{err});
    const platform = &session.platform;
    const before = platform.displays().generation;
    // A renderer reads the socket for a queue of its own, and what comes for
    // the platform stays in the platform's.
    const queue = try platform.connection.display.createQueue();
    defer queue.destroy();
    try std.testing.expectEqual(.SUCCESS, platform.connection.display.roundtripQueue(queue));

    const timeout: Io.Duration = .fromSeconds(5);
    const start = Io.Clock.awake.now(io);
    var out: [4]input.Envelope = undefined;
    try std.testing.expectEqual(0, try platform.wait(.{ .duration = .{ .raw = timeout, .clock = .awake } }, &out));
    try std.testing.expect(platform.displays().generation != before);
    try std.testing.expect(start.durationTo(Io.Clock.awake.now(io)).nanoseconds < timeout.nanoseconds);
}
