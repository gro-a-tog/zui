//! What the providers of one app's windows share: one task that speaks
//! AT-SPI2 for every window, and the one application a screen reader finds.
//! The task makes every D-Bus call, so a frame never waits on the bus, and
//! until `org.a11y.Status` says a tool listens it costs one idle connection.
//! It keeps each window's tree either way, so each update meets its tree.

const Context = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const linux = std.os.linux;
const log = std.log.scoped(.atspi);

const dbus = @import("dbus");
const Connection = dbus.Connection;
const Message = dbus.Message;
const zui = @import("zui");
const input = zui.input;

const accessibility = zui.accessibility;
const Application = @import("Application.zig");
const events = @import("events.zig");

shared: *Shared,

/// How a test points a context at buses of its own, in place of what the
/// environment names.
pub const Options = struct {
    /// The address of the session bus. Null reads `DBUS_SESSION_BUS_ADDRESS`
    /// and `NO_AT_BRIDGE` from the environment the process started with.
    session_bus_address: ?[]const u8 = null,
    /// What a tool reads as the application's name. Null takes the
    /// program's name.
    name: ?[]const u8 = null,
};

/// How many actions a tool may ask of one window before the window takes
/// them.
pub const request_capacity = 8;

/// How long the task waits for the windows' trees, once it has said that a
/// tool listens, before it registers the application. The first tool that
/// looks, which the registry tells of the application at once, then has a
/// tree to read.
const tree_wait: Io.Duration = .fromSeconds(1);

/// The launcher on the session bus, which knows the accessibility bus.
const launcher_name = "org.a11y.Bus";
const launcher_path = "/org/a11y/bus";
const status_interface = "org.a11y.Status";
const status_rule = "type='signal',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged',path='/org/a11y/bus'";

/// The registry on the accessibility bus, which embeds applications in the
/// desktop's tree and knows which events tools listen for.
const registry_name = "org.a11y.atspi.Registry";
const registry_path = "/org/a11y/atspi/registry";
const registry_interface = "org.a11y.atspi.Registry";
const socket_path = "/org/a11y/atspi/accessible/root";
const socket_interface = "org.a11y.atspi.Socket";

/// What the windows and the task share.
const Shared = struct {
    gpa: Allocator,
    io: Io,
    session_bus_address: ?[]u8,
    name: ?[]u8,
    /// Guards `windows`, `closed`, `pending`, `next_number` and the requests
    /// of each window.
    lock: Io.Mutex = .init,
    is_active: std.atomic.Value(bool) = .init(false),
    /// The windows that are open, oldest first.
    windows: std.ArrayList(*Window) = .empty,
    /// The number the next window takes. No two windows of one context
    /// take the same.
    next_number: u32 = 1,
    /// The numbers of the windows that closed since the task last looked.
    /// It keeps room for one more for each open window, so that a window
    /// closes without allocating.
    closed: std.ArrayList(u32) = .empty,
    /// The updates the windows handed over that the task has not taken.
    pending: Pending = .{},
    /// Readable while `pending` or `closed` holds what the task has not
    /// seen.
    signal: Signal,
    task: ?Io.Future(Io.Cancelable!void) = null,

    /// Says whether a tool listens, and wakes each window's loop when that
    /// changed, which then asks its provider again. A tool that stops
    /// listening forgets what it asked for.
    fn setActive(shared: *Shared, active: bool) void {
        if (shared.is_active.swap(active, .acq_rel) == active) return;
        shared.lock.lockUncancelable(shared.io);
        defer shared.lock.unlock(shared.io);
        for (shared.windows.items) |window| {
            if (!active) window.request_count.store(0, .release);
            window.notify();
        }
    }

    /// The open window numbered `number`. The caller holds the lock.
    fn windowNumbered(shared: *const Shared, number: u32) ?*Window {
        for (shared.windows.items) |window| {
            if (window.number == number) return window;
        }
        return null;
    }
};

/// What the context keeps of one window while it is open: its number, its
/// wake queue, and the actions a tool asked of it. It lives at one address
/// from `open` to `close`, and the task reaches it only under the lock.
pub const Window = struct {
    shared: *Shared,
    /// The number that the paths of the window's objects carry.
    number: u32,
    /// The window's wake queue, posted when what its provider's `isActive`
    /// or `hasRequest` answers changed.
    wake: ?*input.Wake,
    request_count: std.atomic.Value(u32) = .init(0),
    requests: [request_capacity]accessibility.Request = undefined,

    /// Wakes the window's loop.
    fn notify(window: *Window) void {
        if (window.wake) |wake| wake.post(window.shared.io, accessibility.wake_token);
    }

    /// Whether a tool listens: the app is registered on the accessibility
    /// bus of a desktop that says a tool reads it.
    pub fn isActive(window: *const Window) bool {
        return window.shared.is_active.load(.acquire);
    }

    /// Whether a tool asked the window for an action it has not taken.
    pub fn hasRequest(window: *const Window) bool {
        return window.request_count.load(.acquire) != 0;
    }

    /// The oldest action a tool asked of the window that it has not taken.
    pub fn takeRequest(window: *Window) ?accessibility.Request {
        const shared = window.shared;
        shared.lock.lockUncancelable(shared.io);
        defer shared.lock.unlock(shared.io);
        const count = window.request_count.load(.monotonic);
        if (count == 0) return null;
        const first = window.requests[0];
        std.mem.copyForwards(accessibility.Request, window.requests[0 .. count - 1], window.requests[1..count]);
        window.request_count.store(count - 1, .release);
        return first;
    }

    /// Hands the task what changed in the window after a frame. It copies
    /// the update, does no D-Bus work, and allocates only when the updates
    /// waiting are larger than any before.
    pub fn update(window: *Window, changes: *const accessibility.Update) Allocator.Error!void {
        const shared = window.shared;
        {
            shared.lock.lockUncancelable(shared.io);
            defer shared.lock.unlock(shared.io);
            try shared.pending.append(shared.gpa, window.number, changes);
        }
        shared.signal.set();
    }

    /// Stops keeping the window, which has closed. The task takes its frame
    /// out of the application.
    pub fn close(window: *Window) void {
        const shared = window.shared;
        {
            shared.lock.lockUncancelable(shared.io);
            defer shared.lock.unlock(shared.io);
            const index = std.mem.findScalar(*Window, shared.windows.items, window).?;
            _ = shared.windows.orderedRemove(index);
            shared.closed.appendAssumeCapacity(window.number);
        }
        shared.signal.set();
        shared.gpa.destroy(window);
    }
};

pub const InitError = Allocator.Error || Signal.InitError;

/// Starts the task that speaks for every window of an app, on the session
/// bus that the environment names.
pub fn init(gpa: Allocator, io: Io) InitError!Context {
    return initWith(gpa, io, .{});
}

/// Starts the task that speaks for every window of an app, with what
/// `options` names in place of the environment.
pub fn initWith(gpa: Allocator, io: Io, options: Options) InitError!Context {
    const shared = try gpa.create(Shared);
    errdefer gpa.destroy(shared);
    const address = if (options.session_bus_address) |text| try gpa.dupe(u8, text) else null;
    errdefer if (address) |text| gpa.free(text);
    const name = if (options.name) |text| try gpa.dupe(u8, text) else null;
    errdefer if (name) |text| gpa.free(text);
    shared.* = .{ .gpa = gpa, .io = io, .session_bus_address = address, .name = name, .signal = try .init() };
    shared.task = io.concurrent(run, .{shared}) catch |err| switch (err) {
        error.ConcurrencyUnavailable => task: {
            log.info("screen readers cannot read this app: its io runs nothing concurrently", .{});
            break :task null;
        },
    };
    return .{ .shared = shared };
}

/// Stops the task, which leaves the buses. Every window is closed by now.
pub fn deinit(context: *Context) void {
    const shared = context.shared;
    const gpa = shared.gpa;
    std.safety.assert(shared.windows.items.len == 0);
    if (shared.task) |*task| task.cancel(shared.io) catch {};
    shared.windows.deinit(gpa);
    shared.closed.deinit(gpa);
    shared.pending.deinit(gpa);
    shared.signal.deinit();
    if (shared.session_bus_address) |text| gpa.free(text);
    if (shared.name) |text| gpa.free(text);
    gpa.destroy(shared);
    context.* = undefined;
}

/// Starts keeping a window that opens, whose loop `wake` wakes. The window
/// takes the next number.
pub fn open(context: *Context, wake: ?*input.Wake) Allocator.Error!*Window {
    const shared = context.shared;
    const gpa = shared.gpa;
    const window = try gpa.create(Window);
    errdefer gpa.destroy(window);
    shared.lock.lockUncancelable(shared.io);
    defer shared.lock.unlock(shared.io);
    try shared.windows.ensureUnusedCapacity(gpa, 1);
    try shared.closed.ensureUnusedCapacity(gpa, shared.windows.items.len + 1);
    window.* = .{ .shared = shared, .number = shared.next_number, .wake = wake };
    shared.next_number += 1;
    shared.windows.appendAssumeCapacity(window);
    return window;
}

/// Updates in flight from the windows to the task, each with the number of
/// its window, copied into lists that keep their capacity. A node's name
/// and children sit in `bytes` and `ids` until the task takes the lists and
/// points the nodes at them.
const Pending = struct {
    updates: std.ArrayList(Header) = .empty,
    nodes: std.ArrayList(accessibility.Node) = .empty,
    spans: std.ArrayList([2]Span) = .empty,
    bytes: std.ArrayList(u8) = .empty,
    ids: std.ArrayList(accessibility.Id) = .empty,

    const Header = struct { window: u32, first: usize, len: usize, root: accessibility.Id, focus: ?accessibility.Id };
    const Span = struct { start: usize, len: usize };

    fn deinit(pending: *Pending, gpa: Allocator) void {
        pending.updates.deinit(gpa);
        pending.nodes.deinit(gpa);
        pending.spans.deinit(gpa);
        pending.bytes.deinit(gpa);
        pending.ids.deinit(gpa);
        pending.* = undefined;
    }

    fn clear(pending: *Pending) void {
        pending.updates.clearRetainingCapacity();
        pending.nodes.clearRetainingCapacity();
        pending.spans.clearRetainingCapacity();
        pending.bytes.clearRetainingCapacity();
        pending.ids.clearRetainingCapacity();
    }

    /// Copies `changes`, which window `number` handed over. When it fails,
    /// it copied nothing.
    fn append(pending: *Pending, gpa: Allocator, number: u32, changes: *const accessibility.Update) Allocator.Error!void {
        var byte_count: usize = 0;
        var id_count: usize = 0;
        for (changes.nodes) |node| {
            byte_count += node.name.len;
            id_count += node.children.len;
        }
        try pending.updates.ensureUnusedCapacity(gpa, 1);
        try pending.nodes.ensureUnusedCapacity(gpa, changes.nodes.len);
        try pending.spans.ensureUnusedCapacity(gpa, changes.nodes.len);
        try pending.bytes.ensureUnusedCapacity(gpa, byte_count);
        try pending.ids.ensureUnusedCapacity(gpa, id_count);
        pending.updates.appendAssumeCapacity(.{ .window = number, .first = pending.nodes.items.len, .len = changes.nodes.len, .root = changes.root, .focus = changes.focus });
        for (changes.nodes) |node| {
            const name: Span = .{ .start = pending.bytes.items.len, .len = node.name.len };
            pending.bytes.appendSliceAssumeCapacity(node.name);
            const children: Span = .{ .start = pending.ids.items.len, .len = node.children.len };
            pending.ids.appendSliceAssumeCapacity(node.children);
            var copy = node;
            copy.name = "";
            copy.children = &.{};
            pending.nodes.appendAssumeCapacity(copy);
            pending.spans.appendAssumeCapacity(.{ name, children });
        }
    }

    /// Points each node at its name and children, once nothing appends.
    fn resolve(pending: *Pending) void {
        for (pending.nodes.items, pending.spans.items) |*node, spans| {
            node.name = pending.bytes.items[spans[0].start..][0..spans[0].len];
            node.children = pending.ids.items[spans[1].start..][0..spans[1].len];
        }
    }

    /// The number of the window that handed over update `index`.
    fn windowOf(pending: *const Pending, index: usize) u32 {
        return pending.updates.items[index].window;
    }

    fn get(pending: *const Pending, index: usize) accessibility.Update {
        const header = pending.updates.items[index];
        return .{ .nodes = pending.nodes.items[header.first..][0..header.len], .root = header.root, .focus = header.focus };
    }
};

/// A Linux eventfd that a window makes readable to wake the task. Unlike
/// `std.Io.Event`, a batch can wait on it beside sockets.
const Signal = struct {
    fd: linux.fd_t,

    pub const InitError = error{ ProcessFdQuotaExceeded, SystemFdQuotaExceeded, SystemResources } || std.posix.UnexpectedError;

    fn init() Signal.InitError!Signal {
        const created = linux.eventfd(0, linux.EFD.CLOEXEC);
        return switch (linux.errno(created)) {
            .SUCCESS => .{ .fd = @intCast(created) },
            .MFILE => error.ProcessFdQuotaExceeded,
            .NFILE => error.SystemFdQuotaExceeded,
            .NODEV, .NOMEM => error.SystemResources,
            else => |err| std.posix.unexpectedErrno(err),
        };
    }

    fn deinit(signal: *Signal) void {
        _ = linux.close(signal.fd);
        signal.* = undefined;
    }

    /// Makes the descriptor readable. Any thread may call it, and it never
    /// blocks.
    fn set(signal: *const Signal) void {
        const one: u64 = 1;
        // It fails only when the count is at its limit, and then the
        // descriptor is readable already.
        _ = linux.write(signal.fd, std.mem.asBytes(&one), @sizeOf(u64));
    }

    fn file(signal: *const Signal) Io.File {
        return .{ .handle = signal.fd, .flags = .{ .nonblocking = false } };
    }
};

/// The task: serves until `deinit` cancels it or the session bus goes away.
fn run(shared: *Shared) Io.Cancelable!void {
    defer shared.setActive(false);
    serve(shared) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => log.warn("screen readers can no longer read this app: {t}", .{err}),
    };
}

fn serve(shared: *Shared) !void {
    const gpa = shared.gpa;
    var environment: Environment = try .read(gpa, shared);
    defer environment.deinit(gpa);
    // Each of these is how a desktop says that nobody will read the app, so
    // the app says it only to whoever debugs it.
    if (environment.is_off) {
        log.debug("NO_AT_BRIDGE is set, so screen readers will not read this app", .{});
        return;
    }
    const address = environment.session_bus_address orelse {
        log.debug("no session bus is named, so screen readers will not read this app", .{});
        return;
    };

    // A machine with no session bus is no fault of the program's.
    const session = Connection.connect(gpa, shared.io, address) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => {
            log.debug("cannot reach the session bus, so screen readers will not read this app: {t}", .{err});
            return;
        },
    };
    var serving: Serving = .{ .shared = shared, .session = session, .app = undefined };
    defer serving.session.deinit();
    serving.app = try .init(gpa, environment.name());
    defer serving.deinit();
    try serving.session.hello();
    serving.watchStatus() catch |err| switch (err) {
        // A desktop with no launcher has no screen reader either.
        error.NoLauncher => return,
        else => |e| return e,
    };

    while (true) {
        if (serving.is_enabled != (serving.bus != null)) {
            if (serving.is_enabled) serving.connectBus() catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                else => {
                    log.warn("cannot register on the accessibility bus: {t}", .{err});
                    serving.disconnectBus();
                    // Until the desktop says again that a tool listens.
                    serving.is_enabled = false;
                },
            } else serving.disconnectBus();
            // Connecting hears the session bus, which may have said since
            // that no tool listens.
            continue;
        }
        // A wait for a reply may read messages past the reply, and no later
        // read tells of those.
        if (!try serving.handleRead()) try serving.waitOnce();
    }
}

/// What the environment says to a context.
const Environment = struct {
    session_bus_address: ?[]const u8 = null,
    is_off: bool = false,
    /// The environment as the process started with it, which the address
    /// points into.
    bytes: ?[]u8 = null,
    /// The name a test gave, which takes the place of the program's.
    given_name: ?[]const u8 = null,
    /// The program's name, as the kernel keeps it.
    program_name: [16]u8 = undefined,
    program_name_len: usize = 0,

    fn read(gpa: Allocator, shared: *const Shared) !Environment {
        var environment: Environment = .{ .given_name = shared.name };
        if (shared.name == null) environment.readProgramName(shared.io);
        if (shared.session_bus_address) |address| {
            environment.session_bus_address = address;
            return environment;
        }
        const file = Io.Dir.openFileAbsolute(shared.io, "/proc/self/environ", .{}) catch |err| {
            log.info("cannot read the environment: {t}", .{err});
            return environment;
        };
        defer file.close(shared.io);
        var reader = file.readerStreaming(shared.io, &.{});
        const bytes = try reader.interface.allocRemaining(gpa, .limited(1 << 20));
        environment.bytes = bytes;
        var entries = std.mem.splitScalar(u8, bytes, 0);
        while (entries.next()) |entry| {
            if (std.mem.startsWith(u8, entry, "DBUS_SESSION_BUS_ADDRESS=")) {
                environment.session_bus_address = entry["DBUS_SESSION_BUS_ADDRESS=".len..];
            } else if (std.mem.eql(u8, entry, "NO_AT_BRIDGE=1")) {
                environment.is_off = true;
            }
        }
        return environment;
    }

    /// Reads the program's name, which the kernel keeps in
    /// `/proc/self/comm` with a line feed after it.
    fn readProgramName(environment: *Environment, io: Io) void {
        const text = Io.Dir.cwd().readFile(io, "/proc/self/comm", &environment.program_name) catch return;
        environment.program_name_len = std.mem.trimEnd(u8, text, "\n").len;
    }

    /// What a tool reads as the application's name.
    fn name(environment: *const Environment) []const u8 {
        if (environment.given_name) |given| return given;
        if (environment.program_name_len == 0) return "zui";
        return environment.program_name[0..environment.program_name_len];
    }

    fn deinit(environment: *Environment, gpa: Allocator) void {
        if (environment.bytes) |bytes| gpa.free(bytes);
        environment.* = undefined;
    }
};

/// The task's state while it serves.
const Serving = struct {
    shared: *Shared,
    session: Connection,
    /// The accessibility bus, while the application is registered there.
    bus: ?Connection = null,
    app: Application,
    listeners: events.Listeners = .{},
    events: std.ArrayList(events.Event) = .empty,
    /// The updates the task took from the windows, which keep their
    /// capacity for the next ones.
    taken: Pending = .{},
    /// The numbers of the windows that closed, as the task took them.
    closed: std.ArrayList(u32) = .empty,
    /// What `org.a11y.Status` said last.
    status: Status = .{},
    is_enabled: bool = false,

    const Status = struct {
        is_enabled: bool = false,
        screen_reader_enabled: bool = false,
    };

    fn deinit(serving: *Serving) void {
        const gpa = serving.shared.gpa;
        if (serving.bus) |*bus| bus.deinit();
        serving.app.deinit();
        serving.listeners.deinit(gpa);
        serving.events.deinit(gpa);
        serving.taken.deinit(gpa);
        serving.closed.deinit(gpa);
    }

    /// Asks the session bus for the changes of `org.a11y.Status`, then reads
    /// it once.
    fn watchStatus(serving: *Serving) !void {
        const session = &serving.session;
        try session.addMatch(status_rule);
        const serial = try session.beginCall(launcher_name, launcher_path, "org.freedesktop.DBus.Properties", "GetAll", "s");
        try session.out.writeString(status_interface);
        try session.send();
        const reply = try session.waitReply(serial, SessionMessages{ .serving = serving });
        if (reply.kind != .method_return or !std.mem.eql(u8, reply.signature, "a{sv}")) {
            log.debug("the session bus has no accessibility bus launcher: {s}", .{reply.error_name orelse "bad reply"});
            return error.NoLauncher;
        }
        var body = reply.decoder();
        try serving.readStatus(&body);
    }

    /// Reads the properties of `org.a11y.Status` from a dict of variants.
    fn readStatus(serving: *Serving, body: *dbus.Decoder) dbus.Decoder.Error!void {
        const array = try body.beginArray(.dict_entry_begin);
        while (body.hasNext(array)) {
            try body.beginStruct();
            const name = try body.readString();
            const contents = try body.readVariant();
            const is_boolean = std.mem.eql(u8, contents, "b");
            if (is_boolean and std.mem.eql(u8, name, "IsEnabled")) {
                serving.status.is_enabled = try body.readBoolean();
            } else if (is_boolean and std.mem.eql(u8, name, "ScreenReaderEnabled")) {
                serving.status.screen_reader_enabled = try body.readBoolean();
            } else {
                try body.skip(contents);
            }
        }
        try body.endArray(array);
        serving.is_enabled = serving.status.is_enabled or serving.status.screen_reader_enabled;
    }

    /// Handles a message from the session bus: a change of the status, or a
    /// call this context does not answer there.
    fn onSession(serving: *Serving, message: *const Message) Connection.WriteError!void {
        switch (message.kind) {
            .method_call => try Connection.Refuse.handle(.{}, &serving.session, message),
            .signal => {
                if (!message.isSignal("org.freedesktop.DBus.Properties", "PropertiesChanged")) return;
                if (!std.mem.eql(u8, message.path.?, launcher_path) or !std.mem.eql(u8, message.signature, "sa{sv}as")) return;
                var body = message.decoder();
                const interface = body.readString() catch return;
                if (!std.mem.eql(u8, interface, status_interface)) return;
                serving.readStatus(&body) catch return;
            },
            else => {},
        }
    }

    /// Handles a message from the accessibility bus: a tool's call, or a
    /// change of the events tools listen for.
    fn onBus(serving: *Serving, connection: *Connection, message: *const Message) Connection.WriteError!void {
        switch (message.kind) {
            .method_call => try serving.app.answer(connection, message, Asker{ .shared = serving.shared }),
            .signal => {
                const registered = message.isSignal(registry_interface, "EventListenerRegistered");
                if (!registered and !message.isSignal(registry_interface, "EventListenerDeregistered")) return;
                // The registry of at-spi2-core 2.58 sends the properties a
                // tool asked for after the event's name.
                if (!std.mem.eql(u8, message.signature, "ssas") and !std.mem.eql(u8, message.signature, "ss")) return;
                var body = message.decoder();
                _ = body.readString() catch return;
                const event = body.readString() catch return;
                if (registered) {
                    try serving.listeners.add(serving.shared.gpa, event);
                } else {
                    serving.listeners.remove(serving.shared.gpa, event);
                }
            },
            else => {},
        }
    }

    /// Connects to the accessibility bus and registers the application.
    fn connectBus(serving: *Serving) !void {
        const gpa = serving.shared.gpa;
        const session = &serving.session;
        const ask = try session.beginCall(launcher_name, launcher_path, launcher_name, "GetAddress", "");
        try session.send();
        const told = try session.waitReply(ask, SessionMessages{ .serving = serving });
        if (told.kind != .method_return or !std.mem.eql(u8, told.signature, "s")) return error.BadReply;
        var body = told.decoder();
        // The address points into the session's input, which the next read
        // moves.
        const address = try gpa.dupe(u8, try body.readString());
        defer gpa.free(address);

        serving.bus = try Connection.connect(gpa, serving.shared.io, address);
        const bus = &serving.bus.?;
        try bus.hello();
        try serving.app.register(bus.uniqueName(), "", "");

        // Each window sends its whole tree once it hears that a tool
        // listens.
        for (serving.app.frames.items) |*frame| frame.is_fresh = false;
        serving.shared.setActive(true);
        try serving.awaitTrees();

        // The registry sets the application's id before it answers.
        const embed = try bus.beginCall(registry_name, socket_path, socket_interface, "Embed", "(so)");
        try bus.out.beginStruct();
        try bus.out.writeString(bus.uniqueName());
        try bus.out.writeObjectPath(Application.root_path);
        try bus.send();
        const socket = try bus.waitReply(embed, BusMessages{ .serving = serving });
        if (socket.kind != .method_return or !std.mem.eql(u8, socket.signature, "(so)")) return error.BadReply;
        body = socket.decoder();
        try body.beginStruct();
        const desktop_name = try body.readString();
        const desktop_path = try body.readObjectPath();
        try serving.app.register(bus.uniqueName(), desktop_name, desktop_path);

        for ([_][]const u8{ "EventListenerRegistered", "EventListenerDeregistered" }) |member| {
            var rule_buffer: [128]u8 = undefined;
            const rule = std.mem.print(&rule_buffer, "type='signal',interface='" ++ registry_interface ++ "',member='{s}'", .{member}) catch unreachable;
            const added = try bus.beginCall(Connection.bus_name, Connection.bus_path, Connection.bus_interface, "AddMatch", "s");
            try bus.out.writeString(rule);
            try bus.send();
            if ((try bus.waitReply(added, BusMessages{ .serving = serving })).kind != .method_return) return error.BadReply;
        }
        serving.listeners.clear(gpa);
        const asked = try bus.beginCall(registry_name, registry_path, registry_interface, "GetRegisteredEvents", "");
        try bus.send();
        const registered = try bus.waitReply(asked, BusMessages{ .serving = serving });
        if (registered.kind == .method_return and std.mem.eql(u8, registered.signature, "a(ss)")) {
            body = registered.decoder();
            const array = try body.beginArray(.struct_begin);
            while (body.hasNext(array)) {
                try body.beginStruct();
                _ = try body.readString();
                try serving.listeners.add(gpa, try body.readString());
            }
            try body.endArray(array);
        } else {
            // A registry that cannot say hears every event.
            serving.listeners.is_unknown = true;
        }
        log.info("registered on the accessibility bus as {s}", .{bus.uniqueName()});
    }

    /// Waits, for `tree_wait` at most, until every open window has handed
    /// over a tree since a tool started listening, and applies what
    /// arrives.
    fn awaitTrees(serving: *Serving) !void {
        const io = serving.shared.io;
        const deadline = (Io.Timeout{ .duration = .{ .raw = tree_wait, .clock = .awake } }).toDeadline(io);
        while (!serving.hasTrees()) {
            var bytes: [8]u8 = undefined;
            var buffers: [1][]u8 = .{&bytes};
            var storage: [1]Io.Operation.Storage = undefined;
            var batch: Io.Batch = .init(&storage);
            batch.addAt(0, .{ .file_read_streaming = .{ .file = serving.shared.signal.file(), .data = &buffers } });
            batch.awaitConcurrent(io, deadline) catch |err| {
                batch.cancel(io);
                switch (err) {
                    error.Timeout => return,
                    else => |e| return e,
                }
            };
            batch.cancel(io);
            while (batch.next()) |completion| _ = try completion.result.file_read_streaming;
            try serving.applyUpdates();
        }
    }

    /// Whether a window is open, and every open window has handed over a
    /// tree since a tool started listening.
    fn hasTrees(serving: *Serving) bool {
        const shared = serving.shared;
        shared.lock.lockUncancelable(shared.io);
        defer shared.lock.unlock(shared.io);
        if (shared.windows.items.len == 0) return false;
        for (shared.windows.items) |window| {
            const frame = serving.app.frameOf(window.number) orelse return false;
            if (!frame.is_fresh) return false;
        }
        return true;
    }

    /// Leaves the accessibility bus, which tells the registry that the
    /// application is gone. The trees stay as the windows built them.
    fn disconnectBus(serving: *Serving) void {
        serving.shared.setActive(false);
        if (serving.bus) |*bus| bus.deinit();
        serving.bus = null;
        serving.listeners.clear(serving.shared.gpa);
    }

    /// Handles the messages that have been read from the buses, and returns
    /// whether there were any.
    fn handleRead(serving: *Serving) !bool {
        var has_handled = false;
        while (try serving.session.next()) |message| : (has_handled = true) try serving.onSession(&message);
        if (serving.bus) |*bus| {
            while (try bus.next()) |message| : (has_handled = true) try serving.onBus(bus, &message);
        }
        return has_handled;
    }

    /// Waits until a bus has a message or a window an update, and handles
    /// what arrived. The caller has handled what was read before.
    fn waitOnce(serving: *Serving) !void {
        const io = serving.shared.io;
        const session_index = 0;
        const bus_index = 1;
        const signal_index = 2;
        var storage: [3]Io.Operation.Storage = undefined;
        var batch: Io.Batch = .init(&storage);
        var session_buffers: [1][]u8 = .{try serving.session.readBuffer()};
        batch.addAt(session_index, .{ .net_read = .{ .socket_handle = serving.session.stream.socket.handle, .data = &session_buffers } });
        var bus_buffers: [1][]u8 = undefined;
        if (serving.bus) |*bus| {
            bus_buffers = .{try bus.readBuffer()};
            batch.addAt(bus_index, .{ .net_read = .{ .socket_handle = bus.stream.socket.handle, .data = &bus_buffers } });
        }
        var signal_bytes: [8]u8 = undefined;
        var signal_buffers: [1][]u8 = .{&signal_bytes};
        batch.addAt(signal_index, .{ .file_read_streaming = .{ .file = serving.shared.signal.file(), .data = &signal_buffers } });

        batch.awaitConcurrent(io, .none) catch |err| {
            batch.cancel(io);
            return err;
        };
        // No read stays in flight past this call, so a handler may read a
        // bus itself while it waits for a reply.
        batch.cancel(io);
        while (batch.next()) |completion| switch (completion.index) {
            session_index => {
                const count = (try completion.result.net_read).data_len;
                if (count == 0) return error.SessionBusClosed;
                serving.session.advance(count);
                _ = try serving.handleRead();
            },
            bus_index => {
                const bus = &serving.bus.?;
                const count = (try completion.result.net_read).data_len;
                if (count == 0) {
                    log.info("the accessibility bus closed", .{});
                    serving.disconnectBus();
                    serving.is_enabled = false;
                    continue;
                }
                bus.advance(count);
                _ = try serving.handleRead();
            },
            signal_index => {
                _ = try completion.result.file_read_streaming;
                try serving.applyUpdates();
            },
            else => unreachable,
        };
    }

    /// Applies the updates the windows handed over, and takes the frames of
    /// the windows that closed out of the application, and sends the
    /// signals of what they changed.
    fn applyUpdates(serving: *Serving) !void {
        const shared = serving.shared;
        const gpa = shared.gpa;
        serving.closed.clearRetainingCapacity();
        {
            shared.lock.lockUncancelable(shared.io);
            defer shared.lock.unlock(shared.io);
            std.mem.swap(Pending, &shared.pending, &serving.taken);
            // Copied, since the list keeps room for the windows that are
            // open.
            try serving.closed.appendSlice(gpa, shared.closed.items);
            shared.closed.clearRetainingCapacity();
        }
        defer serving.taken.clear();
        serving.taken.resolve();
        for (0..serving.taken.updates.items.len) |index| {
            const number = serving.taken.windowOf(index);
            // The last updates of a window that closed tell nobody anything.
            if (std.mem.findScalar(u32, serving.closed.items, number) != null) continue;
            const changes = serving.taken.get(index);
            const frame = serving.app.frameOf(number) orelse try serving.app.addFrame(number);
            serving.events.clearRetainingCapacity();
            if (serving.bus != null) try events.diff(gpa, &frame.tree, &changes, &serving.events);
            try frame.tree.apply(gpa, &changes);
            frame.is_fresh = true;
            if (serving.bus) |*bus| try events.send(bus, &serving.app, frame, &serving.listeners, serving.events.items);
        }
        for (serving.closed.items) |number| {
            const removed = serving.app.removeFrame(number) orelse continue;
            if (serving.bus) |*bus| try events.sendFrameRemoved(bus, &serving.app, &serving.listeners, number, removed);
        }
    }
};

/// What `Application.answer` hands an action a tool asked for: the queue of
/// the window it names, which that window takes requests from.
const Asker = struct {
    shared: *Shared,

    pub fn ask(asker: Asker, number: u32, request: accessibility.Request) bool {
        const shared = asker.shared;
        shared.lock.lockUncancelable(shared.io);
        defer shared.lock.unlock(shared.io);
        const window = shared.windowNumbered(number) orelse return false;
        const count = window.request_count.load(.monotonic);
        if (count == request_capacity) return false;
        window.requests[count] = request;
        window.request_count.store(count + 1, .release);
        window.notify();
        return true;
    }
};

/// The handler of the messages that arrive on the session bus while the
/// task waits there for a reply.
const SessionMessages = struct {
    serving: *Serving,

    pub const Error: type = Connection.WriteError;

    pub fn handle(handler: SessionMessages, connection: *Connection, message: *const Message) Error!void {
        _ = connection;
        try handler.serving.onSession(message);
    }
};

/// The handler of the messages that arrive on the accessibility bus while
/// the task waits there for a reply.
const BusMessages = struct {
    serving: *Serving,

    pub const Error: type = Connection.WriteError;

    pub fn handle(handler: BusMessages, connection: *Connection, message: *const Message) Error!void {
        try handler.serving.onBus(connection, message);
    }
};

const testing = std.testing;
const atspi_testing = @import("testing.zig");

test "a context whose session bus does not answer says that nobody listens, and stops" {
    var context: Context = try .initWith(testing.allocator, testing.io, .{ .session_bus_address = "unix:abstract=zui-nobody-listens-here", .name = "test" });
    defer context.deinit();
    const window = try context.open(null);
    defer window.close();
    try testing.expect(!context.shared.is_active.load(.acquire));
}

test "windows take numbers in turn, and a closed window's number waits for the task" {
    var context: Context = try .initWith(testing.allocator, testing.io, .{ .session_bus_address = "unix:abstract=zui-nobody-listens-here", .name = "test" });
    defer context.deinit();
    const first = try context.open(null);
    const second = try context.open(null);
    try testing.expectEqual(1, first.number);
    try testing.expectEqual(2, second.number);
    second.close();
    const third = try context.open(null);
    defer third.close();
    try testing.expectEqual(3, third.number);
    first.close();
    const shared = context.shared;
    shared.lock.lockUncancelable(shared.io);
    defer shared.lock.unlock(shared.io);
    // The task may have taken them already.
    for (shared.closed.items) |number| try testing.expect(number == 1 or number == 2);
    try testing.expectEqual(1, shared.windows.items.len);
}

test "an update no larger than one before it allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = failing.allocator();
    var pending: Pending = .{};
    defer pending.deinit(gpa);
    const changes: accessibility.Update = .{ .nodes = &.{
        .{ .id = accessibility.window_id, .role = .window, .origin = .{}, .children = &.{@fromBackingInt(2)} },
        .{ .id = @fromBackingInt(2), .role = .label, .name = "Clicked 9 times" },
    }, .focus = null };
    try pending.append(gpa, 1, &changes);
    pending.clear();
    const before = failing.allocated_bytes;
    try pending.append(gpa, 2, &changes);
    try testing.expectEqual(before, failing.allocated_bytes);
    pending.resolve();
    try testing.expectEqual(2, pending.windowOf(0));
    try testing.expectEqualStrings("Clicked 9 times", pending.get(0).nodes[1].name);
}

test "an update is copied whole, whatever the window does with its own afterwards" {
    var context: Context = try .initWith(testing.allocator, testing.io, .{ .session_bus_address = "unix:abstract=zui-nobody-listens-here", .name = "test" });
    defer context.deinit();
    const window = try context.open(null);
    defer window.close();
    var name: [16]u8 = "Clicked 0 times!".*;
    var children = [_]accessibility.Id{@fromBackingInt(2)};
    try window.update(&.{ .nodes = &.{
        .{ .id = accessibility.window_id, .role = .window, .origin = .{}, .children = &children },
        .{ .id = @fromBackingInt(2), .role = .label, .name = name[0..15] },
    }, .focus = null });
    name[0] = 'X';
    children[0] = @fromBackingInt(9);

    const shared = context.shared;
    shared.lock.lockUncancelable(shared.io);
    defer shared.lock.unlock(shared.io);
    // The task may have taken it already, in which case it applied a copy.
    if (shared.pending.updates.items.len == 0) return;
    shared.pending.resolve();
    const copied = shared.pending.get(0);
    try testing.expectEqual(window.number, shared.pending.windowOf(0));
    try testing.expectEqualStrings("Clicked 0 times", copied.nodes[1].name);
    try testing.expectEqual(@as(accessibility.Id, @fromBackingInt(2)), copied.nodes[0].children[0]);
}

/// A context whose session bus and accessibility bus the test plays, with
/// one window.
const Desk = struct {
    session_bus: atspi_testing.FakeBus,
    accessibility_bus: atspi_testing.FakeBus,
    context: Context,
    window: *Window,
    session: atspi_testing.Client,

    /// The numbers the task gives its first calls on the session bus.
    const get_all_serial = 3;
    const get_address_serial = 4;

    fn init() !Desk {
        const gpa = testing.allocator;
        const io = testing.io;
        var session_bus: atspi_testing.FakeBus = try .listen(io);
        errdefer session_bus.deinit(io);
        var accessibility_bus: atspi_testing.FakeBus = try .listen(io);
        errdefer accessibility_bus.deinit(io);
        var context: Context = try .initWith(gpa, io, .{ .session_bus_address = session_bus.address(), .name = "test" });
        errdefer context.deinit();
        const window = try context.open(null);
        errdefer window.close();
        var session = try session_bus.accept(gpa, io);
        errdefer session.deinit();
        try (try session.beginReply(1, "s")).writeString(":1.1");
        try session.hold();
        _ = try session.beginReply(2, "");
        try session.hold();
        return .{ .session_bus = session_bus, .accessibility_bus = accessibility_bus, .context = context, .window = window, .session = session };
    }

    fn deinit(desk: *Desk) void {
        desk.window.close();
        desk.context.deinit();
        desk.session.deinit();
        desk.accessibility_bus.deinit(testing.io);
        desk.session_bus.deinit(testing.io);
    }

    /// Holds the launcher's answer to `GetAll`, that a tool listens or not.
    fn holdStatus(desk: *Desk, is_enabled: bool) !void {
        try writeStatus(try desk.session.beginReply(get_all_serial, "a{sv}"), is_enabled);
        try desk.session.hold();
    }

    /// Holds the launcher's signal that a tool listens now, or no longer.
    fn holdChange(desk: *Desk, is_enabled: bool) !void {
        const out = &desk.session.connection.out;
        try desk.session.connection.beginSignal(launcher_path, "org.freedesktop.DBus.Properties", "PropertiesChanged", "sa{sv}as");
        try out.writeString(status_interface);
        try writeStatus(out, is_enabled);
        out.endArray(try out.beginArray(.string));
        try desk.session.hold();
    }

    fn writeStatus(out: *dbus.Encoder, is_enabled: bool) !void {
        const status = try out.beginArray(.dict_entry_begin);
        try out.beginStruct();
        try out.writeString("IsEnabled");
        try out.beginVariant("b");
        try out.writeBoolean(is_enabled);
        out.endArray(status);
    }

    /// Answers `GetAddress` once it has come, takes the task on the
    /// accessibility bus, and holds the bus's and the registry's answers to
    /// all that the task asks there while it registers.
    fn takeOnAccessibilityBus(desk: *Desk) !atspi_testing.Client {
        _ = try atspi_testing.receiveCall(&desk.session.connection, "GetAddress");
        try (try desk.session.beginReply(get_address_serial, "s")).writeString(desk.accessibility_bus.address());
        try desk.session.hold();
        try desk.session.sendHeld();
        var bus = try desk.accessibility_bus.accept(testing.allocator, testing.io);
        errdefer bus.deinit();
        // `Hello`, `Embed`, two of `AddMatch` and `GetRegisteredEvents`.
        try (try bus.beginReply(1, "s")).writeString(":1.7");
        try bus.hold();
        const desktop = try bus.beginReply(2, "(so)");
        try desktop.beginStruct();
        try desktop.writeString(":1.0");
        try desktop.writeObjectPath(Application.root_path);
        try bus.hold();
        for (3..5) |serial| {
            _ = try bus.beginReply(@intCast(serial), "");
            try bus.hold();
        }
        const listeners = try bus.beginReply(5, "a(ss)");
        listeners.endArray(try listeners.beginArray(.struct_begin));
        try bus.hold();
        return bus;
    }

    /// Hands over the window's tree once the task says that a tool listens,
    /// which it waits for before it registers.
    fn showWindow(desk: *Desk) !void {
        var waited: u32 = 0;
        while (!desk.window.isActive()) : (waited += 1) {
            if (waited == 5000) return error.TimedOut;
            try testing.io.sleep(.fromMilliseconds(1), .awake);
        }
        try desk.window.update(&.{ .nodes = &.{.{ .id = accessibility.window_id, .role = .window, .origin = .{} }}, .focus = null });
    }
};

test "a change of the status that is read with the reply before it is heard" {
    var desk: Desk = try .init();
    defer desk.deinit();
    try desk.holdStatus(false);
    try desk.holdChange(true);
    try desk.session.sendHeld();
    _ = try atspi_testing.receiveCall(&desk.session.connection, "GetAddress");
}

test "a tool's call that is read with the registry's last reply is answered" {
    var desk: Desk = try .init();
    defer desk.deinit();
    try desk.holdStatus(true);
    try desk.session.sendHeld();
    var bus = try desk.takeOnAccessibilityBus();
    defer bus.deinit();
    const ask = try bus.connection.begin(.{
        .kind = .method_call,
        .serial = undefined,
        .path = Application.root_path,
        .interface = "org.freedesktop.DBus.Peer",
        .member = "Ping",
    });
    try bus.hold();
    try bus.sendHeld();
    try desk.showWindow();
    try testing.expectEqual(.method_return, (try atspi_testing.receiveReply(&bus.connection, ask)).kind);
}

test "a tool that stops listening while the application registers has it leave the bus" {
    var desk: Desk = try .init();
    defer desk.deinit();
    try desk.holdStatus(true);
    try desk.session.sendHeld();
    try desk.holdChange(false);
    var bus = try desk.takeOnAccessibilityBus();
    defer bus.deinit();
    try bus.sendHeld();
    try desk.showWindow();
    _ = try atspi_testing.receiveCall(&bus.connection, "GetRegisteredEvents");
    try testing.expectError(error.EndOfStream, atspi_testing.receive(&bus.connection));
    try testing.expect(!desk.window.isActive());
}
