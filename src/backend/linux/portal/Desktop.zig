//! zui's desktop on Linux: the XDG desktop portal on the session bus,
//! spoken over zui's own D-Bus client, as `zui.desktop.check` describes a
//! desktop. It reads `org.freedesktop.appearance` and GNOME's text scale
//! from `org.freedesktop.portal.Settings` with `ReadAll` and follows
//! `SettingChanged`, shows a dialog with `FileChooser.OpenFile` or
//! `SaveFile`, opens a link with `OpenURI.OpenURI`, and hears how a dialog
//! ended in `Request.Response`. `settings.zig` and `requests.zig` say what
//! each carries.
//!
//! One task does every D-Bus call, so a frame never waits on the bus, as
//! the screen reader's context in `../atspi/Context.zig` does, and it is
//! made the same way: started with `io.concurrent` and stopped with
//! `cancel`, as std/Progress.zig runs its updates, waiting on the session
//! bus and on the windows' requests at once with an `std.Io.Batch`, as
//! `std.Io.File.MultiReader` (std/Io/File/MultiReader.zig) waits on several
//! files. `init` waits on nothing, so an app starts as fast with no portal
//! as with one, and a window shows zui's defaults until the portal says
//! otherwise. With no session bus, or none that answers, the task stops,
//! every dialog fails at once, and a link goes nowhere.
//!
//! The windows and the task share the preferences, the requests on their
//! way to the task, the windows that closed, and each window's answers,
//! under one `std.Io.Mutex`. A window learns of new preferences or answers
//! from two atomics, so a turn of an app's loop that finds neither takes no
//! lock. The task wakes a window's loop by posting `zui.desktop.wake_token`
//! to its wake queue.
//!
//! The environment says where the session bus is, in
//! `DBUS_SESSION_BUS_ADDRESS`, which the task reads from
//! `/proc/self/environ`, since a program reads no environment through
//! `std.Io`.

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

const requests = @import("requests.zig");
const settings = @import("settings.zig");

shared: *Shared,

/// How a test points the desktop at a bus of its own, in place of what the
/// environment names.
pub const Options = struct {
    /// The address of the session bus. Null reads
    /// `DBUS_SESSION_BUS_ADDRESS` from the environment the process started
    /// with.
    session_bus_address: ?[]const u8 = null,
};

pub const InitError = Allocator.Error || Signal.InitError;

/// What the windows and the task share.
const Shared = struct {
    gpa: Allocator,
    io: Io,
    session_bus_address: ?[]u8,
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
            if (outgoing.asked.request == .file) shared.deliverLocked(outgoing.window, .init(&outgoing.asked, .failed));
            outgoing.arena.deinit();
        }
        shared.outbox.clearRetainingCapacity();
    }
};

/// A request on its way from a window to the task, with an arena that holds
/// its strings.
const Outgoing = struct {
    window: u32,
    asked: desktop.Asked,
    parent: []const u8,
    arena: std.heap.ArenaAllocator,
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
    /// that are still open.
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
        var arena: std.heap.ArenaAllocator = .init(shared.gpa);
        errdefer arena.deinit();
        var copy = asked.*;
        copy.request = try asked.request.clone(arena.allocator());
        const outgoing: Outgoing = .{ .window = inner.number, .asked = copy, .parent = try arena.allocator().dupe(u8, parent), .arena = arena };
        {
            shared.lock.lockUncancelable(shared.io);
            defer shared.lock.unlock(shared.io);
            if (!shared.is_gone) {
                try shared.outbox.append(shared.gpa, outgoing);
            } else {
                if (asked.request == .file) shared.deliverLocked(inner.number, .init(asked, .failed));
                arena.deinit();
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

/// Starts the task that speaks to the portal for every window of an app, on
/// the session bus that the environment names. It waits for nothing.
pub fn init(gpa: Allocator, io: Io) InitError!Desktop {
    return initWith(gpa, io, .{});
}

/// Starts the task with what `options` names in place of the environment.
pub fn initWith(gpa: Allocator, io: Io, options: Options) InitError!Desktop {
    const shared = try gpa.create(Shared);
    errdefer gpa.destroy(shared);
    const address = if (options.session_bus_address) |text| try gpa.dupe(u8, text) else null;
    errdefer if (address) |text| gpa.free(text);
    shared.* = .{ .gpa = gpa, .io = io, .session_bus_address = address, .signal = try .init() };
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
    std.debug.assert(shared.windows.items.len == 0);
    if (shared.task) |*task| task.cancel(shared.io) catch {};
    for (shared.outbox.items) |*outgoing| outgoing.arena.deinit();
    shared.outbox.deinit(gpa);
    shared.windows.deinit(gpa);
    shared.closed.deinit(gpa);
    shared.signal.deinit();
    if (shared.session_bus_address) |text| gpa.free(text);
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

/// A descriptor that a window makes readable to wake the task, which a
/// batch waits on beside the session bus's socket: a Linux eventfd, as the
/// screen reader's context has one.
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
    // A machine with no session bus is no fault of the program's.
    const session = Connection.connect(gpa, shared.io, address) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => {
            log.debug("cannot reach the session bus, so the desktop's settings and dialogs are not reached: {t}", .{err});
            return;
        },
    };
    var serving: Serving = .{ .shared = shared, .session = session };
    defer serving.deinit();
    try serving.session.hello();
    try serving.start();
    while (true) try serving.waitOnce();
}

/// What the environment says to the desktop.
const Environment = struct {
    session_bus_address: ?[]const u8 = null,
    /// The environment as the process started with it, which the address
    /// points into.
    bytes: ?[]u8 = null,

    fn read(gpa: Allocator, shared: *const Shared) !Environment {
        if (shared.session_bus_address) |address| return .{ .session_bus_address = address };
        const file = Io.Dir.openFileAbsolute(shared.io, "/proc/self/environ", .{}) catch |err| {
            log.info("cannot read the environment: {t}", .{err});
            return .{};
        };
        defer file.close(shared.io);
        var reader = file.readerStreaming(shared.io, &.{});
        const bytes = try reader.interface.allocRemaining(gpa, .limited(1 << 20));
        var environment: Environment = .{ .bytes = bytes };
        var entries = std.mem.splitScalar(u8, bytes, 0);
        while (entries.next()) |entry| {
            const key = "DBUS_SESSION_BUS_ADDRESS=";
            if (std.mem.startsWith(u8, entry, key)) environment.session_bus_address = entry[key.len..];
        }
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
        for (serving.taken.items) |*outgoing| outgoing.arena.deinit();
        serving.taken.deinit(gpa);
        serving.closed.deinit(gpa);
        serving.session.deinit();
    }

    /// Asks the bus for the signals the task follows, then asks the portal
    /// for its settings, whose reply `onReply` reads.
    fn start(serving: *Serving) !void {
        const session = &serving.session;
        try session.addMatch(settings.changed_rule);
        try session.addMatch(settings.interface_changed_rule);
        var rule_buffer: [requests.max_path_len + 128]u8 = undefined;
        try session.addMatch(requests.responseRule(&rule_buffer, session.uniqueName()));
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

        batch.awaitConcurrent(io, .none) catch |err| {
            batch.cancel(io);
            return err;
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

    fn onMessage(serving: *Serving, message: *const Message) !void {
        switch (message.kind) {
            .method_call => try Connection.Refuse.handle(.{}, &serving.session, message),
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

    fn onReply(serving: *Serving, message: *const Message) !void {
        const serial = message.reply_serial.?;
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

    fn onResponse(serving: *Serving, message: *const Message) !void {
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
            for (serving.taken.items) |*outgoing| outgoing.arena.deinit();
            serving.taken.clearRetainingCapacity();
        }
        const session = &serving.session;
        for (serving.taken.items) |*outgoing| {
            if (std.mem.findScalar(u32, serving.closed.items, outgoing.window) != null) continue;
            var token_buffer: [requests.max_token_len]u8 = undefined;
            const token = requests.tokenOf(&token_buffer, serving.next_token);
            serving.next_token +%= 1;
            var path_buffer: [requests.max_path_len]u8 = undefined;
            const path = try gpa.dupe(u8, requests.requestPath(&path_buffer, session.uniqueName(), token));
            errdefer gpa.free(path);
            try serving.pending.ensureUnusedCapacity(gpa, 1);
            const serial = try requests.writeCall(session, &outgoing.asked.request, outgoing.parent, token);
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
                _ = try session.begin(.{
                    .kind = .method_call,
                    .flags = .{ .no_reply_expected = true },
                    .serial = undefined,
                    .destination = requests.portal_name,
                    .path = pending.path,
                    .interface = requests.request_interface,
                    .member = "Close",
                });
                try session.send();
            }
            serving.end(index, .failed);
        }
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
    // The task stops on its own, and fails what it had not taken.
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
