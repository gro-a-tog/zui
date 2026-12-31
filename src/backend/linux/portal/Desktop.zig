//! The desktop on Linux, as `zui.desktop.check` describes one: the XDG
//! desktop portal on the session bus, for settings, dialogs, links, idle
//! inhibition, the bus name, notifications and secrets. One task makes every
//! D-Bus call, so a frame never waits on the bus, and `init` waits on
//! nothing. An app that asks for nothing adds no call, rule or wake.

const Desktop = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const linux = std.os.linux;
const log = std.log.scoped(.portal);

const dbus = @import("dbus");
const Connection = dbus.Connection;
const Message = dbus.Message;
const zui = @import("zui");
const desktop = zui.desktop;
const input = zui.input;
const Preferences = zui.css.query.Preferences;

const application = @import("application.zig");
const notifications = @import("notifications.zig");
const requests = @import("requests.zig");
const secrets = @import("secrets.zig");
const settings = @import("settings.zig");

shared: *Shared,

/// What the desktop knows of the program, and how a test points it at a
/// bus of its own in place of what the environment names.
pub const Options = struct {
    /// The program's application id, which its desktop file is named after.
    /// With it the portal can call the program when a person clicks a
    /// notification, which brings the token that raises a window.
    app_id: ?[]const u8 = null,
    /// The address of the session bus. Null reads
    /// `DBUS_SESSION_BUS_ADDRESS` from the environment the process started
    /// with.
    session_bus_address: ?[]const u8 = null,
    /// How long another instance of the program has to take a launch, which
    /// is as long as libdbus waits for a reply.
    launch_limit: Io.Duration = .fromSeconds(25),
};

pub const InitError = Allocator.Error || Signal.InitError;

/// What the windows and the task share.
const Shared = struct {
    gpa: Allocator,
    io: Io,
    app_id: ?[]u8,
    session_bus_address: ?[]u8,
    launch_limit: Io.Duration,
    /// Guards every field below but `signal` and `task`, and the answers of
    /// each window.
    lock: Io.Mutex = .init,
    /// What the portal said, or null before it said anything.
    preferences: ?Preferences = null,
    /// The windows that are open, oldest first.
    windows: std.ArrayList(*Inner) = .empty,
    /// The number the next window takes.
    next_number: u32 = 1,
    /// The requests the windows asked that the task has not taken.
    outbox: std.ArrayList(Outgoing) = .empty,
    /// The numbers of the windows that closed since the task last looked.
    /// It keeps room for one more for each open window, so that a window
    /// closes without allocating.
    closed: std.ArrayList(u32) = .empty,
    /// Whether the task has stopped, so that a dialog asked now fails at
    /// once.
    is_gone: bool = false,
    /// Readable while `outbox` or `closed` holds what the task has not
    /// seen.
    signal: Signal,
    task: ?Io.Future(Io.Cancelable!void) = null,
    /// The wake of the app's loop, once the app attached.
    app_wake: ?*input.Wake = null,
    /// The events the app has not taken, oldest first.
    events: std.ArrayList(desktop.Event) = .empty,
    /// How many events `events` holds, read without the lock.
    event_count: std.atomic.Value(u32) = .init(0),

    /// Keeps `event` for the app and wakes its loop. The caller holds the
    /// lock.
    fn tellLocked(shared: *Shared, event: desktop.Event) void {
        var owned = event;
        shared.events.append(shared.gpa, owned) catch {
            log.warn("an event of the desktop is lost: out of memory", .{});
            return owned.deinit(shared.gpa);
        };
        _ = shared.event_count.fetchAdd(1, .release);
        if (shared.app_wake) |wake| wake.post(shared.io, desktop.wake_token);
    }

    fn tell(shared: *Shared, event: desktop.Event) void {
        shared.lock.lockUncancelable(shared.io);
        defer shared.lock.unlock(shared.io);
        shared.tellLocked(event);
    }

    /// Answers `asked`, a request of the app, as failed for the reason
    /// `err`. The caller holds the lock.
    fn failAppLocked(shared: *Shared, asked: *const desktop.Asked, err: desktop.ServiceError) void {
        var buffer: [Io.Dir.max_path_bytes]u8 = undefined;
        const working_directory = buffer[0 .. std.process.currentPath(shared.io, &buffer) catch 0];
        const event = desktop.fail(shared.gpa, asked, working_directory, err) catch {
            log.warn("an event of the desktop is lost: out of memory", .{});
            return;
        };
        if (event) |failed| shared.tellLocked(failed);
    }

    fn failApp(shared: *Shared, asked: *const desktop.Asked, err: desktop.ServiceError) void {
        shared.lock.lockUncancelable(shared.io);
        defer shared.lock.unlock(shared.io);
        shared.failAppLocked(asked, err);
    }

    /// The open window numbered `number`. The caller holds the lock.
    fn windowNumbered(shared: *const Shared, number: u32) ?*Inner {
        for (shared.windows.items) |inner| {
            if (inner.number == number) return inner;
        }
        return null;
    }

    /// Hands `answered` to the window numbered `number`, and frees it when
    /// that window has closed. The caller holds the lock.
    fn deliverLocked(shared: *Shared, number: u32, answered: desktop.Answered) void {
        var owned = answered;
        const inner = shared.windowNumbered(number) orelse return owned.deinit(shared.gpa);
        inner.answers.append(shared.gpa, owned) catch {
            log.warn("an answer of the desktop is lost: out of memory", .{});
            return owned.deinit(shared.gpa);
        };
        _ = inner.answer_count.fetchAdd(1, .release);
        inner.notify();
    }

    fn deliver(shared: *Shared, number: u32, answered: desktop.Answered) void {
        shared.lock.lockUncancelable(shared.io);
        defer shared.lock.unlock(shared.io);
        shared.deliverLocked(number, answered);
    }

    /// Says what the portal says now, and tells each window.
    fn publish(shared: *Shared, preferences: Preferences) void {
        shared.lock.lockUncancelable(shared.io);
        defer shared.lock.unlock(shared.io);
        shared.preferences = preferences;
        for (shared.windows.items) |inner| {
            inner.is_fresh.store(true, .release);
            inner.notify();
        }
    }

    /// Notes that the task stopped, and fails every dialog it had not
    /// taken.
    fn markGone(shared: *Shared) void {
        shared.lock.lockUncancelable(shared.io);
        defer shared.lock.unlock(shared.io);
        shared.is_gone = true;
        for (shared.outbox.items) |*outgoing| {
            if (outgoing.window == app_number) {
                shared.failAppLocked(&outgoing.asked, error.NoSessionBus);
            } else if (outgoing.asked.request == .file) {
                shared.deliverLocked(outgoing.window, .init(&outgoing.asked, .failed));
            }
            outgoing.deinit();
        }
        shared.outbox.clearRetainingCapacity();
    }
};

/// The number that names the app in an `Outgoing`, where a window's
/// number names a window. The windows count from 1.
const app_number = 0;

/// A request on its way from a window to the task, with an arena that holds
/// its strings.
const Outgoing = struct {
    window: u32,
    asked: desktop.Asked,
    parent: []const u8,
    arena: std.heap.ArenaAllocator,
    /// The copy of a secret's bytes among the request's strings.
    secret: []u8,
    /// Whether the task keeps a copy of this value past the pass that
    /// took it, to wait for a prompt, so that the pass frees nothing.
    is_kept: bool = false,

    /// Copies `asked` for the task.
    fn init(gpa: Allocator, window: u32, asked: *const desktop.Asked, parent: []const u8) Allocator.Error!Outgoing {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        errdefer arena.deinit();
        const parent_copy = try arena.allocator().dupe(u8, parent);
        var copy = asked.*;
        copy.activation_token = try arena.allocator().dupe(u8, asked.activation_token);
        var secret: []u8 = undefined;
        // The secret's bytes are the last thing it copies, so no failure
        // leaves them behind.
        copy.request = try asked.request.clone(arena.allocator(), &secret);
        return .{ .window = window, .asked = copy, .parent = parent_copy, .arena = arena, .secret = secret };
    }

    /// Frees the request, a secret's bytes wiped first.
    fn deinit(outgoing: *Outgoing) void {
        std.crypto.secureZero(u8, outgoing.secret);
        outgoing.arena.deinit();
        outgoing.* = undefined;
    }
};

/// What the desktop keeps of one window from `open` to `close`, at one
/// address that the task reaches under the lock.
const Inner = struct {
    shared: *Shared,
    /// The number that names the window to the task.
    number: u32,
    wake: *input.Wake,
    /// Whether the portal said preferences that the window has not taken.
    is_fresh: std.atomic.Value(bool) = .init(false),
    /// How many answers `answers` holds, read without the lock.
    answer_count: std.atomic.Value(u32) = .init(0),
    /// The answers the window has not taken, oldest first, under the lock.
    answers: std.ArrayList(desktop.Answered) = .empty,

    fn notify(inner: *Inner) void {
        inner.wake.post(inner.shared.io, desktop.wake_token);
    }
};

/// One window, as the app keeps it.
pub const Window = struct {
    inner: *Inner,

    /// Stops keeping the window. The task closes the dialogs it asked for
    /// that are still open, and ends its inhibition.
    pub fn close(window: *Window) void {
        const inner = window.inner;
        const shared = inner.shared;
        {
            shared.lock.lockUncancelable(shared.io);
            defer shared.lock.unlock(shared.io);
            const index = std.mem.findScalar(*Inner, shared.windows.items, inner).?;
            _ = shared.windows.orderedRemove(index);
            shared.closed.appendAssumeCapacity(inner.number);
        }
        shared.signal.set();
        for (inner.answers.items) |*answered| answered.deinit(shared.gpa);
        inner.answers.deinit(shared.gpa);
        shared.gpa.destroy(inner);
        window.* = undefined;
    }

    /// The preferences the portal said since the last call, or null.
    pub fn takePreferences(window: *Window) ?Preferences {
        const inner = window.inner;
        if (!inner.is_fresh.swap(false, .acq_rel)) return null;
        const shared = inner.shared;
        shared.lock.lockUncancelable(shared.io);
        defer shared.lock.unlock(shared.io);
        return shared.preferences;
    }

    /// Copies `asked` for the task, which shows its dialog above the window
    /// `parent` identifies, or opens its link. Once the task has stopped, a
    /// dialog fails at once.
    pub fn ask(window: *Window, asked: *const desktop.Asked, parent: []const u8) Allocator.Error!void {
        const inner = window.inner;
        const shared = inner.shared;
        var outgoing: Outgoing = try .init(shared.gpa, inner.number, asked, parent);
        {
            shared.lock.lockUncancelable(shared.io);
            defer shared.lock.unlock(shared.io);
            if (!shared.is_gone) {
                errdefer outgoing.deinit();
                try shared.outbox.append(shared.gpa, outgoing);
            } else {
                if (asked.request == .file) shared.deliverLocked(inner.number, .init(asked, .failed));
                outgoing.deinit();
                return;
            }
        }
        shared.signal.set();
    }

    /// The oldest answer the window has not taken, or null.
    pub fn takeAnswer(window: *Window) ?desktop.Answered {
        const inner = window.inner;
        if (inner.answer_count.load(.acquire) == 0) return null;
        const shared = inner.shared;
        shared.lock.lockUncancelable(shared.io);
        defer shared.lock.unlock(shared.io);
        _ = inner.answer_count.fetchSub(1, .release);
        return inner.answers.orderedRemove(0);
    }
};

/// Starts the task that speaks to the portal for every window of the app
/// `app_id`, on the session bus that the environment names. It waits for
/// nothing.
pub fn init(gpa: Allocator, io: Io, app_id: ?[]const u8) InitError!Desktop {
    return initWith(gpa, io, .{ .app_id = app_id });
}

/// Starts the task with what `options` names in place of the environment.
pub fn initWith(gpa: Allocator, io: Io, options: Options) InitError!Desktop {
    const shared = try gpa.create(Shared);
    errdefer gpa.destroy(shared);
    const app_id = if (options.app_id) |text| try gpa.dupe(u8, text) else null;
    errdefer if (app_id) |text| gpa.free(text);
    const address = if (options.session_bus_address) |text| try gpa.dupe(u8, text) else null;
    errdefer if (address) |text| gpa.free(text);
    shared.* = .{ .gpa = gpa, .io = io, .app_id = app_id, .session_bus_address = address, .launch_limit = options.launch_limit, .signal = try .init() };
    shared.task = io.concurrent(run, .{shared}) catch |err| switch (err) {
        error.ConcurrencyUnavailable => task: {
            log.info("the desktop's settings and dialogs are not reached: this io runs nothing concurrently", .{});
            shared.is_gone = true;
            break :task null;
        },
    };
    return .{ .shared = shared };
}

/// Stops the task, which leaves the bus. Every window is closed by now.
pub fn deinit(the_desktop: *Desktop) void {
    const shared = the_desktop.shared;
    const gpa = shared.gpa;
    std.safety.assert(shared.windows.items.len == 0);
    if (shared.task) |*task| task.cancel(shared.io) catch {};
    for (shared.outbox.items) |*outgoing| outgoing.deinit();
    shared.outbox.deinit(gpa);
    for (shared.events.items) |*event| event.deinit(gpa);
    shared.events.deinit(gpa);
    shared.windows.deinit(gpa);
    shared.closed.deinit(gpa);
    shared.signal.deinit();
    if (shared.session_bus_address) |text| gpa.free(text);
    if (shared.app_id) |text| gpa.free(text);
    gpa.destroy(shared);
    the_desktop.* = undefined;
}

/// Starts keeping a window whose loop `wake` wakes. A window that opens
/// after the portal said its preferences takes them at once.
pub fn open(the_desktop: *Desktop, wake: *input.Wake) Allocator.Error!Window {
    const shared = the_desktop.shared;
    const gpa = shared.gpa;
    const inner = try gpa.create(Inner);
    errdefer gpa.destroy(inner);
    shared.lock.lockUncancelable(shared.io);
    defer shared.lock.unlock(shared.io);
    try shared.windows.ensureUnusedCapacity(gpa, 1);
    try shared.closed.ensureUnusedCapacity(gpa, shared.windows.items.len + 1);
    inner.* = .{ .shared = shared, .number = shared.next_number, .wake = wake, .is_fresh = .init(shared.preferences != null) };
    shared.next_number += 1;
    shared.windows.appendAssumeCapacity(inner);
    return .{ .inner = inner };
}

/// Gives the desktop the wake of the app's loop, which it posts to when it
/// has an event for the app.
pub fn attach(the_desktop: *Desktop, wake: *input.Wake) void {
    const shared = the_desktop.shared;
    shared.lock.lockUncancelable(shared.io);
    defer shared.lock.unlock(shared.io);
    shared.app_wake = wake;
}

/// Copies `asked`, a request of the app, for the task. Once the task has
/// stopped, the request fails at once, in an event that says no session
/// bus answers.
pub fn request(the_desktop: *Desktop, asked: *const desktop.Asked) Allocator.Error!void {
    const shared = the_desktop.shared;
    var outgoing: Outgoing = try .init(shared.gpa, app_number, asked, "");
    {
        shared.lock.lockUncancelable(shared.io);
        defer shared.lock.unlock(shared.io);
        if (!shared.is_gone) {
            errdefer outgoing.deinit();
            try shared.outbox.append(shared.gpa, outgoing);
        } else {
            shared.failAppLocked(asked, error.NoSessionBus);
            outgoing.deinit();
            return;
        }
    }
    shared.signal.set();
}

/// The oldest event the app has not taken, or null.
pub fn takeEvent(the_desktop: *Desktop) ?desktop.Event {
    const shared = the_desktop.shared;
    if (shared.event_count.load(.acquire) == 0) return null;
    shared.lock.lockUncancelable(shared.io);
    defer shared.lock.unlock(shared.io);
    _ = shared.event_count.fetchSub(1, .release);
    return shared.events.orderedRemove(0);
}

/// A Linux eventfd that a window makes readable to wake the task, which a
/// batch waits on beside the session bus's socket.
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
    defer shared.markGone();
    serve(shared) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => log.warn("the desktop portal can no longer be reached: {t}", .{err}),
    };
}

fn serve(shared: *Shared) !void {
    const gpa = shared.gpa;
    var environment: Environment = try .read(gpa, shared);
    defer environment.deinit(gpa);
    const address = environment.session_bus_address orelse {
        log.debug("no session bus is named, so the desktop's settings and dialogs are not reached", .{});
        return;
    };
    // A machine with no session bus is no fault of the program's. The
    // bus passes file descriptors, as a notification's picture goes to a
    // portal of version 2.
    const session = Connection.connectOptions(gpa, shared.io, address, .{ .is_passing_fds = true }) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => {
            log.debug("cannot reach the session bus, so the desktop's settings and dialogs are not reached: {t}", .{err});
            return;
        },
    };
    var serving: Serving = .{
        .shared = shared,
        .session = session,
        .activation_token = environment.activation_token,
        .secrets = .{ .gpa = gpa, .io = shared.io },
    };
    defer serving.deinit();
    try serving.session.hello();
    try serving.start();
    while (true) {
        try serving.waitOnce();
        // A round trip returns with its reply and leaves in the buffer
        // what the bus sent behind it, which no read of the socket would
        // find again, so the task handles that before it waits. A prompt
        // that ended goes on with its request, by round trips of its own.
        while (true) {
            while (try serving.session.next()) |message| try serving.onMessage(&message);
            if (!try serving.resumePrompted()) break;
        }
    }
}

/// What the environment says to the desktop.
const Environment = struct {
    session_bus_address: ?[]const u8 = null,
    /// The token of xdg-activation that whatever started the program gave
    /// it, or empty.
    activation_token: []const u8 = "",
    /// The environment as the process started with it, which the address
    /// points into.
    bytes: ?[]u8 = null,

    fn read(gpa: Allocator, shared: *const Shared) !Environment {
        const file = Io.Dir.openFileAbsolute(shared.io, "/proc/self/environ", .{}) catch |err| {
            log.info("cannot read the environment: {t}", .{err});
            return .{ .session_bus_address = shared.session_bus_address };
        };
        defer file.close(shared.io);
        var reader = file.readerStreaming(shared.io, &.{});
        const bytes = try reader.interface.allocRemaining(gpa, .limited(1 << 20));
        var environment: Environment = .{ .bytes = bytes };
        var entries = std.mem.splitScalar(u8, bytes, 0);
        while (entries.next()) |entry| {
            const key = "DBUS_SESSION_BUS_ADDRESS=";
            if (std.mem.startsWith(u8, entry, key)) environment.session_bus_address = entry[key.len..];
            const token_key = "XDG_ACTIVATION_TOKEN=";
            if (std.mem.startsWith(u8, entry, token_key)) environment.activation_token = entry[token_key.len..];
        }
        if (shared.session_bus_address) |address| environment.session_bus_address = address;
        return environment;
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
    /// The serial of `Register`, until its reply arrives.
    register_serial: ?u32 = null,
    /// The serial of `ReadAll`, until its reply arrives.
    read_serial: ?u32 = null,
    /// What the portal said so far.
    preferences: Preferences = .{},
    /// The calls made for the windows whose requests have not ended.
    pending: std.ArrayList(Pending) = .empty,
    /// The requests taken from the windows, which keep their capacity.
    taken: std.ArrayList(Outgoing) = .empty,
    /// The numbers of the windows that closed, as the task took them.
    closed: std.ArrayList(u32) = .empty,
    /// The number of the next request's handle token.
    next_token: u32 = 1,
    /// The token the program was started with, which goes with the launch
    /// it claims its name for.
    activation_token: []const u8,
    /// The program's name on the bus, allocated, while the program owns it.
    application_id: ?[]u8 = null,
    /// The launch that another instance of the program has not answered.
    launching: ?Launching = null,
    /// The notifications whose calls the portal has not answered.
    notified: std.ArrayList(Notified) = .empty,
    /// The portal's version of `org.freedesktop.portal.Notification`, once
    /// read, which says the form a picture goes in.
    notification_version: ?u32 = null,
    /// Whether the bus routes `ActionInvoked` and a prompt's `Completed`
    /// to this connection, which the first notification and the first
    /// prompt ask for.
    is_hearing_actions: bool = false,
    is_hearing_prompts: bool = false,
    /// The session with the secret service, which the first request about
    /// a secret opens.
    secrets: secrets.Client,
    /// The requests about a secret that wait for a person to answer the
    /// service's prompt.
    prompted: std.ArrayList(Prompted) = .empty,
    /// The inhibitions that keep the session from going idle, one for each
    /// window that holds the screen awake.
    inhibits: std.ArrayList(Inhibit) = .empty,

    const Launching = struct {
        serial: u32,
        /// What activates the program when no answer comes.
        own: desktop.Activation,
        deadline: Io.Clock.Timestamp,
    };

    /// An inhibition of a window, which holds until `Close` on its path.
    const Inhibit = struct {
        window: u32,
        /// The serial of its call, until its reply arrives.
        serial: ?u32,
        /// The path of its request, allocated.
        path: []u8,
    };

    /// A notification on its way to the portal.
    const Notified = struct {
        serial: u32,
        /// Its id, allocated.
        id: []u8,
        /// The request, kept while a picture goes with it, so that it can
        /// go again with the theme icon when the portal refuses the
        /// picture.
        outgoing: ?Outgoing = null,
    };

    /// A request about a secret that waits for a prompt.
    const Prompted = struct {
        outgoing: Outgoing,
        /// The prompt's path, allocated.
        path: []u8,
        after: secrets.Outcome.After,
        /// How the prompt ended, once `Completed` said so.
        end: ?End = null,
        /// How many times the request ran so far.
        runs: u8,

        const End = enum { completed, dismissed };
    };

    /// How many times a request about a secret runs before the task gives
    /// it up: once, and once more after each of two unlocks.
    const max_runs = 3;

    /// What `onMessage` may fail with, which is also what a handler of
    /// `waitReply` may.
    const MessageError = Connection.WriteError || dbus.Decoder.Error;

    /// Hands the messages that arrive while the task waits for a reply to
    /// `onMessage`, which makes no call that waits.
    const Forward = struct {
        serving: *Serving,

        pub const Error = MessageError;

        pub fn handle(forward: Forward, _: *Connection, message: *const Message) Error!void {
            return forward.serving.onMessage(message);
        }
    };

    /// The connection, as `secrets.Client.run` asks for it.
    pub fn connection(serving: *Serving) *Connection {
        return &serving.session;
    }

    /// Sends the call that was begun and waits for its reply, which
    /// points into the connection's buffer until the next call.
    pub fn roundTrip(serving: *Serving, serial: u32) (Connection.ReadError || MessageError)!Message {
        try serving.session.send();
        return serving.session.waitReply(serial, Forward{ .serving = serving });
    }

    /// A call the portal has not ended.
    const Pending = struct {
        window: u32,
        view: zui.Tape.Key,
        id: zui.Tape.Id,
        /// Whether the call shows a dialog, whose end is an answer. A
        /// link's call ends with its reply.
        is_dialog: bool,
        serial: u32,
        /// The path its `Response` comes from, allocated.
        path: []u8,

        fn asked(pending: *const Pending) desktop.Asked {
            return .{ .view = pending.view, .id = pending.id, .request = .{ .link = "" } };
        }
    };

    fn deinit(serving: *Serving) void {
        const shared = serving.shared;
        const gpa = shared.gpa;
        // A dialog the portal never ended fails.
        for (serving.pending.items) |*pending| {
            if (pending.is_dialog) shared.deliver(pending.window, .init(&pending.asked(), .failed));
            gpa.free(pending.path);
        }
        serving.pending.deinit(gpa);
        for (serving.taken.items) |*outgoing| outgoing.deinit();
        serving.taken.deinit(gpa);
        serving.closed.deinit(gpa);
        // A request that waited for a prompt has no answer left to come.
        for (serving.prompted.items) |*prompted| {
            shared.tell(.{ .secret = .{ .id = prompted.outgoing.asked.id, .result = .{ .failed = error.NoSessionBus } } });
            gpa.free(prompted.path);
            prompted.outgoing.deinit();
        }
        serving.prompted.deinit(gpa);
        for (serving.notified.items) |*notified| {
            gpa.free(notified.id);
            if (notified.outgoing) |*kept| kept.deinit();
        }
        serving.notified.deinit(gpa);
        // The portal ends what the connection inhibited when it closes.
        for (serving.inhibits.items) |held| gpa.free(held.path);
        serving.inhibits.deinit(gpa);
        serving.endLaunch(error.NoSessionBus);
        if (serving.application_id) |id| gpa.free(id);
        serving.secrets.deinit();
        serving.session.deinit();
    }

    /// Asks the bus for the signals the task follows, then tells the portal
    /// which program this is and asks for its settings, whose replies
    /// `onReply` reads.
    fn start(serving: *Serving) !void {
        const session = &serving.session;
        try session.addMatch(settings.changed_rule);
        try session.addMatch(settings.interface_changed_rule);
        var rule_buffer: [requests.max_path_len + 128]u8 = undefined;
        try session.addMatch(requests.responseRule(&rule_buffer, session.uniqueName()));
        // Before every other call to the portal, which takes a program for
        // one with no id from its first call on. It answers the calls of a
        // connection in order, so none waits for this one.
        if (serving.shared.app_id) |id| {
            if (application.isId(id)) {
                const register_serial = try requests.writeRegister(session, id);
                try session.send();
                serving.register_serial = register_serial;
            }
        }
        const serial = try session.beginCall(requests.portal_name, requests.portal_path, settings.interface, "ReadAll", "as");
        const namespaces = try session.out.beginArray(.string);
        for (settings.namespaces) |name| try session.out.writeString(name);
        session.out.endArray(namespaces);
        try session.send();
        serving.read_serial = serial;
    }

    /// Waits until the bus has a message or a window a request, and handles
    /// what arrived.
    fn waitOnce(serving: *Serving) !void {
        const io = serving.shared.io;
        const session_index = 0;
        const signal_index = 1;
        var storage: [2]Io.Operation.Storage = undefined;
        var batch: Io.Batch = .init(&storage);
        var session_buffers: [1][]u8 = .{try serving.session.readBuffer()};
        batch.addAt(session_index, .{ .net_read = .{ .socket_handle = serving.session.stream.socket.handle, .data = &session_buffers } });
        var signal_bytes: [8]u8 = undefined;
        var signal_buffers: [1][]u8 = .{&signal_bytes};
        batch.addAt(signal_index, .{ .file_read_streaming = .{ .file = serving.shared.signal.file(), .data = &signal_buffers } });

        const limit: Io.Timeout = if (serving.launching) |launching| .{ .deadline = launching.deadline } else .none;
        batch.awaitConcurrent(io, limit) catch |err| {
            if (err != error.Timeout) {
                batch.cancel(io);
                return err;
            }
            log.info("the program's other instance took no launch in time", .{});
            serving.endLaunch(error.Timeout);
        };
        // No read stays in flight past this call.
        batch.cancel(io);
        while (batch.next()) |completion| switch (completion.index) {
            session_index => {
                const count = (try completion.result.net_read).data_len;
                if (count == 0) return error.SessionBusClosed;
                serving.session.advance(count);
                while (try serving.session.next()) |message| try serving.onMessage(&message);
            },
            signal_index => {
                _ = try completion.result.file_read_streaming;
                try serving.takeRequests();
            },
            else => unreachable,
        };
    }

    fn onMessage(serving: *Serving, message: *const Message) MessageError!void {
        switch (message.kind) {
            .method_call => {
                const id = serving.application_id orelse return Connection.Refuse.handle(.{}, &serving.session, message);
                var path_buffer: [application.max_path_len]u8 = undefined;
                if (!std.mem.eql(u8, application.pathOf(&path_buffer, id), message.path.?)) return Connection.Refuse.handle(.{}, &serving.session, message);
                try serving.onLaunch(message);
            },
            .method_return, .@"error" => try serving.onReply(message),
            .signal => {
                if (message.isSignal(settings.interface, "SettingChanged") and std.mem.eql(u8, message.signature, "ssv")) {
                    var preferences = serving.preferences;
                    var body = message.decoder();
                    const is_read = settings.readChanged(&body, &preferences) catch |err| {
                        log.info("the portal changed a setting the task cannot read: {t}", .{err});
                        return;
                    };
                    if (is_read) serving.publish(preferences);
                } else if (message.isSignal(requests.request_interface, "Response") and std.mem.eql(u8, message.signature, "ua{sv}")) {
                    try serving.onResponse(message);
                } else if (message.isSignal(notifications.interface, "ActionInvoked") and std.mem.eql(u8, message.signature, "ssav")) {
                    const acted = notifications.readAction(serving.shared.gpa, message) catch |err| switch (err) {
                        error.OutOfMemory => return error.OutOfMemory,
                        error.EndOfMessage, error.InvalidValue => {
                            log.info("the portal's word of a notification cannot be read: {t}", .{err});
                            return;
                        },
                    };
                    serving.shared.tell(.{ .notification = acted });
                } else if (message.isSignal(secrets.prompt_interface, "Completed") and std.mem.eql(u8, message.signature, "bv")) {
                    const is_dismissed = secrets.readCompleted(message) catch return;
                    // The request goes on after this message, since going
                    // on makes calls that wait.
                    for (serving.prompted.items) |*prompted| {
                        if (prompted.end == null and std.mem.eql(u8, prompted.path, message.path.?)) {
                            prompted.end = if (is_dismissed) .dismissed else .completed;
                        }
                    }
                }
            },
            _ => {},
        }
    }

    /// Says `preferences` to the windows, when they differ from what the
    /// portal said before.
    fn publish(serving: *Serving, preferences: Preferences) void {
        if (serving.shared.preferences != null and std.meta.eql(serving.preferences, preferences)) return;
        serving.preferences = preferences;
        serving.shared.publish(preferences);
    }

    /// Answers a call to the program's `org.freedesktop.Application`: a
    /// launch becomes an event of the app before the caller hears that it
    /// was taken.
    fn onLaunch(serving: *Serving, call: *const Message) MessageError!void {
        const session = &serving.session;
        const is_activate = call.isCall(application.interface, "Activate") and std.mem.eql(u8, call.signature, "a{sv}");
        const is_open = call.isCall(application.interface, "Open") and std.mem.eql(u8, call.signature, "asa{sv}");
        if (is_activate or is_open) {
            const activation = application.readLaunch(serving.shared.gpa, call) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.EndOfMessage, error.InvalidValue => return session.sendError(call, "org.freedesktop.DBus.Error.InvalidArgs", "the launch cannot be read"),
            };
            serving.shared.tell(.{ .activate = activation });
        } else if (!call.isCall(application.interface, "ActivateAction")) {
            // zui has no desktop actions, so `ActivateAction` does nothing.
            return Connection.Refuse.handle(.{}, session, call);
        }
        if (call.flags.no_reply_expected) return;
        try session.beginReply(call, "");
        try session.send();
    }

    fn onReply(serving: *Serving, message: *const Message) MessageError!void {
        const serial = message.reply_serial.?;
        if (try serving.onInhibited(message)) return;
        if (serving.launching) |launching| if (launching.serial == serial) {
            if (requests.errorOf(message) == null) return serving.endLaunch(null);
            log.info("the program's other instance took no launch: {s}", .{message.error_name orelse ""});
            return serving.endLaunch(error.Refused);
        };
        for (serving.notified.items, 0..) |notified, i| {
            if (notified.serial != serial) continue;
            var ended = serving.notified.orderedRemove(i);
            defer if (ended.outgoing) |*kept| kept.deinit();
            const err = requests.errorOf(message) orelse return serving.shared.gpa.free(ended.id);
            if (ended.outgoing) |*kept| if (err == error.Refused) {
                // A portal that refuses the picture shows the theme icon,
                // or none.
                log.info("the portal refused the picture of notification '{s}': {s}", .{ ended.id, message.error_name orelse "" });
                const again = try notifications.writeAdd(&serving.session, &kept.asked.request.notify, .{
                    .version = serving.notification_version orelse 1,
                });
                try serving.session.send();
                serving.notified.appendAssumeCapacity(.{ .serial = again, .id = ended.id });
                return;
            };
            serving.shared.tell(.{ .notification_failed = .{ .id = ended.id, .err = err } });
            return;
        }
        if (serial == serving.register_serial) {
            serving.register_serial = null;
            // An older portal has no such call, and does the rest.
            if (message.kind == .@"error") log.info("the portal does not know the program as {s}, so a click on a notification raises no window: {s}", .{ serving.shared.app_id.?, message.error_name.? });
            return;
        }
        if (serial == serving.read_serial) {
            serving.read_serial = null;
            if (message.kind == .@"error") {
                // A desktop with no portal keeps zui's defaults.
                log.debug("the desktop's settings are not reached: {s}", .{message.error_name.?});
                return;
            }
            if (!std.mem.eql(u8, message.signature, "a{sa{sv}}")) return;
            var preferences = serving.preferences;
            var body = message.decoder();
            settings.readAll(&body, &preferences) catch |err| {
                log.info("the portal's settings cannot be read: {t}", .{err});
                return;
            };
            serving.publish(preferences);
            return;
        }
        const index = for (serving.pending.items, 0..) |pending, i| {
            if (pending.serial == serial) break i;
        } else return;
        const pending = &serving.pending.items[index];
        if (message.kind == .@"error" or !pending.is_dialog) {
            if (message.kind == .@"error") log.info("the portal refused a request: {s}", .{message.error_name.?});
            serving.end(index, .failed);
            return;
        }
        if (!std.mem.eql(u8, message.signature, "o")) return;
        var body = message.decoder();
        const handle = try body.readObjectPath();
        if (std.mem.eql(u8, handle, pending.path)) return;
        // A portal older than 0.9 answers from a path of its own.
        const gpa = serving.shared.gpa;
        const path = try gpa.dupe(u8, handle);
        gpa.free(pending.path);
        pending.path = path;
        var rule_buffer: [requests.max_path_len + 128]u8 = undefined;
        _ = try serving.session.beginCall(Connection.bus_name, Connection.bus_path, Connection.bus_interface, "AddMatch", "s");
        try serving.session.out.writeString(requests.pathRule(&rule_buffer, path));
        try serving.session.send();
    }

    fn onResponse(serving: *Serving, message: *const Message) MessageError!void {
        const index = for (serving.pending.items, 0..) |pending, i| {
            if (std.mem.eql(u8, pending.path, message.path.?)) break i;
        } else return;
        var body = message.decoder();
        const answer = requests.readResponse(serving.shared.gpa, &body) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.EndOfMessage, error.InvalidValue => answer: {
                log.info("the portal's answer cannot be read: {t}", .{err});
                break :answer .failed;
            },
        };
        serving.end(index, answer);
    }

    /// Takes the reply to a call of `Inhibit`, and returns whether `message`
    /// was one. A portal that refused keeps nothing awake for the window,
    /// and a portal older than 0.9 names the path of its request.
    fn onInhibited(serving: *Serving, message: *const Message) MessageError!bool {
        const gpa = serving.shared.gpa;
        const index = for (serving.inhibits.items, 0..) |held, i| {
            if (held.serial == message.reply_serial.?) break i;
        } else return false;
        const held = &serving.inhibits.items[index];
        held.serial = null;
        if (message.kind == .@"error") {
            log.info("the portal keeps nothing awake: {s}", .{message.error_name.?});
            gpa.free(held.path);
            _ = serving.inhibits.orderedRemove(index);
            return true;
        }
        if (!std.mem.eql(u8, message.signature, "o")) return true;
        var body = message.decoder();
        const handle = try body.readObjectPath();
        if (std.mem.eql(u8, handle, held.path)) return true;
        const path = try gpa.dupe(u8, handle);
        gpa.free(held.path);
        held.path = path;
        return true;
    }

    /// Keeps the session from going idle for window `window`, which
    /// `parent` identifies, with `is_awake`, or lets it go idle again. A
    /// window holds one inhibition at most.
    fn holdAwake(serving: *Serving, window: u32, parent: []const u8, is_awake: bool) !void {
        const gpa = serving.shared.gpa;
        const session = &serving.session;
        const held = for (serving.inhibits.items, 0..) |held, i| {
            if (held.window == window) break i;
        } else null;
        if (!is_awake) {
            const index = held orelse return;
            const gone = serving.inhibits.orderedRemove(index);
            defer gpa.free(gone.path);
            try requests.writeClose(session, gone.path);
            try session.send();
            return;
        }
        if (held != null) return;
        var token_buffer: [requests.max_token_len]u8 = undefined;
        const token = requests.tokenOf(&token_buffer, serving.next_token);
        serving.next_token +%= 1;
        var path_buffer: [requests.max_path_len]u8 = undefined;
        const path = try gpa.dupe(u8, requests.requestPath(&path_buffer, session.uniqueName(), token));
        errdefer gpa.free(path);
        try serving.inhibits.ensureUnusedCapacity(gpa, 1);
        const serial = try requests.writeInhibit(session, parent, token);
        try session.send();
        serving.inhibits.appendAssumeCapacity(.{ .window = window, .serial = serial, .path = path });
    }

    /// Ends the call at `index` with `answer`, which a dialog hands to its
    /// window.
    fn end(serving: *Serving, index: usize, answer: desktop.Answer) void {
        const pending = serving.pending.orderedRemove(index);
        if (pending.is_dialog) {
            serving.shared.deliver(pending.window, .init(&pending.asked(), answer));
        } else {
            var unused: desktop.Answered = .init(&pending.asked(), answer);
            unused.deinit(serving.shared.gpa);
        }
        serving.shared.gpa.free(pending.path);
    }

    /// Takes the windows' requests and makes their calls, and closes the
    /// dialogs of the windows that closed.
    fn takeRequests(serving: *Serving) !void {
        const shared = serving.shared;
        const gpa = shared.gpa;
        serving.closed.clearRetainingCapacity();
        {
            shared.lock.lockUncancelable(shared.io);
            defer shared.lock.unlock(shared.io);
            std.mem.swap(std.ArrayList(Outgoing), &shared.outbox, &serving.taken);
            // Copied, since the list keeps room for the windows that are
            // open.
            try serving.closed.appendSlice(gpa, shared.closed.items);
            shared.closed.clearRetainingCapacity();
        }
        defer {
            for (serving.taken.items) |*outgoing| {
                if (!outgoing.is_kept) outgoing.deinit();
            }
            serving.taken.clearRetainingCapacity();
        }
        const session = &serving.session;
        for (serving.taken.items, 0..) |*outgoing, index| {
            if (outgoing.window == app_number) {
                outgoing.is_kept = serving.serveApp(outgoing) catch |err| {
                    // The bus is gone, and with it the answer to this
                    // request and to each one after it.
                    for (serving.taken.items[index..]) |*unserved| {
                        if (unserved.window == app_number) shared.failApp(&unserved.asked, error.NoSessionBus);
                    }
                    return err;
                };
                continue;
            }
            if (std.mem.findScalar(u32, serving.closed.items, outgoing.window) != null) continue;
            if (outgoing.asked.request == .awake) {
                try serving.holdAwake(outgoing.window, outgoing.parent, outgoing.asked.request.awake);
                continue;
            }
            var token_buffer: [requests.max_token_len]u8 = undefined;
            const token = requests.tokenOf(&token_buffer, serving.next_token);
            serving.next_token +%= 1;
            var path_buffer: [requests.max_path_len]u8 = undefined;
            const path = try gpa.dupe(u8, requests.requestPath(&path_buffer, session.uniqueName(), token));
            errdefer gpa.free(path);
            try serving.pending.ensureUnusedCapacity(gpa, 1);
            const serial = try requests.writeCall(session, &outgoing.asked, outgoing.parent, token);
            try session.send();
            serving.pending.appendAssumeCapacity(.{
                .window = outgoing.window,
                .view = outgoing.asked.view,
                .id = outgoing.asked.id,
                .is_dialog = outgoing.asked.request == .file,
                .serial = serial,
                .path = path,
            });
        }
        // A window that closed leaves no dialog of its own behind.
        var index: usize = 0;
        while (index < serving.pending.items.len) {
            const pending = serving.pending.items[index];
            if (std.mem.findScalar(u32, serving.closed.items, pending.window) == null) {
                index += 1;
                continue;
            }
            if (pending.is_dialog) {
                try requests.writeClose(session, pending.path);
                try session.send();
            }
            serving.end(index, .failed);
        }
        // Nor a hold of the screen.
        for (serving.closed.items) |window| try serving.holdAwake(window, "", false);
    }

    /// Does what `outgoing`, a request of the app, asks. Returns whether
    /// the task keeps `outgoing`, as it does for a request about a secret
    /// that waits for a prompt.
    fn serveApp(serving: *Serving, outgoing: *Outgoing) !bool {
        switch (outgoing.asked.request) {
            .file, .link, .quit, .awake => unreachable,
            .claim => |*launch| try serving.claim(launch),
            .release => try serving.release(),
            .notify => return serving.notify(outgoing),
            .withdraw => |id| {
                try notifications.writeRemove(&serving.session, id);
                try serving.session.send();
            },
            .store, .lookup, .delete => return serving.serveSecret(outgoing, 0),
        }
        return false;
    }

    /// Asks the bus for the program's name. As its first owner the task
    /// answers `org.freedesktop.Application` from now on and activates the
    /// program with its own arguments. When another instance owns the
    /// name, the task hands it the arguments and says so.
    fn claim(serving: *Serving, launch: *const desktop.Launch) !void {
        serving.endLaunch(error.Refused);
        const shared = serving.shared;
        const gpa = shared.gpa;
        const session = &serving.session;
        var directory_buffer: [Io.Dir.max_path_bytes]u8 = undefined;
        const working_directory = directory_buffer[0 .. std.process.currentPath(shared.io, &directory_buffer) catch 0];
        var own: desktop.Activation = try .init(gpa, launch.arguments, working_directory, serving.activation_token, null);
        errdefer gpa.free(own.buffer);
        if (!application.isId(launch.id)) {
            log.info("'{s}' is no application id, so the program runs alone", .{launch.id});
            own.err = error.Refused;
            return shared.tell(.{ .activate = own });
        }

        const serial = try session.beginCall(Connection.bus_name, Connection.bus_path, Connection.bus_interface, "RequestName", "su");
        try session.out.writeString(launch.id);
        try session.out.writeInt(u32, application.do_not_queue);
        const reply = try serving.roundTrip(serial);
        const owner: application.Owner = owner: {
            if (reply.kind != .method_return or !std.mem.eql(u8, reply.signature, "u")) break :owner .in_queue;
            var body = reply.decoder();
            break :owner @fromBackingInt(body.readInt(u32) catch break :owner .in_queue);
        };
        switch (owner) {
            .primary, .already => {
                if (serving.application_id == null) serving.application_id = try gpa.dupe(u8, launch.id);
                shared.tell(.{ .activate = own });
            },
            .exists => {
                const call = try application.writeLaunch(session, launch.id, own.uris.bytes, own.token);
                try session.send();
                serving.launching = .{ .serial = call, .own = own, .deadline = .fromNow(shared.io, .{ .raw = shared.launch_limit, .clock = .awake }) };
            },
            .in_queue, _ => {
                own.err = error.Refused;
                shared.tell(.{ .activate = own });
            },
        }
    }

    /// Ends the launch that waits for the other instance, if one does: handed
    /// over for null, and otherwise the program runs alone for the reason
    /// `err`.
    fn endLaunch(serving: *Serving, err: ?desktop.ServiceError) void {
        var launching = serving.launching orelse return;
        serving.launching = null;
        if (err != null) {
            launching.own.err = err;
            return serving.shared.tell(.{ .activate = launching.own });
        }
        serving.shared.gpa.free(launching.own.buffer);
        serving.shared.tell(.handed_over);
    }

    /// Gives the program's name back to the bus.
    fn release(serving: *Serving) !void {
        const id = serving.application_id orelse return;
        serving.application_id = null;
        defer serving.shared.gpa.free(id);
        const session = &serving.session;
        _ = try session.beginCall(Connection.bus_name, Connection.bus_path, Connection.bus_interface, "ReleaseName", "s");
        try session.out.writeString(id);
        try session.send();
    }

    /// Asks the bus to route to this connection what `rule` matches, and
    /// waits until it has taken the rule.
    fn listen(serving: *Serving, rule: []const u8) !void {
        const session = &serving.session;
        const serial = try session.beginCall(Connection.bus_name, Connection.bus_path, Connection.bus_interface, "AddMatch", "s");
        try session.out.writeString(rule);
        _ = try serving.roundTrip(serial);
    }

    /// Sends the call that shows the notification in `outgoing`, with its
    /// picture in the form the portal's version takes. Its reply says
    /// whether a portal took it, which `onReply` reads. Returns whether
    /// the task keeps `outgoing`, as it does while a picture goes with it.
    fn notify(serving: *Serving, outgoing: *Outgoing) !bool {
        const shared = serving.shared;
        const gpa = shared.gpa;
        const session = &serving.session;
        const notification = &outgoing.asked.request.notify;
        if (!serving.is_hearing_actions) {
            try serving.listen(notifications.action_rule);
            serving.is_hearing_actions = true;
        }
        const has_extras = notification.picture != null or notification.category != null or notification.display.isSet();
        if (has_extras and serving.notification_version == null) {
            const reply = try serving.roundTrip(try notifications.writeGetVersion(session));
            serving.notification_version = notifications.readVersion(&reply);
        }
        const version = serving.notification_version orelse 1;

        // Made here, off the frame, and as small as a notification shows.
        const png: ?[]u8 = if (notification.picture) |held| held.encode(gpa) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Unsupported, error.InvalidData => png: {
                log.info("the picture of notification '{s}' cannot be read, so it shows the theme icon: {t}", .{ notification.id, err });
                break :png null;
            },
        } else null;
        defer if (png) |bytes| gpa.free(bytes);
        const file: ?linux.fd_t = if (png != null and version >= notifications.first_version_with_fds and session.is_passing_fds)
            notifications.sealedFile(shared.io, png.?) catch |err| file: {
                log.info("no sealed file holds the picture of notification '{s}', so it goes as bytes: {t}", .{ notification.id, err });
                break :file null;
            }
        else
            null;
        defer if (file) |fd| {
            _ = linux.close(fd);
        };
        const picture: ?notifications.Form.Picture = if (file) |fd| .{ .fd = fd } else if (png) |bytes| .{ .bytes = bytes } else null;

        try serving.notified.ensureUnusedCapacity(gpa, 1);
        const id = try gpa.dupe(u8, notification.id);
        errdefer gpa.free(id);
        const serial = try notifications.writeAdd(session, notification, .{ .version = version, .picture = picture });
        if (file) |fd| try session.sendFds(&.{fd}) else try session.send();
        // The task keeps the request while the portal may still refuse
        // the picture.
        serving.notified.appendAssumeCapacity(.{ .serial = serial, .id = id, .outgoing = if (picture != null) outgoing.* else null });
        return picture != null;
    }

    /// Runs the request about a secret in `outgoing`, which ran `ran`
    /// times before, until the service answers it or shows a prompt.
    /// Returns whether the request waits for a prompt, and the task keeps
    /// a copy of `outgoing` for it.
    fn serveSecret(serving: *Serving, outgoing: *Outgoing, ran: u8) !bool {
        const shared = serving.shared;
        const gpa = shared.gpa;
        const id = outgoing.asked.id;
        var runs = ran;
        while (true) {
            runs += 1;
            switch (try serving.secrets.run(serving, &outgoing.asked.request)) {
                .done => |result| {
                    shared.tell(.{ .secret = .{ .id = id, .result = result } });
                    return false;
                },
                .again => if (runs < max_runs) continue,
                .prompt => |prompt| if (runs < max_runs) {
                    {
                        errdefer gpa.free(prompt.path);
                        if (!serving.is_hearing_prompts) {
                            try serving.listen(secrets.completed_rule);
                            serving.is_hearing_prompts = true;
                        }
                        // Kept before the prompt shows, since its end may
                        // arrive before the reply to showing it.
                        try serving.prompted.append(gpa, .{ .outgoing = outgoing.*, .path = prompt.path, .after = prompt.after, .runs = runs });
                    }
                    const shown = serving.secrets.showPrompt(serving, prompt.path) catch |err| {
                        _ = serving.prompted.pop();
                        gpa.free(prompt.path);
                        return err;
                    };
                    const err = shown orelse return true;
                    _ = serving.prompted.pop();
                    gpa.free(prompt.path);
                    shared.tell(.{ .secret = .{ .id = id, .result = .{ .failed = err } } });
                    return false;
                } else gpa.free(prompt.path),
            }
            // The service unlocked and asked again, over and over.
            shared.tell(.{ .secret = .{ .id = id, .result = .{ .failed = error.Refused } } });
            return false;
        }
    }

    /// Goes on with each request whose prompt has ended: a prompt the
    /// person dismissed fails it, one that stored or deleted the secret
    /// answers it, and one that unlocked a keyring runs it again. Returns
    /// whether a prompt had ended.
    fn resumePrompted(serving: *Serving) !bool {
        const shared = serving.shared;
        var has_resumed = false;
        var index: usize = 0;
        while (index < serving.prompted.items.len) {
            const ended = serving.prompted.items[index].end orelse {
                index += 1;
                continue;
            };
            has_resumed = true;
            var prompted = serving.prompted.orderedRemove(index);
            shared.gpa.free(prompted.path);
            var is_kept = false;
            defer if (!is_kept) prompted.outgoing.deinit();
            const id = prompted.outgoing.asked.id;
            switch (ended) {
                .dismissed => shared.tell(.{ .secret = .{ .id = id, .result = .{ .failed = error.Dismissed } } }),
                .completed => switch (prompted.after) {
                    .stored => shared.tell(.{ .secret = .{ .id = id, .result = .stored } }),
                    .deleted => shared.tell(.{ .secret = .{ .id = id, .result = .deleted } }),
                    .retry => is_kept = serving.serveSecret(&prompted.outgoing, prompted.runs) catch |err| {
                        shared.failApp(&prompted.outgoing.asked, error.NoSessionBus);
                        return err;
                    },
                },
            }
        }
        return has_resumed;
    }
};

const testing = std.testing;

test "a desktop whose session bus does not answer says no preferences, fails a dialog and takes a link" {
    var the_desktop: Desktop = try .initWith(testing.allocator, testing.io, .{ .session_bus_address = "unix:abstract=zui-nobody-listens-here" });
    defer the_desktop.deinit();
    const Counted = struct {
        wake: input.Wake = .init(notify),
        posts: std.atomic.Value(u32) = .init(0),

        fn notify(wake: *input.Wake, _: Io) void {
            const counted: *@This() = @fieldParentPtr("wake", wake);
            _ = counted.posts.fetchAdd(1, .monotonic);
        }
    };
    var counted: Counted = .{};
    var window = try the_desktop.open(&counted.wake);
    defer window.close();
    try window.ask(&.{ .view = @fromBackingInt(5), .id = .named("open"), .request = .{ .file = .{ .title = "Open" } } }, "");
    try window.ask(&.{ .view = @fromBackingInt(5), .id = .none, .request = .{ .link = "https://ziglang.org/" } }, "");
    var waited: u32 = 0;
    while (window.inner.answer_count.load(.acquire) == 0) : (waited += 1) {
        if (waited == 1000) return error.TimedOut;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
    var answered = window.takeAnswer().?;
    defer answered.deinit(testing.allocator);
    try testing.expectEqual(.failed, std.meta.activeTag(answered.answer));
    try testing.expectEqual(zui.Tape.Id.named("open"), answered.id);
    try testing.expectEqual(null, window.takeAnswer());
    try testing.expectEqual(null, window.takePreferences());
    try testing.expect(counted.posts.load(.monotonic) >= 1);
}
