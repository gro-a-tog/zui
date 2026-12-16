//! One message as it arrived: its header fields read out, and its body still
//! marshalled. The D-Bus Specification 0.43, "Message Format": the header
//! is `yyyyuua(yv)`, padded to 8, and the body follows in the byte order
//! the first byte names. "Header Fields" says which field each kind of
//! message needs and of what type, and "Message Types" says what each kind
//! is for.
//!
//! A parsed message points into the bytes it was parsed from, as `Entry`
//! of a `std.Io.Dir.Reader` (std/Io/Dir.zig) points into the reader's
//! buffer, and stays valid while they do. `writeHeader` and `finish` make
//! the bytes of a message to send.

const Message = @This();

const std = @import("std");

const Decoder = @import("Decoder.zig");
const Encoder = @import("Encoder.zig");
const names = @import("names.zig");

kind: Kind,
flags: Flags,
serial: u32,
path: ?[]const u8 = null,
interface: ?[]const u8 = null,
member: ?[]const u8 = null,
error_name: ?[]const u8 = null,
reply_serial: ?u32 = null,
destination: ?[]const u8 = null,
sender: ?[]const u8 = null,
/// The types of the values in `body`.
signature: []const u8 = "",
/// How many file descriptors came with the message, which its values of
/// type `h` index.
unix_fds: u32 = 0,
/// The file descriptors that came with it, once `Connection.next` handed it
/// out on a connection that passes them. The connection owns them, and
/// closes them when the message is no longer valid.
fds: []const std.os.linux.fd_t = &.{},
endian: std.lang.Endian,
/// The marshalled values. The first byte lies on a multiple of 8 from the
/// start of the message.
body: []const u8,

/// The longest message, header and body together, that the wire allows.
pub const max_len = 1 << 27;

/// The major version of the protocol this follows.
pub const protocol_version = 1;

/// The bytes that every message starts with, which hold enough to say how
/// long it is.
pub const fixed_len = 16;

pub const Kind = enum(u8) {
    method_call = 1,
    method_return = 2,
    @"error" = 3,
    signal = 4,
    /// A later version of the protocol may add kinds, which a receiver
    /// ignores.
    _,
};

pub const Flags = bitpack struct(u8) {
    no_reply_expected: bool = false,
    no_auto_start: bool = false,
    allow_interactive_authorization: bool = false,
    _: u5 = 0,
};

/// The code of a header field, and the type its value must have.
pub const Field = enum(u8) {
    path = 1,
    interface = 2,
    member = 3,
    error_name = 4,
    reply_serial = 5,
    destination = 6,
    sender = 7,
    signature = 8,
    unix_fds = 9,
    /// A field a later version may add, which a receiver skips.
    _,

    fn typeCode(field: Field) u8 {
        return switch (field) {
            .path => 'o',
            .interface, .member, .error_name, .destination, .sender => 's',
            .reply_serial, .unix_fds => 'u',
            .signature => 'g',
            _ => unreachable,
        };
    }
};

pub const ParseError = error{
    /// A field is missing, of the wrong type or with a value its rules
    /// forbid, or the body does not fill the length the header gives.
    InvalidMessage,
    UnsupportedVersion,
    MessageTooLong,
};

/// How long the message whose first bytes are `head` is, header and body,
/// or null while fewer than `fixed_len` bytes have arrived.
pub fn frameLen(head: []const u8) ParseError!?usize {
    if (head.len < fixed_len) return null;
    const endian = try endianOf(head[0]);
    const body_len = std.mem.readInt(u32, head[4..8], endian);
    const fields_len = std.mem.readInt(u32, head[12..16], endian);
    const header_len = std.mem.alignForward(u64, fixed_len + @as(u64, fields_len), 8);
    const total = header_len + body_len;
    if (total > max_len) return error.MessageTooLong;
    return @intCast(total);
}

fn endianOf(byte: u8) ParseError!std.lang.Endian {
    return switch (byte) {
        'l' => .little,
        'B' => .big,
        else => error.InvalidMessage,
    };
}

/// Reads the header of the one message that fills `bytes`.
pub fn parse(bytes: []const u8) ParseError!Message {
    const total = try frameLen(bytes) orelse return error.InvalidMessage;
    if (total != bytes.len) return error.InvalidMessage;
    const endian = try endianOf(bytes[0]);
    if (bytes[3] != protocol_version) return error.UnsupportedVersion;

    var header: Decoder = .init(bytes, endian);
    header.pos = 4;
    const body_len = header.readInt(u32) catch unreachable;
    var message: Message = .{
        .kind = @fromBackingInt(bytes[1]),
        .flags = @bitCast(bytes[2]),
        .serial = header.readInt(u32) catch unreachable,
        .endian = endian,
        .body = bytes[bytes.len - body_len ..],
    };
    if (message.serial == 0) return error.InvalidMessage;

    // The header's own array ends where the body's padding begins.
    header.bytes = bytes[0 .. bytes.len - body_len];
    readFields(&message, &header) catch return error.InvalidMessage;
    if (!header.isDone()) {
        header.alignTo(8) catch return error.InvalidMessage;
        if (!header.isDone()) return error.InvalidMessage;
    }

    const has_required = switch (message.kind) {
        .method_call => message.path != null and message.member != null,
        .method_return => message.reply_serial != null,
        .@"error" => message.error_name != null and message.reply_serial != null,
        .signal => message.path != null and message.interface != null and message.member != null,
        _ => true,
    };
    if (!has_required) return error.InvalidMessage;
    if (message.signature.len == 0 and body_len != 0) return error.InvalidMessage;
    return message;
}

fn readFields(message: *Message, header: *Decoder) Decoder.Error!void {
    const fields = try header.beginArray(.struct_begin);
    while (header.hasNext(fields)) {
        try header.beginStruct();
        const field: Field = @fromBackingInt(try header.readByte());
        const contents = try header.readVariant();
        switch (field) {
            _ => {
                try header.skip(contents);
                continue;
            },
            .path, .interface, .member, .error_name, .reply_serial, .destination, .sender, .signature, .unix_fds => {},
        }
        if (contents.len != 1 or contents[0] != field.typeCode()) return error.InvalidValue;
        switch (field) {
            .path => message.path = try header.readObjectPath(),
            .interface => message.interface = try readName(header, names.isInterface),
            .member => message.member = try readName(header, names.isMember),
            .error_name => message.error_name = try readName(header, names.isError),
            .reply_serial => message.reply_serial = try header.readInt(u32),
            .destination => message.destination = try readName(header, names.isBus),
            .sender => message.sender = try readName(header, names.isBus),
            .signature => message.signature = try header.readSignature(),
            .unix_fds => message.unix_fds = try header.readInt(u32),
            _ => unreachable,
        }
    }
    try header.endArray(fields);
}

fn readName(header: *Decoder, comptime isValid: fn ([]const u8) bool) Decoder.Error![]const u8 {
    const name = try header.readString();
    if (!isValid(name)) return error.InvalidValue;
    return name;
}

/// A reader of the body's values.
pub fn decoder(message: *const Message) Decoder {
    return .init(message.body, message.endian);
}

/// Whether this message is the method call `interface.member` on `path`.
pub fn isCall(message: *const Message, interface: []const u8, member: []const u8) bool {
    return message.kind == .method_call and
        std.mem.eql(u8, message.interface orelse return false, interface) and
        std.mem.eql(u8, message.member orelse return false, member);
}

/// Whether this message is the signal `interface.member`.
pub fn isSignal(message: *const Message, interface: []const u8, member: []const u8) bool {
    return message.kind == .signal and
        std.mem.eql(u8, message.interface.?, interface) and
        std.mem.eql(u8, message.member.?, member);
}

/// What a sender sets in the header of a message. A message bus sets
/// `sender` itself.
pub const Header = struct {
    kind: Kind,
    flags: Flags = .{},
    serial: u32,
    path: ?[]const u8 = null,
    interface: ?[]const u8 = null,
    member: ?[]const u8 = null,
    error_name: ?[]const u8 = null,
    reply_serial: ?u32 = null,
    destination: ?[]const u8 = null,
    /// The types of the values that the body will hold.
    signature: []const u8 = "",
    /// How many file descriptors go with the message, which
    /// `Connection.sendFds` sends.
    unix_fds: u32 = 0,
};

/// Starts a message in `encoder`, which must be empty: writes its header,
/// with room for the length of the body, which the caller writes next.
pub fn writeHeader(encoder: *Encoder, header: Header) std.mem.Allocator.Error!void {
    std.lang.assert(encoder.bytes.items.len == 0);
    std.lang.assert(header.serial != 0);
    try encoder.writeByte('l');
    try encoder.writeByte(@backingInt(header.kind));
    try encoder.writeByte(@bitCast(header.flags));
    try encoder.writeByte(protocol_version);
    try encoder.writeInt(u32, 0);
    try encoder.writeInt(u32, header.serial);
    const fields = try encoder.beginArray(.struct_begin);
    if (header.path) |path| try writeField(encoder, .path, path);
    if (header.interface) |interface| try writeField(encoder, .interface, interface);
    if (header.member) |member| try writeField(encoder, .member, member);
    if (header.error_name) |error_name| try writeField(encoder, .error_name, error_name);
    if (header.reply_serial) |reply_serial| {
        try encoder.beginStruct();
        try encoder.writeByte(@backingInt(Field.reply_serial));
        try encoder.beginVariant("u");
        try encoder.writeInt(u32, reply_serial);
    }
    if (header.destination) |destination| try writeField(encoder, .destination, destination);
    if (header.signature.len != 0) try writeField(encoder, .signature, header.signature);
    if (header.unix_fds != 0) {
        try encoder.beginStruct();
        try encoder.writeByte(@backingInt(Field.unix_fds));
        try encoder.beginVariant("u");
        try encoder.writeInt(u32, header.unix_fds);
    }
    encoder.endArray(fields);
    try encoder.pad(8);
}

fn writeField(encoder: *Encoder, field: Field, value: []const u8) std.mem.Allocator.Error!void {
    try encoder.beginStruct();
    try encoder.writeByte(@backingInt(field));
    try encoder.beginVariant(&.{field.typeCode()});
    switch (field) {
        .path => try encoder.writeObjectPath(value),
        .signature => try encoder.writeSignature(value),
        else => try encoder.writeString(value),
    }
}

/// Ends the message that `writeHeader` started: puts the length of the body
/// into the header, and returns the bytes to send.
pub fn finish(encoder: *Encoder) []const u8 {
    const bytes = encoder.bytes.items;
    const fields_len = std.mem.readInt(u32, bytes[12..16], .little);
    const header_len = std.mem.alignForward(usize, fixed_len + fields_len, 8);
    std.mem.writeInt(u32, bytes[4..8], @intCast(bytes.len - header_len), .little);
    return bytes;
}

const testing = std.testing;

test "a method call reads back as it was written" {
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    try writeHeader(&encoder, .{
        .kind = .method_call,
        .serial = 7,
        .path = "/org/a11y/bus",
        .interface = "org.freedesktop.DBus.Properties",
        .member = "Get",
        .destination = "org.a11y.Bus",
        .signature = "ss",
    });
    try encoder.writeString("org.a11y.Status");
    try encoder.writeString("IsEnabled");
    const bytes = finish(&encoder);

    try testing.expectEqual(bytes.len, try frameLen(bytes[0..fixed_len]));
    const message = try parse(bytes);
    try testing.expectEqual(.method_call, message.kind);
    try testing.expectEqual(7, message.serial);
    try testing.expectEqualStrings("/org/a11y/bus", message.path.?);
    try testing.expectEqualStrings("org.freedesktop.DBus.Properties", message.interface.?);
    try testing.expectEqualStrings("Get", message.member.?);
    try testing.expectEqualStrings("org.a11y.Bus", message.destination.?);
    try testing.expectEqualStrings("ss", message.signature);
    try testing.expect(message.isCall("org.freedesktop.DBus.Properties", "Get"));
    var body = message.decoder();
    try testing.expectEqualStrings("org.a11y.Status", try body.readString());
    try testing.expectEqualStrings("IsEnabled", try body.readString());
    try testing.expect(body.isDone());
}

test "a message says how many file descriptors go with it" {
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    try writeHeader(&encoder, .{ .kind = .method_call, .serial = 4, .path = "/a", .member = "Take", .signature = "h", .unix_fds = 1 });
    try encoder.writeInt(u32, 0);
    const message = try parse(finish(&encoder));
    try testing.expectEqual(1, message.unix_fds);
    var body = message.decoder();
    try testing.expectEqual(0, try body.readInt(u32));

    encoder.reset();
    try writeHeader(&encoder, .{ .kind = .method_call, .serial = 5, .path = "/a", .member = "Take" });
    try testing.expectEqual(0, (try parse(finish(&encoder))).unix_fds);
}

test "the header is padded to 8 and the body starts there" {
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    try writeHeader(&encoder, .{ .kind = .method_return, .serial = 2, .reply_serial = 1, .signature = "y" });
    try encoder.writeByte(9);
    const bytes = finish(&encoder);
    try testing.expectEqual('l', bytes[0]);
    try testing.expectEqual(2, bytes[1]);
    try testing.expectEqual(1, bytes[3]);
    try testing.expectEqual(1, std.mem.readInt(u32, bytes[4..8], .little));
    try testing.expectEqual(0, (bytes.len - 1) % 8);
    try testing.expectEqual(9, bytes[bytes.len - 1]);
}

test "a message missing a required field is refused" {
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    // A signal must name its interface.
    try writeHeader(&encoder, .{ .kind = .signal, .serial = 1, .path = "/a", .member = "Changed" });
    try testing.expectError(error.InvalidMessage, parse(finish(&encoder)));

    // An error must name the call it answers.
    encoder.reset();
    try writeHeader(&encoder, .{ .kind = .@"error", .serial = 1, .error_name = "org.example.Error.Failed" });
    try testing.expectError(error.InvalidMessage, parse(finish(&encoder)));
}

test "a big-endian message from another implementation" {
    // A method return of serial 1 that answers serial 5 with the string "hi":
    // header fields REPLY_SERIAL and SIGNATURE, then padding to 8.
    const bytes = [_]u8{
        'B', 2, 0,   1, 0,   0,   0, 7, 0, 0, 0,   1, 0, 0,   0, 0x0f,
        5,   1, 'u', 0, 0,   0,   0, 5, 8, 1, 'g', 0, 1, 's', 0, 0,
        0,   0, 0,   2, 'h', 'i', 0,
    };
    const message = try parse(&bytes);
    try testing.expectEqual(.method_return, message.kind);
    try testing.expectEqual(5, message.reply_serial.?);
    try testing.expectEqualStrings("s", message.signature);
    var body = message.decoder();
    try testing.expectEqualStrings("hi", try body.readString());
}

test "an unknown header field is skipped" {
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    try writeHeader(&encoder, .{ .kind = .method_return, .serial = 3, .reply_serial = 2 });
    // Append field 200 with a string value inside the array, by hand.
    const items = &encoder.bytes;
    const fields_len = std.mem.readInt(u32, items.items[12..16], .little);
    items.shrinkRetainingCapacity(fixed_len + fields_len);
    try encoder.beginStruct();
    try encoder.writeByte(200);
    try encoder.beginVariant("s");
    try encoder.writeString("later");
    std.mem.writeInt(u32, items.items[12..16], @intCast(items.items.len - fixed_len), .little);
    try encoder.pad(8);
    const message = try parse(finish(&encoder));
    try testing.expectEqual(2, message.reply_serial.?);
}
