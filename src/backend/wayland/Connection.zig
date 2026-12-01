//! The connection to the compositor and what the windows of one platform
//! share: the globals, the seat, the events that wait for `wait`, and the
//! descriptor that wakes it.
//!
//! Listeners hold a pointer to the connection, so it keeps one address from
//! `create` to `destroy`, as a `std.Build.Step` does. The loop in `wait`
//! follows `batchAwaitConcurrent` in std/Io/Threaded.zig: a deadline, a poll,
//! and another round when the poll ended early.
//!
//! `wait` blocks in `std.posix.ppoll` and not through `std.Io`. An `Io`
//! operation would read the socket itself, and libwayland has to do that
//! read under its own lock.

const Connection = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const posix = std.posix;
const log = std.log.scoped(.wayland);

const zui = @import("zui");
const geometry = zui.geometry;
const input = zui.input;

const wl = @import("ffi/wl.zig");
const wp = @import("ffi/wp.zig");
const xdg = @import("ffi/xdg.zig");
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
decoration_manager: ?*xdg.DecorationManager = null,
fractional_scale_manager: ?*wp.FractionalScaleManager = null,
viewporter: ?*wp.Viewporter = null,

seat: ?*wl.Seat = null,
/// The registry's number for `seat`, to know it when the compositor takes
/// the seat away.
seat_name: u32 = 0,
pointer: ?*wl.Pointer = null,
/// The window under the pointer.
pointer_focus: ?*Window = null,
pointer_position: geometry.Point = .{},
/// What the pointer scrolled since its last frame.
scroll: geometry.Point = .{},

windows: std.ArrayList(*Window) = .empty,
next_window_id: u32 = 0,
/// What the listeners reported and `wait` has not handed out yet.
events: std.Deque(input.Envelope) = .empty,
/// A listener cannot return an error. The first one that fails leaves the
/// error here, and the next `wait` returns it.
failure: ?Allocator.Error = null,

pub const Options = struct {
    /// Names the application to the compositor, which groups windows and
    /// finds the desktop entry by it.
    app_id: []const u8 = "zui",
    /// The display to connect to: the name of a socket in the runtime
    /// directory, or an absolute path. Null leaves the choice to
    /// libwayland, which reads `WAYLAND_DISPLAY`.
    display: ?[]const u8 = null,
};

pub const CreateError = Allocator.Error || wl.Display.ConnectError || wl.Display.Error || Wake.InitError || error{
    /// The compositor has no `wl_compositor` or no `xdg_wm_base`, and so
    /// no way to show a window.
    ProtocolUnsupported,
};

pub const WaitError = Allocator.Error || wl.Display.Error || error{SystemResources} || posix.UnexpectedError;

pub fn create(gpa: Allocator, io: Io, options: Options) CreateError!*Connection {
    const connection = try gpa.create(Connection);
    errdefer gpa.destroy(connection);

    const app_id = try gpa.dupeSentinel(u8, options.app_id, 0);
    errdefer gpa.free(app_id);

    const display = display: {
        const name = if (options.display) |name| try gpa.dupeSentinel(u8, name, 0) else null;
        defer if (name) |owned| gpa.free(owned);
        break :display try wl.Display.connect(if (name) |owned| owned.ptr else null);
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
    };
    errdefer connection.destroyGlobals();
    registry.setListener(Connection, onRegistry, connection);

    // The compositor answers the registry with every global it has.
    display.roundtrip() catch |err| return connection.report(err);
    if (connection.failure) |err| return err;
    if (connection.compositor == null or connection.wm_base == null) {
        log.err("the compositor offers no {s}", .{if (connection.compositor == null) wl.Compositor.name else xdg.WmBase.name});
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
    connection.events.deinit(gpa);
    connection.destroyGlobals();
    connection.wake.deinit();
    connection.display.disconnect();
    gpa.free(connection.app_id);
    gpa.destroy(connection);
}

fn destroyGlobals(connection: *Connection) void {
    connection.dropSeat();
    if (connection.viewporter) |viewporter| viewporter.destroy();
    if (connection.fractional_scale_manager) |manager| manager.destroy();
    if (connection.decoration_manager) |manager| manager.destroy();
    if (connection.shm) |shm| shm.destroy();
    if (connection.wm_base) |wm_base| wm_base.destroy();
    if (connection.compositor) |compositor| compositor.destroy();
    connection.registry.destroy();
}

/// Blocks until an event arrives, a window is woken, or `timeout` passes.
/// Writes the events to `out`, oldest first, and returns how many. Events
/// that do not fit stay for the next call.
pub fn wait(connection: *Connection, timeout: Io.Timeout, out: []input.Envelope) WaitError!usize {
    const deadline = timeout.toTimestamp(connection.io);
    while (true) {
        const round = try connection.pump(deadline);
        if (connection.events.len != 0 or round != .dispatched) break;
    }
    var count: usize = 0;
    while (count < out.len) : (count += 1) {
        out[count] = connection.events.popFront() orelse break;
    }
    return count;
}

/// Queues `event` for `wait` to hand out.
pub fn push(connection: *Connection, window: *const Window, event: input.Event) void {
    connection.events.pushBack(connection.gpa, .{ .window = window.id(), .event = event }) catch |err| connection.fail(err);
}

/// Keeps an error that a listener or a request ran into, for the next
/// `wait` to return.
pub fn fail(connection: *Connection, err: Allocator.Error) void {
    if (connection.failure == null) connection.failure = err;
}

/// Drops what the connection knows about `window`, which is closing.
pub fn forget(connection: *Connection, window: *Window) void {
    const index = std.mem.findScalar(*Window, connection.windows.items, window).?;
    _ = connection.windows.swapRemove(index);
    if (connection.pointer_focus == window) connection.pointer_focus = null;

    // No event may name a window after it closed.
    var remaining = connection.events.len;
    while (remaining != 0) : (remaining -= 1) {
        const envelope = connection.events.popFront().?;
        if (envelope.window != window.id()) connection.events.pushBackAssumeCapacity(envelope);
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

    var fds = [_]posix.pollfd{
        .{ .fd = display.fd(), .events = posix.POLL.IN, .revents = 0 },
        .{ .fd = connection.wake.fd, .events = posix.POLL.IN, .revents = 0 },
    };
    display.flush() catch |err| switch (err) {
        // The socket is full. Sleep until it has room as well, and the
        // next round sends the rest.
        error.WouldBlock => fds[0].events |= posix.POLL.OUT,
        else => |e| return connection.report(e),
    };

    const sleep: ?posix.timespec = sleep: {
        // Events that the dispatch above queued go out now, and this round
        // only collects what else is ready.
        if (connection.events.len != 0) break :sleep .{ .sec = 0, .nsec = 0 };
        const until = deadline orelse break :sleep null;
        const nanoseconds = @max(0, until.durationFromNow(io).raw.nanoseconds);
        break :sleep .{
            .sec = std.math.lossyCast(isize, @divFloor(nanoseconds, std.time.ns_per_s)),
            .nsec = @intCast(@mod(nanoseconds, std.time.ns_per_s)),
        };
    };
    _ = posix.ppoll(&fds, if (sleep) |*timespec| timespec else null, null) catch |err| switch (err) {
        // A signal ended the sleep. The caller's loop starts another.
        error.SignalInterrupt => return .dispatched,
        else => |e| return e,
    };

    if (fds[0].revents & (posix.POLL.IN | posix.POLL.ERR | posix.POLL.HUP) != 0) {
        owes_read = false;
        display.readEvents() catch |err| return connection.report(err);
    }
    try connection.dispatch();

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
fn dispatch(connection: *Connection) (Allocator.Error || wl.Display.Error)!void {
    connection.display.dispatchPending() catch |err| return connection.report(err);
    if (connection.failure) |err| {
        connection.failure = null;
        return err;
    }
}

/// Logs why the connection died, and returns the error.
fn report(connection: *Connection, err: wl.Display.Error) wl.Display.Error {
    switch (err) {
        error.ConnectionLost => log.err("the connection to the compositor is lost", .{}),
        error.ProtocolError => {
            const protocol_error = connection.display.protocolError();
            log.err("the compositor rejected a request: error {d} on {s}#{d}", .{
                protocol_error.code,
                protocol_error.interface orelse "an unknown object",
                protocol_error.id,
            });
        },
    }
    return err;
}

fn onRegistry(connection: *Connection, event: wl.Registry.Event) void {
    switch (event) {
        .global => |global| connection.bind(global) catch |err| connection.fail(err),
        .global_remove => |name| {
            if (connection.seat != null and name == connection.seat_name) connection.dropSeat();
        },
    }
}

/// Binds `global` if the platform uses it and has none of its kind yet.
fn bind(connection: *Connection, global: wl.Registry.Global) Allocator.Error!void {
    const registry = connection.registry;
    if (global.is(wl.Compositor)) {
        if (connection.compositor == null) connection.compositor = try registry.bind(global, wl.Compositor);
    } else if (global.is(xdg.WmBase)) {
        if (connection.wm_base != null) return;
        const wm_base = try registry.bind(global, xdg.WmBase);
        wm_base.setListener(Connection, onWmBase, connection);
        connection.wm_base = wm_base;
    } else if (global.is(wl.Shm)) {
        if (connection.shm == null) connection.shm = try registry.bind(global, wl.Shm);
    } else if (global.is(xdg.DecorationManager)) {
        if (connection.decoration_manager == null) connection.decoration_manager = try registry.bind(global, xdg.DecorationManager);
    } else if (global.is(wp.FractionalScaleManager)) {
        if (connection.fractional_scale_manager == null) connection.fractional_scale_manager = try registry.bind(global, wp.FractionalScaleManager);
    } else if (global.is(wp.Viewporter)) {
        if (connection.viewporter == null) connection.viewporter = try registry.bind(global, wp.Viewporter);
    } else if (global.is(wl.Seat)) {
        // The platform follows one seat, the first the compositor names.
        if (connection.seat != null) return;
        const seat = try registry.bind(global, wl.Seat);
        seat.setListener(Connection, onSeat, connection);
        connection.seat = seat;
        connection.seat_name = global.name;
    }
}

fn onWmBase(connection: *Connection, event: xdg.WmBase.Event) void {
    switch (event) {
        .ping => |serial| connection.wm_base.?.pong(serial),
    }
}

fn onSeat(connection: *Connection, event: wl.Seat.Event) void {
    switch (event) {
        .capabilities => |capabilities| {
            if (!capabilities.pointer) {
                connection.dropPointer();
            } else if (connection.pointer == null) {
                const pointer = connection.seat.?.getPointer() catch |err| return connection.fail(err);
                pointer.setListener(Connection, onPointer, connection);
                connection.pointer = pointer;
            }
        },
    }
}

fn dropSeat(connection: *Connection) void {
    const seat = connection.seat orelse return;
    connection.dropPointer();
    seat.destroy();
    connection.seat = null;
}

fn dropPointer(connection: *Connection) void {
    const pointer = connection.pointer orelse return;
    pointer.destroy();
    connection.pointer = null;
    connection.scroll = .{};
    if (connection.pointer_focus) |window| {
        connection.pointer_focus = null;
        connection.push(window, .pointer_leave);
    }
}

fn onPointer(connection: *Connection, event: wl.Pointer.Event) void {
    switch (event) {
        .enter => |enter| {
            const window = connection.windowOf(enter.surface) orelse return;
            connection.pointer_focus = window;
            connection.pointer_position = .{ .x = enter.x, .y = enter.y };
            connection.push(window, .{ .pointer_move = connection.pointer_position });
        },
        .leave => {
            const window = connection.pointer_focus orelse return;
            connection.pointer_focus = null;
            connection.scroll = .{};
            connection.push(window, .pointer_leave);
        },
        .motion => |motion| {
            const window = connection.pointer_focus orelse return;
            connection.pointer_position = .{ .x = motion.x, .y = motion.y };
            connection.push(window, .{ .pointer_move = connection.pointer_position });
        },
        .button => |button| {
            const window = connection.pointer_focus orelse return;
            connection.push(window, .{ .pointer_button = .{
                .position = connection.pointer_position,
                .button = buttonOf(button.button) orelse return,
                .pressed = button.pressed,
            } });
        },
        .axis => |axis| {
            switch (axis.axis) {
                .vertical => connection.scroll.y += axis.value,
                .horizontal => connection.scroll.x += axis.value,
            }
            // A compositor that sends no frames sends each axis alone.
            if (!connection.pointer.?.hasFrames()) connection.pushScroll();
        },
        .frame => connection.pushScroll(),
    }
}

/// Reports what the pointer scrolled on both axes as one event.
fn pushScroll(connection: *Connection) void {
    const delta = connection.scroll;
    connection.scroll = .{};
    if (delta.x == 0 and delta.y == 0) return;
    const window = connection.pointer_focus orelse return;
    connection.push(window, .{ .scroll = .{ .position = connection.pointer_position, .delta = delta } });
}

fn windowOf(connection: *const Connection, surface: ?*wl.Surface) ?*Window {
    const wanted = surface orelse return null;
    for (connection.windows.items) |window| {
        if (window.wl_surface == wanted) return window;
    }
    return null;
}

/// The button of a Linux input event code, as linux/input-event-codes.h
/// numbers them. The platform reports no other button.
fn buttonOf(code: u32) ?input.Event.Button {
    return switch (code) {
        0x110 => .left,
        0x111 => .right,
        0x112 => .middle,
        else => null,
    };
}

test buttonOf {
    try std.testing.expectEqual(.left, buttonOf(0x110));
    try std.testing.expectEqual(.right, buttonOf(0x111));
    try std.testing.expectEqual(.middle, buttonOf(0x112));
    try std.testing.expectEqual(null, buttonOf(0x113));
}
