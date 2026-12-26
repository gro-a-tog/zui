//! What the provider's tests read a bus with, so that a message that never
//! comes fails a test in seconds, and a bus that a test plays by itself.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const dbus = @import("dbus");
const Connection = dbus.Connection;
const Message = dbus.Message;

/// How long a test waits for what should come at once.
const time_limit: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(5), .clock = .awake } };

/// `Connection.receive`, which returns `error.Timeout` when nothing arrives
/// for five seconds.
pub fn receive(connection: *Connection) !Message {
    while (true) {
        if (try connection.next()) |message| return message;
        var buffers: [1][]u8 = .{try connection.readBuffer()};
        const result = try connection.io.operateTimeout(.{ .net_read = .{ .socket_handle = connection.stream.socket.handle, .data = &buffers } }, time_limit);
        const count = (try result.net_read).data_len;
        if (count == 0) return error.EndOfStream;
        connection.advance(count);
    }
}

/// Waits for the next call of `member`, past every other message.
pub fn receiveCall(connection: *Connection, member: []const u8) !Message {
    while (true) {
        const message = try receive(connection);
        if (message.kind == .method_call and std.mem.eql(u8, message.member.?, member)) return message;
    }
}

/// Waits for the reply to the call numbered `serial`, past every other
/// message.
pub fn receiveReply(connection: *Connection, serial: u32) !Message {
    while (true) {
        const message = try receive(connection);
        if (message.reply_serial == serial) return message;
    }
}

/// A bus with no daemon behind it: a socket on which the test says whatever
/// the bus and its clients would.
pub const FakeBus = struct {
    dir: std.testing.TmpDir,
    server: Io.net.Server,
    address_buffer: [64]u8,
    address_len: usize,

    pub fn listen(io: Io) !FakeBus {
        var dir = std.testing.tmpDir(.{});
        errdefer dir.cleanup();
        var bus: FakeBus = .{ .dir = dir, .server = undefined, .address_buffer = undefined, .address_len = undefined };
        // The path from the working directory, since the whole one may be
        // longer than a socket's address holds.
        const named = try std.mem.print(&bus.address_buffer, "unix:path=.zig-cache/tmp/{s}/bus", .{&dir.sub_path});
        bus.address_len = named.len;
        const socket: Io.net.UnixAddress = try .init(named["unix:path=".len..]);
        bus.server = try socket.listen(io, .{});
        return bus;
    }

    pub fn deinit(bus: *FakeBus, io: Io) void {
        bus.server.deinit(io);
        bus.dir.cleanup();
        bus.* = undefined;
    }

    /// What a client connects to.
    pub fn address(bus: *const FakeBus) []const u8 {
        return bus.address_buffer[0..bus.address_len];
    }

    /// Takes the next client, and lets it in as whoever it says it is.
    pub fn accept(bus: *FakeBus, gpa: Allocator, io: Io) !Client {
        const accepted = try io.operateTimeout(.{ .net_accept = .{ .socket_handle = bus.server.socket.handle, .options = bus.server.options } }, time_limit);
        const stream: Io.net.Stream = .{ .socket = try accepted.net_accept };
        errdefer stream.close(io);
        var read_buffer: [256]u8 = undefined;
        var reader = stream.reader(io, &read_buffer);
        var writer = stream.writer(io, &.{});
        const asked = try reader.interface.takeDelimiterInclusive('\n');
        try std.testing.expectStringStartsWith(asked, "\x00AUTH EXTERNAL ");
        const guid: dbus.auth.Guid = @splat('0');
        try writer.interface.writeAll("OK " ++ guid ++ "\r\n");
        try std.testing.expectEqualStrings("BEGIN\r\n", try reader.interface.takeDelimiterInclusive('\n'));

        var client: Client = .{ .connection = .{ .gpa = gpa, .io = io, .stream = stream, .guid = guid, .out = .init(gpa) } };
        try client.connection.input.appendSlice(gpa, reader.interface.buffered());
        return client;
    }
};

/// The bus's end of a client's connection to a `FakeBus`.
pub const Client = struct {
    connection: Connection,
    held: std.ArrayList(u8) = .empty,

    pub fn deinit(client: *Client) void {
        client.held.deinit(client.connection.gpa);
        client.connection.deinit();
        client.* = undefined;
    }

    /// Starts the reply to the client's call numbered `serial`, which may
    /// not have come yet, and returns where its body goes.
    pub fn beginReply(client: *Client, serial: u32, signature: []const u8) Allocator.Error!*dbus.Encoder {
        _ = try client.connection.begin(.{ .kind = .method_return, .serial = undefined, .reply_serial = serial, .signature = signature });
        return &client.connection.out;
    }

    /// Keeps the message that was begun for `sendHeld`.
    pub fn hold(client: *Client) Allocator.Error!void {
        try client.held.appendSlice(client.connection.gpa, Message.finish(&client.connection.out));
    }

    /// Sends the messages held in one write, so that one read takes them
    /// all.
    pub fn sendHeld(client: *Client) Connection.WriteError!void {
        var writer = client.connection.stream.writer(client.connection.io, &.{});
        writer.interface.writeAll(client.held.items) catch return writer.err.?;
        client.held.clearRetainingCapacity();
    }
};
