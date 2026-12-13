//! `org.freedesktop.Application`, the interface by which a desktop starts
//! a program that owns its application id as a bus name, and by which a
//! second launch of a program hands the first what it was asked to open.
//! The Desktop Entry Specification 1.5, "D-Bus Activation": the object's
//! path is the application id with a slash before it, each `.` turned into
//! a slash and each `-` into an underscore, and it answers
//!
//!     Activate(a{sv} platform_data)
//!     Open(as uris, a{sv} platform_data)
//!     ActivateAction(s action_name, av parameter, a{sv} platform_data)
//!
//! where the platform data may hold `activation-token`, the token of
//! xdg-activation that raises a window.
//!
//! `writeLaunch` writes a whole call into a connection's encoder, as
//! `requests.writeCall` does, and `readLaunch` reads either call into a
//! `zui.desktop.Activation`.

const std = @import("std");
const Allocator = std.mem.Allocator;

const dbus = @import("dbus");
const Connection = dbus.Connection;
const Decoder = dbus.Decoder;
const Message = dbus.Message;
const zui = @import("zui");
const desktop = zui.desktop;

pub const interface = "org.freedesktop.Application";

/// The flag of `RequestName` that makes a name that is taken fail the
/// request, in place of a wait in line for it.
pub const do_not_queue = 4;

/// What `RequestName` answers.
pub const Owner = enum(u32) {
    primary = 1,
    in_queue = 2,
    exists = 3,
    already = 4,
    _,
};

/// The longest path that `pathOf` writes.
pub const max_path_len = dbus.names.max_len + 1;

/// Whether `id` can be a program's application id: a well-known bus name
/// of at least two elements.
pub fn isId(id: []const u8) bool {
    return id.len != 0 and id[0] != ':' and dbus.names.isBus(id);
}

/// The path of the object that answers for the application `id`.
pub fn pathOf(buffer: *[max_path_len]u8, id: []const u8) []const u8 {
    std.debug.assert(isId(id));
    buffer[0] = '/';
    for (buffer[1..][0..id.len], id) |*to, byte| to.* = switch (byte) {
        '.' => '/',
        '-' => '_',
        else => byte,
    };
    return buffer[0 .. id.len + 1];
}

/// Writes into `connection`'s encoder the call that hands the program
/// that owns `id` the URIs `uris`, each followed by a NUL: `Open`, or
/// `Activate` when there are none. `token` goes along as
/// `activation-token` unless it is empty. Returns the call's serial.
pub fn writeLaunch(connection: *Connection, id: []const u8, uris: []const u8, token: []const u8) Allocator.Error!u32 {
    var path_buffer: [max_path_len]u8 = undefined;
    const path = pathOf(&path_buffer, id);
    const out = &connection.out;
    const serial = if (uris.len == 0)
        try connection.beginCall(id, path, interface, "Activate", "a{sv}")
    else
        try connection.beginCall(id, path, interface, "Open", "asa{sv}");
    if (uris.len != 0) {
        const list = try out.beginArray(.string);
        var each = std.mem.tokenizeScalar(u8, uris, 0);
        while (each.next()) |uri| try out.writeString(uri);
        out.endArray(list);
    }
    const platform_data = try out.beginArray(.dict_entry_begin);
    if (token.len != 0) {
        try out.beginStruct();
        try out.writeString("activation-token");
        try out.beginVariant("s");
        try out.writeString(token);
    }
    out.endArray(platform_data);
    return serial;
}

pub const ReadError = Decoder.Error || Allocator.Error;

/// Reads `call`, an `Activate` or an `Open`, into the activation it asks
/// for, which `gpa` allocates.
pub fn readLaunch(gpa: Allocator, call: *const Message) ReadError!desktop.Activation {
    var body = call.decoder();
    var uris: std.Io.Writer.Allocating = .init(gpa);
    defer uris.deinit();
    if (std.mem.eql(u8, call.member.?, "Open")) {
        const list = try body.beginArray(.string);
        while (body.hasNext(list)) {
            const uri = try body.readString();
            (write: {
                uris.writer.writeAll(uri) catch |err| break :write err;
                uris.writer.writeByte(0) catch |err| break :write err;
            }) catch return error.OutOfMemory;
        }
        try body.endArray(list);
    }
    const token = try readToken(&body);
    return .initUris(gpa, uris.written(), token);
}

/// Reads platform data, `a{sv}`, for its `activation-token`, or returns
/// an empty one.
pub fn readToken(body: *Decoder) Decoder.Error![]const u8 {
    var token: []const u8 = "";
    const entries = try body.beginArray(.dict_entry_begin);
    while (body.hasNext(entries)) {
        try body.beginStruct();
        const key = try body.readString();
        const contents = try body.readVariant();
        if (std.mem.eql(u8, key, "activation-token") and std.mem.eql(u8, contents, "s")) {
            token = try body.readString();
        } else {
            try body.skip(contents);
        }
    }
    try body.endArray(entries);
    return token;
}

const testing = std.testing;

test pathOf {
    var buffer: [max_path_len]u8 = undefined;
    try testing.expectEqualStrings("/dev/zui/Background", pathOf(&buffer, "dev.zui.Background"));
    try testing.expectEqualStrings("/org/example/my_app", pathOf(&buffer, "org.example.my-app"));
    try testing.expect(dbus.names.isObjectPath(pathOf(&buffer, "org.example.my-app")));
    try testing.expect(isId("dev.zui.Background"));
    for ([_][]const u8{ "", "background", ":1.42", "dev..zui", "dev.zui.", "dev.9zui" }) |bad| try testing.expect(!isId(bad));
}

test "a launch with links is an Open that the other end reads back, and one with none an Activate" {
    var pair: dbus.testing.Pair = try .init(testing.allocator, testing.io);
    defer pair.deinit();
    const connection = &pair.connections[0];

    _ = try writeLaunch(connection, "dev.zui.Background", "matrix:r/room:example.org\x00file:///tmp/a%20b\x00", "token-7");
    const open = try Message.parse(Message.finish(&connection.out));
    try testing.expect(open.isCall(interface, "Open"));
    try testing.expectEqualStrings("dev.zui.Background", open.destination.?);
    try testing.expectEqualStrings("/dev/zui/Background", open.path.?);
    const opened = try readLaunch(testing.allocator, &open);
    defer testing.allocator.free(opened.buffer);
    try testing.expectEqualStrings("matrix:r/room:example.org\x00file:///tmp/a%20b\x00", opened.uris.bytes);
    try testing.expectEqualStrings("token-7", opened.token);

    _ = try writeLaunch(connection, "dev.zui.Background", "", "");
    const activate = try Message.parse(Message.finish(&connection.out));
    try testing.expect(activate.isCall(interface, "Activate"));
    try testing.expectEqualStrings("a{sv}", activate.signature);
    const activated = try readLaunch(testing.allocator, &activate);
    defer testing.allocator.free(activated.buffer);
    try testing.expectEqual(0, activated.uris.count());
    try testing.expectEqualStrings("", activated.token);
}
