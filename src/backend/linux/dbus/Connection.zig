//! A connection to a message bus over a Unix socket: the socket, the
//! authentication, the serials of what it sends, and the messages it reads.
//! The D-Bus Specification 0.43: "Unix Domain Sockets" for the socket,
//! "Authentication Protocol" for the start, "Message Types" for how a reply
//! names the call it answers, and "Message Bus Specification" for `Hello`,
//! which a bus asks of every connection before anything else.
//!
//! It reads and writes through `std.Io.net.Stream` (std/Io/net.zig). The
//! bytes it reads collect in a buffer that `next` cuts into messages, so a
//! caller that waits on several sockets at once, with an `std.Io.Batch` as
//! `std.Io.File.MultiReader` (std/Io/File/MultiReader.zig) does, can read
//! into `readBuffer` itself and hand the count to `advance`. A message
//! points into that buffer until the next read.
//!
//! A connection that asks for it passes file descriptors, as the
//! specification's "Message Format" and its `UNIX_FDS` header field say:
//! `sendFds` sends them beside a message's first byte in a control message
//! of `SCM_RIGHTS`, through `std.Io.net.Stream.Writer.control`, and `fill`
//! takes those that arrive with `std.Io.net.Stream.readWithControl` and
//! hands each message the ones its header counts.
//!
//! One thread uses a connection at a time. Its shape, a struct with
//! `connect` and `deinit` that the caller owns, follows the connections of
//! `std.http.Client` (std/http/Client.zig), and so does `connectOptions`,
//! as `connectTcpOptions` there.

const Connection = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const linux = std.os.linux;
const posix = std.posix;

const Address = @import("Address.zig");
const auth = @import("auth.zig");
const Encoder = @import("Encoder.zig");
const Message = @import("Message.zig");

gpa: Allocator,
io: Io,
stream: Io.net.Stream,
/// The server's UUID, from its answer to the authentication.
guid: auth.Guid,
/// The name the bus gave this connection in its answer to `Hello`, such
/// as `:1.42`.
unique_name_buffer: [255]u8 = undefined,
unique_name_len: u8 = 0,
/// The serial of the last message sent.
serial: u32 = 0,
/// The bytes read so far that `next` has not handed out.
input: std.ArrayList(u8) = .empty,
/// How many bytes at the front of `input` belong to messages that `next`
/// handed out already.
consumed: usize = 0,
/// The message being written, between `begin` and `send`. Writing one
/// needs no socket.
out: Encoder,
/// Whether the server agreed to pass file descriptors.
is_passing_fds: bool = false,
/// The file descriptors read so far, in the order they arrived. The first
/// `fds_handed` belong to messages that `next` handed out, and close when
/// those messages are no longer valid.
fds: std.ArrayList(linux.fd_t) = .empty,
fds_handed: usize = 0,

/// The bus itself, which answers `Hello` and `AddMatch`.
pub const bus_name = "org.freedesktop.DBus";
pub const bus_path = "/org/freedesktop/DBus";
pub const bus_interface = "org.freedesktop.DBus";

/// The error a method call gets when nothing on the object answers it.
pub const unknown_method = "org.freedesktop.DBus.Error.UnknownMethod";

pub const SocketError = Io.net.UnixAddress.ConnectError || Io.net.UnixAddress.InitError;

pub const ConnectError = error{
    /// The list held no address this client can connect to.
    NoAddress,
    /// The server's UUID is not the one the address named.
    GuidMismatch,
} || Address.ParseError || SocketError || auth.Error || Allocator.Error;

pub const ReadError = error{
    /// The other end closed the connection.
    EndOfStream,
} || Io.net.Stream.Reader.Error || Message.ParseError || Allocator.Error;

pub const WriteError = Io.net.Stream.Writer.Error || Allocator.Error;

/// The most file descriptors that one message sends with `sendFds`.
pub const max_fds = 4;

pub const Options = struct {
    /// Whether to ask the server to pass file descriptors, which
    /// `is_passing_fds` then says it agreed to.
    is_passing_fds: bool = false,
};

/// Connects to the first address in `addresses`, a list separated by
/// semicolons, that a socket reaches, and authenticates as this process's
/// user. The error is that of the last address tried.
pub fn connect(gpa: Allocator, io: Io, addresses: []const u8) ConnectError!Connection {
    return connectOptions(gpa, io, addresses, .{});
}

/// `connect`, with `options`.
pub fn connectOptions(gpa: Allocator, io: Io, addresses: []const u8, options: Options) ConnectError!Connection {
    var failure: ConnectError = error.NoAddress;
    var list = std.mem.splitScalar(u8, addresses, ';');
    while (list.next()) |text| {
        if (text.len == 0) continue;
        const address = Address.parse(text) catch |err| {
            failure = err;
            continue;
        };
        return connectTo(gpa, io, &address, options) catch |err| {
            failure = err;
            continue;
        };
    }
    return failure;
}

/// Connects to `address` and authenticates as this process's user.
pub fn connectTo(gpa: Allocator, io: Io, address: *const Address, options: Options) ConnectError!Connection {
    const stream = try openSocket(io, address);
    errdefer stream.close(io);

    var read_buffer: [256]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    var writer = stream.writer(io, &.{});
    const authenticated = try auth.authenticate(&reader.interface, &writer.interface, linux.getuid(), .{
        .is_negotiating_fds = options.is_passing_fds,
    });
    if (address.guid) |expected| {
        if (!std.mem.eql(u8, &expected, &authenticated.guid)) return error.GuidMismatch;
    }

    var connection: Connection = .{
        .gpa = gpa,
        .io = io,
        .stream = stream,
        .guid = authenticated.guid,
        .out = .init(gpa),
        .is_passing_fds = authenticated.is_passing_fds,
    };
    // Whatever arrived after the server's `OK` starts the message stream.
    try connection.input.appendSlice(gpa, reader.interface.buffered());
    return connection;
}

/// Closes the socket, and the file descriptors that arrived.
pub fn deinit(connection: *Connection) void {
    connection.stream.close(connection.io);
    for (connection.fds.items) |fd| _ = linux.close(fd);
    connection.fds.deinit(connection.gpa);
    connection.input.deinit(connection.gpa);
    connection.out.deinit();
    connection.* = undefined;
}

fn openSocket(io: Io, address: *const Address) SocketError!Io.net.Stream {
    switch (address.namespace) {
        .path => {
            const unix: Io.net.UnixAddress = try .init(address.name());
            return unix.connect(io);
        },
        .abstract => return connectAbstract(address.name()),
    }
}

/// Connects to a socket in Linux's abstract namespace. `std.Io.net` counts a
/// NUL after the name into the length of the address it connects to, and in
/// the abstract namespace that NUL becomes part of the name, so this makes
/// the address itself, with the length that ends where the name does.
fn connectAbstract(name: []const u8) SocketError!Io.net.Stream {
    if (name.len + 1 > Io.net.UnixAddress.max_len) return error.NameTooLong;
    const opened = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    const fd: linux.fd_t = switch (linux.errno(opened)) {
        .SUCCESS => @intCast(opened),
        .MFILE => return error.ProcessFdQuotaExceeded,
        .NFILE => return error.SystemFdQuotaExceeded,
        .NOBUFS, .NOMEM => return error.SystemResources,
        .AFNOSUPPORT => return error.AddressFamilyUnsupported,
        else => |err| return posix.unexpectedErrno(err),
    };
    errdefer _ = linux.close(fd);

    var socket_address: linux.sockaddr.un = .{ .path = @splat(0) };
    @memcpy(socket_address.path[1..][0..name.len], name);
    const len: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + 1 + name.len);
    while (true) switch (linux.errno(linux.connect(fd, &socket_address, len))) {
        .SUCCESS => break,
        .INTR => continue,
        .CONNREFUSED => return error.ConnectionRefused,
        .NOENT => return error.FileNotFound,
        .ACCES => return error.AccessDenied,
        .PERM => return error.PermissionDenied,
        .AGAIN => return error.WouldBlock,
        else => |err| return posix.unexpectedErrno(err),
    };
    return .{ .socket = .{ .handle = fd, .address = .{ .ip4 = .loopback(0) } } };
}

/// The name the bus gave this connection, or empty before `hello`.
pub fn uniqueName(connection: *const Connection) []const u8 {
    return connection.unique_name_buffer[0..connection.unique_name_len];
}

pub const CallError = error{
    /// The bus or the peer answered with an error, or with values of
    /// other types than the call returns.
    BadReply,
} || ReadError || WriteError;

/// Says hello to the bus and keeps the unique name it answers with. A bus
/// accepts nothing else from a connection first.
pub fn hello(connection: *Connection) CallError!void {
    const serial = try connection.beginCall(bus_name, bus_path, bus_interface, "Hello", "");
    try connection.send();
    const reply = try connection.waitReply(serial, Refuse{});
    if (reply.kind != .method_return or !std.mem.eql(u8, reply.signature, "s")) return error.BadReply;
    var body = reply.decoder();
    const name = body.readString() catch return error.BadReply;
    @memcpy(connection.unique_name_buffer[0..name.len], name);
    connection.unique_name_len = @intCast(name.len);
}

/// Asks the bus to route to this connection the messages that `rule`
/// matches, in the form of the specification's "Match Rules", and waits
/// until the bus has taken it.
pub fn addMatch(connection: *Connection, rule: []const u8) CallError!void {
    const serial = try connection.beginCall(bus_name, bus_path, bus_interface, "AddMatch", "s");
    try connection.out.writeString(rule);
    try connection.send();
    const reply = try connection.waitReply(serial, Refuse{});
    if (reply.kind != .method_return) return error.BadReply;
}

/// Starts the next message to send: writes its header with the next serial,
/// and returns the serial. Write the body with `out`, then call `send`.
pub fn begin(connection: *Connection, header: Message.Header) Allocator.Error!u32 {
    connection.out.reset();
    connection.serial +%= 1;
    // A serial must not be zero.
    if (connection.serial == 0) connection.serial = 1;
    var numbered = header;
    numbered.serial = connection.serial;
    try Message.writeHeader(&connection.out, numbered);
    return connection.serial;
}

/// Starts a method call, and returns its serial, which its reply will name.
pub fn beginCall(
    connection: *Connection,
    destination: ?[]const u8,
    path: []const u8,
    interface: []const u8,
    member: []const u8,
    signature: []const u8,
) Allocator.Error!u32 {
    return connection.begin(.{
        .kind = .method_call,
        .serial = undefined,
        .destination = destination,
        .path = path,
        .interface = interface,
        .member = member,
        .signature = signature,
    });
}

/// Starts the reply to `call`, whose body holds `signature`.
pub fn beginReply(connection: *Connection, call: *const Message, signature: []const u8) Allocator.Error!void {
    _ = try connection.begin(.{
        .kind = .method_return,
        .serial = undefined,
        .reply_serial = call.serial,
        .destination = call.sender,
        .signature = signature,
    });
}

/// Starts a signal from the object at `path`.
pub fn beginSignal(connection: *Connection, path: []const u8, interface: []const u8, member: []const u8, signature: []const u8) Allocator.Error!void {
    _ = try connection.begin(.{
        .kind = .signal,
        .serial = undefined,
        .path = path,
        .interface = interface,
        .member = member,
        .signature = signature,
    });
}

/// Answers `call` with the error `name` and a message for a person, unless
/// the caller asked for no reply.
pub fn sendError(connection: *Connection, call: *const Message, name: []const u8, text: []const u8) WriteError!void {
    if (call.flags.no_reply_expected) return;
    _ = try connection.begin(.{
        .kind = .@"error",
        .serial = undefined,
        .reply_serial = call.serial,
        .destination = call.sender,
        .error_name = name,
        .signature = "s",
    });
    try connection.out.writeString(text);
    try connection.send();
}

/// Sends the message that `begin` started.
pub fn send(connection: *Connection) WriteError!void {
    const bytes = Message.finish(&connection.out);
    var writer = connection.stream.writer(connection.io, &.{});
    writer.interface.writeAll(bytes) catch return writer.err.?;
}

/// A control message of `SCM_RIGHTS` with room for `max_fds`, laid out as
/// `CMSG_SPACE` lays one out, with the data right after the header.
const Rights = extern struct {
    header: std.posix.cmsghdr,
    fds: [max_fds]linux.fd_t,
};

/// Sends the message that `begin` started, whose header counts `fds` in
/// `unix_fds`, with copies of `fds` beside its first byte. The caller keeps
/// its own and closes them. Asserts that the server agreed to pass them.
pub fn sendFds(connection: *Connection, fds: []const linux.fd_t) WriteError!void {
    std.lang.assert(connection.is_passing_fds);
    std.lang.assert(fds.len != 0);
    std.lang.assert(fds.len <= max_fds);
    const data_len = fds.len * @sizeOf(linux.fd_t);
    var rights: Rights = .{
        .header = .{ .len = Io.net.cmsg.len(data_len), .level = linux.SOL.SOCKET, .type = linux.SCM.RIGHTS },
        .fds = @splat(-1),
    };
    @memcpy(rights.fds[0..fds.len], fds);
    const bytes = Message.finish(&connection.out);
    var writer = connection.stream.writer(connection.io, &.{});
    writer.control = std.mem.asBytes(&rights)[0..Io.net.cmsg.space(data_len)];
    writer.interface.writeAll(bytes) catch return writer.err.?;
}

/// The next message whose bytes have all been read, or null. Skips the
/// kinds of message a later version of the protocol may add.
pub fn next(connection: *Connection) Message.ParseError!?Message {
    while (true) {
        const pending = connection.input.items[connection.consumed..];
        const len = try Message.frameLen(pending) orelse return null;
        if (pending.len < len) return null;
        connection.consumed += len;
        var message = try Message.parse(pending[0..len]);
        // A message's file descriptors arrived with its first byte, in
        // the order of the messages. Those that did not arrive, as on a
        // read that took no control data, it goes without.
        const ready = connection.fds.items[connection.fds_handed..];
        message.fds = ready[0..@min(ready.len, message.unix_fds)];
        connection.fds_handed += message.fds.len;
        switch (message.kind) {
            .method_call, .method_return, .@"error", .signal => return message,
            _ => continue,
        }
    }
}

/// The free bytes at the end of the input, where the next read goes,
/// enough for the rest of the message that has started to arrive. Moves the
/// bytes not handed out yet to the front first, so every message that
/// `next` returned is invalid afterwards, and closes their file
/// descriptors.
pub fn readBuffer(connection: *Connection) (Message.ParseError || Allocator.Error)![]u8 {
    const fds = &connection.fds;
    for (fds.items[0..connection.fds_handed]) |fd| _ = linux.close(fd);
    const waiting = fds.items[connection.fds_handed..];
    std.mem.copyForwards(linux.fd_t, fds.items[0..waiting.len], waiting);
    fds.shrinkRetainingCapacity(waiting.len);
    connection.fds_handed = 0;
    const input = &connection.input;
    const pending = input.items[connection.consumed..];
    std.mem.copyForwards(u8, input.items[0..pending.len], pending);
    input.shrinkRetainingCapacity(pending.len);
    connection.consumed = 0;
    const wanted = try Message.frameLen(input.items) orelse 0;
    try input.ensureUnusedCapacity(connection.gpa, @max(4096, wanted -| input.items.len));
    return input.unusedCapacitySlice();
}

/// Says that a read put `count` bytes at the start of what `readBuffer`
/// returned.
pub fn advance(connection: *Connection, count: usize) void {
    connection.input.items.len += count;
}

/// Reads once from the socket, which blocks until bytes arrive, with the
/// file descriptors that come with them on a connection that passes them.
pub fn fill(connection: *Connection) ReadError!void {
    var buffers: [1][]u8 = .{try connection.readBuffer()};
    if (!connection.is_passing_fds) {
        const count = try connection.stream.read(connection.io, &buffers);
        if (count == 0) return error.EndOfStream;
        return connection.advance(count);
    }
    // Room for the file descriptors of a few messages that arrive at once.
    var control: [Io.net.cmsg.space(4 * max_fds * @sizeOf(linux.fd_t))]u8 align(Io.net.cmsg_align) = undefined;
    const read = try connection.stream.readWithControl(connection.io, &buffers, &control);
    try connection.keepFds(control[0..read.control_len]);
    if (read.data_len == 0) return error.EndOfStream;
    connection.advance(read.data_len);
}

/// Keeps the file descriptors that the control messages in `control`
/// carry. Closes them when it cannot.
fn keepFds(connection: *Connection, control: []align(Io.net.cmsg_align) u8) Allocator.Error!void {
    var messages: Io.net.cmsg.Iterator = .{ .control = control };
    var failure: ?Allocator.Error = null;
    while (messages.next()) |each| {
        if (each.header.level != linux.SOL.SOCKET or each.header.type != linux.SCM.RIGHTS) continue;
        const data: []const u8 = each.data;
        var at: usize = 0;
        while (data.len - at >= @sizeOf(linux.fd_t)) : (at += @sizeOf(linux.fd_t)) {
            const fd = std.mem.readInt(linux.fd_t, data[at..][0..@sizeOf(linux.fd_t)], .native);
            if (failure == null) {
                connection.fds.append(connection.gpa, fd) catch |err| {
                    failure = err;
                };
                if (failure == null) continue;
            }
            _ = linux.close(fd);
        }
    }
    if (failure) |err| return err;
}

/// Blocks until a whole message has arrived, and returns it.
pub fn receive(connection: *Connection) ReadError!Message {
    while (true) {
        if (try connection.next()) |message| return message;
        try connection.fill();
    }
}

/// Blocks until the reply to the call numbered `serial` arrives, and
/// returns it, a method return or an error. Hands every other message that
/// arrives meanwhile to `handler.handle(connection, message)`, which may
/// send with `connection`: a bus may route a call to this connection that
/// the reply waits on, as the registry of AT-SPI does during `Embed`.
pub fn waitReply(connection: *Connection, serial: u32, handler: anytype) (ReadError || @TypeOf(handler).Error)!Message {
    while (true) {
        while (try connection.next()) |message| {
            const is_reply = message.kind == .method_return or message.kind == .@"error";
            if (is_reply and message.reply_serial.? == serial) return message;
            try handler.handle(connection, &message);
        }
        try connection.fill();
    }
}

/// A handler for `waitReply` that answers every method call with
/// `UnknownMethod` and lets signals pass.
pub const Refuse = struct {
    pub const Error = WriteError;

    pub fn handle(refuse: Refuse, connection: *Connection, message: *const Message) Error!void {
        _ = refuse;
        if (message.kind != .method_call) return;
        try connection.sendError(message, unknown_method, "no object answers this method");
    }
};

const testing = std.testing;

/// A connection with no socket, which can write messages and cut the bytes
/// a test hands it into messages.
fn initDetached() Connection {
    return .{
        .gpa = testing.allocator,
        .io = testing.io,
        .stream = undefined,
        .guid = @splat('0'),
        .out = .init(testing.allocator),
    };
}

test "a message that arrives in pieces comes out whole" {
    var connection = initDetached();
    defer connection.input.deinit(testing.allocator);
    defer connection.out.deinit();

    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    try Message.writeHeader(&encoder, .{ .kind = .signal, .serial = 9, .path = "/a", .interface = "org.example.Thing", .member = "Changed", .signature = "u" });
    try encoder.writeInt(u32, 1);
    const bytes = Message.finish(&encoder);

    // Eight bytes are not enough to say how long the message is.
    var buffer = try connection.readBuffer();
    @memcpy(buffer[0..8], bytes[0..8]);
    connection.advance(8);
    try testing.expectEqual(null, try connection.next());

    buffer = try connection.readBuffer();
    @memcpy(buffer[0 .. bytes.len - 8], bytes[8..]);
    connection.advance(bytes.len - 8);
    const message = (try connection.next()).?;
    try testing.expect(message.isSignal("org.example.Thing", "Changed"));
    try testing.expectEqual(null, try connection.next());

    // What was handed out goes when the next read makes room.
    _ = try connection.readBuffer();
    try testing.expectEqual(0, connection.input.items.len);
}

test "a file descriptor goes with a message, and closes once the message is no longer valid" {
    var pair: @import("testing.zig").Pair = try .init(testing.allocator, testing.io);
    defer pair.deinit();
    const sender = &pair.connections[0];
    const receiver = &pair.connections[1];

    const file = linux.memfd_create("zui-dbus-test", linux.MFD.CLOEXEC);
    try testing.expectEqual(.SUCCESS, linux.errno(file));
    const fd: linux.fd_t = @intCast(file);
    defer _ = linux.close(fd);
    try testing.expectEqual(5, linux.write(fd, "hello", 5));

    _ = try sender.begin(.{ .kind = .signal, .serial = undefined, .path = "/a", .interface = "org.example.Thing", .member = "Took", .signature = "h", .unix_fds = 1 });
    try sender.out.writeInt(u32, 0);
    try sender.sendFds(&.{fd});
    _ = try sender.begin(.{ .kind = .signal, .serial = undefined, .path = "/a", .interface = "org.example.Thing", .member = "Plain" });
    try sender.send();

    const took = try receiver.receive();
    try testing.expectEqual(1, took.unix_fds);
    try testing.expectEqual(1, took.fds.len);
    // A copy of the sender's descriptor, at the start of the file.
    try testing.expect(took.fds[0] != fd);
    var read_back: [8]u8 = undefined;
    try testing.expectEqual(5, linux.pread(took.fds[0], &read_back, read_back.len, 0));
    try testing.expectEqualStrings("hello", read_back[0..5]);
    const received = took.fds[0];

    const plain = try receiver.receive();
    try testing.expect(plain.isSignal("org.example.Thing", "Plain"));
    try testing.expectEqual(0, plain.fds.len);
    // A read, which the second message may have needed, makes the first
    // invalid and closes what came with it.
    _ = try receiver.readBuffer();
    try testing.expectEqual(.BADF, linux.errno(linux.fcntl(received, linux.F.GETFD, 0)));
}

test "serials count up from one and skip zero" {
    var connection = initDetached();
    defer connection.out.deinit();
    try testing.expectEqual(1, try connection.beginCall(bus_name, bus_path, bus_interface, "Hello", ""));
    try testing.expectEqual(2, try connection.beginCall(bus_name, bus_path, bus_interface, "Hello", ""));
    connection.serial = std.math.maxInt(u32);
    try testing.expectEqual(1, try connection.beginCall(bus_name, bus_path, bus_interface, "Hello", ""));
}

test "a reply names the call and the caller" {
    var connection = initDetached();
    defer connection.out.deinit();
    const call: Message = .{
        .kind = .method_call,
        .flags = .{},
        .serial = 41,
        .path = "/org/a11y/atspi/accessible/root",
        .member = "GetRole",
        .sender = ":1.7",
        .endian = .little,
        .body = "",
    };
    try connection.beginReply(&call, "u");
    try connection.out.writeInt(u32, 75);
    const reply = try Message.parse(Message.finish(&connection.out));
    try testing.expectEqual(.method_return, reply.kind);
    try testing.expectEqual(41, reply.reply_serial.?);
    try testing.expectEqualStrings(":1.7", reply.destination.?);
    var body = reply.decoder();
    try testing.expectEqual(75, try body.readInt(u32));
}
