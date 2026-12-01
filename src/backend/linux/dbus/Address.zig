//! One server address that a client can connect to. The D-Bus Specification
//! 0.43, "Server Addresses": a transport, a colon, and comma-separated keys
//! with escaped values, several of them separated by semicolons; and "Unix
//! Domain Sockets", whose connectable addresses name a `path` in the file
//! system or a name in Linux's `abstract` namespace.
//!
//! Parsing follows `std.Uri.parse` (std/Uri.zig): text in, fields out, and
//! the escapes decoded with `std.Uri.percentDecodeBackwards`, after a check
//! that each is well formed, which the specification asks and `std.Uri`
//! does not. The name is decoded into the address, so an address owns no
//! memory.

const Address = @This();

const std = @import("std");

/// The socket's name, decoded. An abstract name does not start with the
/// NUL that the kernel wants in front of it.
name_buffer: [max_name_len]u8,
name_len: u8,
namespace: Namespace,
/// The server's UUID in hex, when the address names one.
guid: ?[32]u8 = null,

/// The longest socket name a `sockaddr_un` holds.
pub const max_name_len = std.Io.net.UnixAddress.max_len;

pub const Namespace = enum { path, abstract };

pub const ParseError = error{
    /// The text breaks the grammar of an address, or a value's escapes.
    InvalidAddress,
    /// The transport is one this client does not speak, such as `tcp`.
    UnsupportedTransport,
    /// The address names neither a path nor an abstract socket, only a
    /// way for a server to listen.
    NotConnectable,
    NameTooLong,
};

pub fn name(address: *const Address) []const u8 {
    return address.name_buffer[0..address.name_len];
}

/// Parses one address. Split a list at its semicolons first.
pub fn parse(text: []const u8) ParseError!Address {
    const colon = std.mem.findScalar(u8, text, ':') orelse return error.InvalidAddress;
    if (!std.mem.eql(u8, text[0..colon], "unix")) return error.UnsupportedTransport;

    var address: Address = .{ .name_buffer = undefined, .name_len = 0, .namespace = .path };
    var has_name = false;
    var pairs = std.mem.splitScalar(u8, text[colon + 1 ..], ',');
    while (pairs.next()) |pair| {
        if (pair.len == 0) continue;
        const equals = std.mem.findScalar(u8, pair, '=') orelse return error.InvalidAddress;
        const key = pair[0..equals];
        const value = pair[equals + 1 ..];
        if (std.mem.eql(u8, key, "path") or std.mem.eql(u8, key, "abstract")) {
            if (has_name) return error.InvalidAddress;
            has_name = true;
            address.namespace = if (key[0] == 'p') .path else .abstract;
            address.name_len = @intCast((try unescape(&address.name_buffer, value)).len);
        } else if (std.mem.eql(u8, key, "guid")) {
            var guid: [32]u8 = undefined;
            const decoded = try unescape(&guid, value);
            if (decoded.len != guid.len) return error.InvalidAddress;
            for (decoded) |byte| if (!std.ascii.isHex(byte)) return error.InvalidAddress;
            address.guid = guid;
        } else if (std.mem.eql(u8, key, "dir") or std.mem.eql(u8, key, "tmpdir") or std.mem.eql(u8, key, "runtime")) {
            if (has_name) return error.InvalidAddress;
            return error.NotConnectable;
        } else {
            // A key that a later version of the transport may add.
            continue;
        }
    }
    if (!has_name) return error.NotConnectable;
    return address;
}

/// Whether a byte may stand for itself in a value.
fn isOptionallyEscaped(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or switch (byte) {
        '-', '_', '/', '.', '\\', '*' => true,
        else => false,
    };
}

/// Decodes `value` into `buffer` and returns the bytes.
fn unescape(buffer: []u8, value: []const u8) ParseError![]const u8 {
    var decoded_len: usize = 0;
    var index: usize = 0;
    while (index < value.len) : (decoded_len += 1) {
        if (value[index] == '%') {
            if (value.len - index < 3 or !std.ascii.isHex(value[index + 1]) or !std.ascii.isHex(value[index + 2])) return error.InvalidAddress;
            index += 3;
        } else if (isOptionallyEscaped(value[index])) {
            index += 1;
        } else return error.InvalidAddress;
    }
    if (decoded_len == 0) return error.InvalidAddress;
    if (decoded_len > buffer.len) return error.NameTooLong;
    // Each decoded byte took at most three, so the value fits here.
    var scratch: [3 * max_name_len]u8 = undefined;
    @memcpy(scratch[0..value.len], value);
    const decoded = std.Uri.percentDecodeInPlace(scratch[0..value.len]);
    @memcpy(buffer[0..decoded.len], decoded);
    return buffer[0..decoded.len];
}

const testing = std.testing;

test "the specification's example address" {
    const address = try parse("unix:path=/tmp/dbus-test");
    try testing.expectEqual(.path, address.namespace);
    try testing.expectEqualStrings("/tmp/dbus-test", address.name());
    try testing.expectEqual(null, address.guid);
}

test "an abstract socket with a guid, as dbus-daemon prints one" {
    const address = try parse("unix:abstract=/tmp/dbus-U8OSdmf7,guid=9a5e1d5f1c8b2d3a4e6f708192a3b4c5");
    try testing.expectEqual(.abstract, address.namespace);
    try testing.expectEqualStrings("/tmp/dbus-U8OSdmf7", address.name());
    try testing.expectEqualStrings("9a5e1d5f1c8b2d3a4e6f708192a3b4c5", &address.guid.?);
}

test "escapes decode, and bytes outside the set must be escaped" {
    const address = try parse("unix:path=/run/user/1000/at%2dspi/bus%200");
    try testing.expectEqualStrings("/run/user/1000/at-spi/bus 0", address.name());
    try testing.expectError(error.InvalidAddress, parse("unix:path=/tmp/a b"));
    try testing.expectError(error.InvalidAddress, parse("unix:path=/tmp/%2"));
    try testing.expectError(error.InvalidAddress, parse("unix:path=/tmp/%zz"));
}

test "addresses a client cannot connect to" {
    try testing.expectError(error.UnsupportedTransport, parse("tcp:host=127.0.0.1,port=4242"));
    try testing.expectError(error.NotConnectable, parse("unix:tmpdir=/tmp"));
    try testing.expectError(error.NotConnectable, parse("unix:runtime=yes"));
    try testing.expectError(error.InvalidAddress, parse("unix:path=/a,abstract=/b"));
    try testing.expectError(error.InvalidAddress, parse("no colon"));
    const long: [109]u8 = @splat('a');
    try testing.expectError(error.NameTooLong, parse("unix:path=/" ++ long));
}

test "a list of addresses splits at its semicolons" {
    var list = std.mem.splitScalar(u8, "unix:path=/tmp/dbus-test;unix:path=/tmp/dbus-test2", ';');
    try testing.expectEqualStrings("/tmp/dbus-test", (try parse(list.next().?)).name());
    try testing.expectEqualStrings("/tmp/dbus-test2", (try parse(list.next().?)).name());
    try testing.expectEqual(null, list.next());
}
