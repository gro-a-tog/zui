//! The client against a real message bus, which each test starts with
//! `dbus.testing.Bus`. The build runs these with `zig build test-atspi`,
//! since they need `dbus-daemon`.

const std = @import("std");
const testing = std.testing;
const io = testing.io;
const gpa = testing.allocator;

const dbus = @import("dbus");
const Connection = dbus.Connection;
const Message = dbus.Message;

const echo_interface = "org.example.Echo";

test "hello gives a unique name, and the handshake the GUID of the address" {
    var bus: dbus.testing.Bus = try .start(io, .abstract);
    defer bus.stop(io);
    var connection: Connection = try .connect(gpa, io, bus.address());
    defer connection.deinit();
    try testing.expectEqualStrings(&(try dbus.Address.parse(bus.address())).guid.?, &connection.guid);
    try connection.hello();
    try testing.expect(dbus.names.isBus(connection.uniqueName()));
    try testing.expectEqual(':', connection.uniqueName()[0]);

    // The bus's own ID is another UUID, which "Server Addresses" says is
    // shared by every address the bus listens on.
    const serial = try connection.beginCall(Connection.bus_name, Connection.bus_path, Connection.bus_interface, "GetId", "");
    try connection.send();
    const reply = try connection.waitReply(serial, Connection.Refuse{});
    try testing.expectEqual(.method_return, reply.kind);
    var body = reply.decoder();
    try testing.expectEqual(32, (try body.readString()).len);
}

test "an address on a path connects as one in the abstract namespace does" {
    var bus: dbus.testing.Bus = try .start(io, .path);
    defer bus.stop(io);
    try testing.expectStringStartsWith(bus.address(), "unix:path=");
    var connection: Connection = try .connect(gpa, io, bus.address());
    defer connection.deinit();
    try connection.hello();
    try testing.expectEqual(':', connection.uniqueName()[0]);
}

test "a list of addresses falls through to one that answers" {
    var bus: dbus.testing.Bus = try .start(io, .abstract);
    defer bus.stop(io);
    var list_buffer: [512]u8 = undefined;
    const list = try std.mem.print(&list_buffer, "tcp:host=localhost,port=1;unix:abstract=zui-nobody-listens;{s}", .{bus.address()});
    var connection: Connection = try .connect(gpa, io, list);
    defer connection.deinit();
    try connection.hello();
}

/// Waits for the next method call, past the signals the bus sends, such as
/// `NameAcquired` after `Hello`.
fn receiveCall(connection: *Connection) !Message {
    while (true) {
        const message = try connection.receive();
        if (message.kind == .method_call) return message;
    }
}

/// Answers `Echo(s) -> s` with the string it was given, as a peer on the
/// bus that serves an object would.
fn serveEcho(server: *Connection) !void {
    const call = try receiveCall(server);
    try testing.expect(call.isCall(echo_interface, "Echo"));
    try testing.expectEqualStrings("s", call.signature);
    var body = call.decoder();
    const text = try body.readString();
    try server.beginReply(&call, "s");
    try server.out.writeString(text);
    try server.send();
}

test "a call reaches another connection and its reply comes back" {
    var bus: dbus.testing.Bus = try .start(io, .abstract);
    defer bus.stop(io);
    var server: Connection = try .connect(gpa, io, bus.address());
    defer server.deinit();
    try server.hello();
    var client: Connection = try .connect(gpa, io, bus.address());
    defer client.deinit();
    try client.hello();

    // A string long enough to take many reads, which makes the input of
    // both connections grow.
    const long = try gpa.alloc(u8, 200_000);
    defer gpa.free(long);
    for (long, 0..) |*byte, index| byte.* = 'a' + @as(u8, @intCast(index % 26));

    for ([_][]const u8{ "hello", long }) |text| {
        const serial = try client.beginCall(server.uniqueName(), "/org/example/echo", echo_interface, "Echo", "s");
        try client.out.writeString(text);
        try client.send();
        try serveEcho(&server);
        const reply = try client.waitReply(serial, Connection.Refuse{});
        try testing.expectEqual(.method_return, reply.kind);
        try testing.expectEqualStrings(server.uniqueName(), reply.sender.?);
        var body = reply.decoder();
        try testing.expectEqualStrings(text, try body.readString());
    }
}

test "a call nobody answers gets an error reply" {
    var bus: dbus.testing.Bus = try .start(io, .abstract);
    defer bus.stop(io);
    var server: Connection = try .connect(gpa, io, bus.address());
    defer server.deinit();
    try server.hello();
    var client: Connection = try .connect(gpa, io, bus.address());
    defer client.deinit();
    try client.hello();

    const serial = try client.beginCall(server.uniqueName(), "/nowhere", echo_interface, "Missing", "");
    try client.send();
    const call = try receiveCall(&server);
    try Connection.Refuse.handle(.{}, &server, &call);
    const reply = try client.waitReply(serial, Connection.Refuse{});
    try testing.expectEqual(.@"error", reply.kind);
    try testing.expectEqualStrings(Connection.unknown_method, reply.error_name.?);

    // The bus answers for a name that nobody owns.
    const lost = try client.beginCall("org.example.Nobody", "/", echo_interface, "Echo", "");
    try client.send();
    const unowned = try client.waitReply(lost, Connection.Refuse{});
    try testing.expectEqual(.@"error", unowned.kind);
    try testing.expectEqualStrings("org.freedesktop.DBus.Error.ServiceUnknown", unowned.error_name.?);
}

test "a signal reaches the connection whose match rule takes it" {
    var bus: dbus.testing.Bus = try .start(io, .abstract);
    defer bus.stop(io);
    var emitter: Connection = try .connect(gpa, io, bus.address());
    defer emitter.deinit();
    try emitter.hello();
    var listener: Connection = try .connect(gpa, io, bus.address());
    defer listener.deinit();
    try listener.hello();
    try listener.addMatch("type='signal',interface='org.example.Thing',member='Changed'");

    // A signal the rule does not take, then one it does. The listener must
    // see only the second.
    try emitter.beginSignal("/org/example/thing", "org.example.Thing", "Other", "u");
    try emitter.out.writeInt(u32, 1);
    try emitter.send();
    try emitter.beginSignal("/org/example/thing", "org.example.Thing", "Changed", "u");
    try emitter.out.writeInt(u32, 2);
    try emitter.send();

    while (true) {
        const message = try listener.receive();
        // The bus tells each connection the name it got.
        if (message.isSignal(Connection.bus_interface, "NameAcquired")) continue;
        try testing.expect(message.isSignal("org.example.Thing", "Changed"));
        try testing.expectEqualStrings(emitter.uniqueName(), message.sender.?);
        var body = message.decoder();
        try testing.expectEqual(2, try body.readInt(u32));
        break;
    }
}
