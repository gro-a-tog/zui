//! The pipes that carry a selection's data between this client and another,
//! in both directions. No read or write may block the loop, since the other
//! client may be this one: `Connection.wait` polls each pipe with the
//! display, and a pipe that is ready is read or written as far as it goes
//! now. A paste reaches its window as one event once the writer closes it.

const Transfers = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const linux = std.os.linux;
const posix = std.posix;
const log = std.log.scoped(.wayland);

const zui = @import("zui");
const input = zui.input;

gpa: Allocator,
io: Io,
pipes: std.ArrayList(Pipe) = .empty,

/// One pipe in flight.
pub const Pipe = struct {
    file: Io.File,
    direction: Direction,
    /// What arrived so far, or what is to be sent.
    bytes: std.ArrayList(u8) = .empty,
    /// How much of `bytes` has gone out.
    sent: usize = 0,

    pub const Direction = union(enum) {
        /// What a window receives. The window is null once it has closed.
        receive: struct { window: ?input.WindowId, purpose: Purpose },
        send,
    };
};

/// What a window receives through a pipe.
pub const Purpose = union(enum) {
    /// The text of a selection.
    paste: input.Selection,
    /// What a selection holds that is not text: a picture or files.
    content: Content,
    /// The data of a drag that dropped on the window.
    drop,

    pub const Content = struct {
        selection: input.Selection,
        content: zui.desktop.Content,
    };
};

/// What a finished pipe brought for a window.
pub const Arrival = struct {
    window: input.WindowId,
    purpose: Purpose,
    /// Null when the pipe failed. The bytes are good for the length of the
    /// call that hands them over.
    text: ?[]const u8,
};

/// The most a paste may bring. A writer that sends more is cut off, and its
/// paste brings nothing.
pub const max_paste = 64 << 20;

/// The most pipes in flight. A paste or a copy past it is refused, because
/// a client that never closes its pipes must not take every descriptor.
pub const max_pipes = 32;

pub fn init(gpa: Allocator, io: Io) Transfers {
    return .{ .gpa = gpa, .io = io };
}

pub fn deinit(transfers: *Transfers) void {
    for (transfers.pipes.items) |*pipe| {
        pipe.file.close(transfers.io);
        pipe.bytes.deinit(transfers.gpa);
    }
    transfers.pipes.deinit(transfers.gpa);
    transfers.* = undefined;
}

pub const OpenError = Allocator.Error || error{
    /// `max_pipes` are in flight.
    TooManyPipes,
    ProcessFdQuotaExceeded,
    SystemFdQuotaExceeded,
} || posix.UnexpectedError;

/// Makes a pipe that brings `window` what `purpose` says, and returns the
/// end that the other client writes, which the caller hands to the
/// compositor and then closes.
pub fn receive(transfers: *Transfers, window: input.WindowId, purpose: Purpose) OpenError!Io.File {
    if (transfers.pipes.items.len == max_pipes) return error.TooManyPipes;
    try transfers.pipes.ensureUnusedCapacity(transfers.gpa, 1);
    const ends = try makePipe();
    errdefer for (ends) |end| end.close(transfers.io);
    try setNonblocking(ends[0]);
    transfers.pipes.appendAssumeCapacity(.{
        .file = ends[0],
        .direction = .{ .receive = .{ .window = window, .purpose = purpose } },
    });
    return ends[1];
}

/// Takes `file`, the end of a pipe that another client reads, and writes
/// `text` to it, then closes it.
pub fn send(transfers: *Transfers, file: Io.File, text: []const u8) OpenError!void {
    errdefer file.close(transfers.io);
    if (transfers.pipes.items.len == max_pipes) return error.TooManyPipes;
    try transfers.pipes.ensureUnusedCapacity(transfers.gpa, 1);
    var pipe: Pipe = .{ .file = file, .direction = .send };
    try pipe.bytes.appendSlice(transfers.gpa, text);
    errdefer pipe.bytes.deinit(transfers.gpa);
    // The other client made the pipe and may have left it blocking.
    try setNonblocking(file);
    transfers.pipes.appendAssumeCapacity(pipe);
}

/// Forgets that the pastes on their way to `window` are for it, because it
/// is closing. Their pipes are still read to the end, and the text dropped.
pub fn forget(transfers: *Transfers, window: input.WindowId) void {
    for (transfers.pipes.items) |*pipe| switch (pipe.direction) {
        .receive => |*paste| if (paste.window == window) {
            paste.window = null;
        },
        .send => {},
    };
}

/// Appends a poll entry for each pipe, in the order of `pipes`.
pub fn appendPollFds(transfers: *const Transfers, fds: *std.ArrayList(posix.pollfd)) void {
    for (transfers.pipes.items) |pipe| fds.appendAssumeCapacity(.{
        .fd = pipe.file.handle,
        .events = switch (pipe.direction) {
            .receive => posix.POLL.IN,
            .send => posix.POLL.OUT,
        },
        .revents = 0,
    });
}

/// Reads and writes each pipe that `fds` says is ready, as far as it goes
/// without blocking, and closes the pipes that are done. `fds` are the
/// entries that `appendPollFds` made, after a poll. Calls `arrived` with
/// `context` for each paste that finished for a window that is still open.
pub fn service(
    transfers: *Transfers,
    fds: []const posix.pollfd,
    context: anytype,
    comptime arrived: fn (@TypeOf(context), Arrival) void,
) void {
    std.safety.assert(fds.len == transfers.pipes.items.len);
    // Backwards, so that a swap removal moves a pipe that is done with.
    var i = fds.len;
    while (i > 0) {
        i -= 1;
        if (fds[i].revents == 0) continue;
        const pipe = &transfers.pipes.items[i];
        const keep = switch (pipe.direction) {
            .receive => |paste| keep: {
                const finished = transfers.read(pipe) catch |err| {
                    log.warn("a paste failed ({t}), so it brings nothing", .{err});
                    if (paste.window) |window| arrived(context, .{ .window = window, .purpose = paste.purpose, .text = null });
                    break :keep false;
                };
                if (!finished) break :keep true;
                if (paste.window) |window| arrived(context, .{ .window = window, .purpose = paste.purpose, .text = pipe.bytes.items });
                break :keep false;
            },
            .send => keep: {
                const finished = transfers.write(pipe) catch |err| {
                    // A reader that went away wanted no more.
                    if (err != error.BrokenPipe) log.warn("a copy failed on its way out ({t})", .{err});
                    break :keep false;
                };
                break :keep !finished;
            },
        };
        if (!keep) transfers.close(i);
    }
}

/// Reads what the pipe holds now. Returns whether the writer closed it.
fn read(transfers: *Transfers, pipe: *Pipe) !bool {
    while (true) {
        try pipe.bytes.ensureUnusedCapacity(transfers.gpa, 16 * 1024);
        if (pipe.bytes.items.len > max_paste) return error.PasteTooLong;
        const count = pipe.file.readStreaming(transfers.io, &.{pipe.bytes.unusedCapacitySlice()}) catch |err| switch (err) {
            error.EndOfStream => return true,
            error.WouldBlock => return false,
            else => |e| return e,
        };
        pipe.bytes.items.len += count;
    }
}

/// Writes what the pipe takes now. Returns whether everything went out.
fn write(transfers: *Transfers, pipe: *Pipe) !bool {
    // A write to a pipe whose reader went away raises SIGPIPE, which ends the
    // process. Ignored during the write, as Qt's Wayland clipboard does, it
    // gives `error.BrokenPipe` instead.
    const ignore: posix.Sigaction = .{ .handler = .{ .handler = posix.SIG.IGN }, .mask = posix.sigemptyset(), .flags = 0 };
    var previous: posix.Sigaction = undefined;
    posix.sigaction(.PIPE, &ignore, &previous);
    defer posix.sigaction(.PIPE, &previous, null);
    while (pipe.sent < pipe.bytes.items.len) {
        pipe.sent += pipe.file.writeStreaming(transfers.io, &.{}, &.{pipe.bytes.items[pipe.sent..]}, 1) catch |err| switch (err) {
            error.WouldBlock => return false,
            else => |e| return e,
        };
    }
    return true;
}

fn close(transfers: *Transfers, index: usize) void {
    var pipe = transfers.pipes.swapRemove(index);
    pipe.file.close(transfers.io);
    pipe.bytes.deinit(transfers.gpa);
}

/// A new pipe: the end that reads, then the end that writes. Neither end
/// passes to a child process.
fn makePipe() OpenError![2]Io.File {
    var fds: [2]posix.fd_t = undefined;
    return switch (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true }))) {
        .SUCCESS => .{ fileOf(fds[0]), fileOf(fds[1]) },
        .MFILE => error.ProcessFdQuotaExceeded,
        .NFILE => error.SystemFdQuotaExceeded,
        else => |err| posix.unexpectedErrno(err),
    };
}

fn fileOf(fd: posix.fd_t) Io.File {
    return .{ .handle = fd, .flags = .{ .nonblocking = true } };
}

fn setNonblocking(file: Io.File) posix.UnexpectedError!void {
    const flags = linux.fcntl(file.handle, linux.F.GETFL, 0);
    if (linux.errno(flags) != .SUCCESS) return posix.unexpectedErrno(linux.errno(flags));
    const nonblocking: usize = @backingInt(linux.O{ .NONBLOCK = true });
    const rc = linux.fcntl(file.handle, linux.F.SETFL, flags | nonblocking);
    if (linux.errno(rc) != .SUCCESS) return posix.unexpectedErrno(linux.errno(rc));
}
