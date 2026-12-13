//! Unmarshals the values of a message, in the byte order the message names.
//! The D-Bus Specification 0.43, "Marshaling (Wire Format)", read from the
//! receiving side: padding must be zero, a boolean is 0 or 1, a string is
//! UTF-8 with no NUL and one after it, an object path and a signature
//! follow their rules, and an array is no longer than 64 MiB. A value that
//! breaks one of those is `error.InvalidValue`, and reading past the end is
//! `error.EndOfMessage`.
//!
//! The calls are named as `std.Io.Reader` (std/Io/Reader.zig) names its
//! own: each `read` takes one value and moves past it. Strings point into
//! the bytes, which the caller keeps alive.

const Decoder = @This();

const std = @import("std");

const names = @import("names.zig");
const signature = @import("signature.zig");

/// The values. The first byte lies on a multiple of 8 from the start of the
/// message, so alignment counts from it.
bytes: []const u8,
/// Where the next value starts.
pos: usize = 0,
endian: std.lang.Endian,

pub const Error = error{ EndOfMessage, InvalidValue };

pub fn init(bytes: []const u8, endian: std.lang.Endian) Decoder {
    return .{ .bytes = bytes, .endian = endian };
}

/// Whether every value has been read.
pub fn isDone(decoder: *const Decoder) bool {
    return decoder.pos == decoder.bytes.len;
}

/// Moves to the next multiple of `alignment`, over padding that must be
/// zero.
pub fn alignTo(decoder: *Decoder, alignment: u4) Error!void {
    const next = std.mem.alignForward(usize, decoder.pos, alignment);
    if (next > decoder.bytes.len) return error.EndOfMessage;
    for (decoder.bytes[decoder.pos..next]) |byte| if (byte != 0) return error.InvalidValue;
    decoder.pos = next;
}

fn take(decoder: *Decoder, len: usize) Error![]const u8 {
    if (len > decoder.bytes.len - decoder.pos) return error.EndOfMessage;
    defer decoder.pos += len;
    return decoder.bytes[decoder.pos..][0..len];
}

pub fn readByte(decoder: *Decoder) Error!u8 {
    return (try decoder.take(1))[0];
}

pub fn readBoolean(decoder: *Decoder) Error!bool {
    return switch (try decoder.readInt(u32)) {
        0 => false,
        1 => true,
        else => error.InvalidValue,
    };
}

/// Reads an integer of 16, 32 or 64 bits from its natural boundary.
pub fn readInt(decoder: *Decoder, comptime T: type) Error!T {
    comptime std.debug.assert(@sizeOf(T) == 2 or @sizeOf(T) == 4 or @sizeOf(T) == 8);
    try decoder.alignTo(@sizeOf(T));
    return std.mem.readInt(T, (try decoder.take(@sizeOf(T)))[0..@sizeOf(T)], decoder.endian);
}

pub fn readDouble(decoder: *Decoder) Error!f64 {
    return @bitCast(try decoder.readInt(u64));
}

pub fn readString(decoder: *Decoder) Error![]const u8 {
    const len = try decoder.readInt(u32);
    return decoder.takeText(len);
}

pub fn readObjectPath(decoder: *Decoder) Error![]const u8 {
    const path = try decoder.readString();
    if (!names.isObjectPath(path)) return error.InvalidValue;
    return path;
}

pub fn readSignature(decoder: *Decoder) Error![]const u8 {
    const len = try decoder.readByte();
    const text = try decoder.takeText(len);
    if (!signature.isValid(text)) return error.InvalidValue;
    return text;
}

/// Takes `len` bytes of UTF-8 that hold no NUL, and the NUL after them.
fn takeText(decoder: *Decoder, len: usize) Error![]const u8 {
    if (len >= decoder.bytes.len - decoder.pos) return error.EndOfMessage;
    const text = decoder.bytes[decoder.pos..][0..len];
    if (decoder.bytes[decoder.pos + len] != 0) return error.InvalidValue;
    if (std.mem.findScalar(u8, text, 0) != null or !std.unicode.utf8ValidateSlice(text)) return error.InvalidValue;
    decoder.pos += len + 1;
    return text;
}

/// An array being read. Its elements end at `end`.
pub const Array = struct {
    end: usize,
};

/// Opens an array of `element`, past its length and the padding to its
/// first element.
pub fn beginArray(decoder: *Decoder, element: signature.Code) Error!Array {
    const len = try decoder.readInt(u32);
    if (len > @import("Encoder.zig").max_array_len) return error.InvalidValue;
    try decoder.alignTo(element.alignment());
    if (len > decoder.bytes.len - decoder.pos) return error.EndOfMessage;
    return .{ .end = decoder.pos + len };
}

/// Reads an array of bytes, `ay`, whole. It points into the message.
pub fn readBytes(decoder: *Decoder) Error![]const u8 {
    const array = try decoder.beginArray(.byte);
    return decoder.take(array.end - decoder.pos);
}

/// Whether `array` has another element to read.
pub fn hasNext(decoder: *const Decoder, array: Array) bool {
    return decoder.pos < array.end;
}

/// Closes an array, which fails if its last element ran past its length.
pub fn endArray(decoder: *Decoder, array: Array) Error!void {
    if (decoder.pos != array.end) return error.InvalidValue;
}

/// Opens a struct or a dict entry, which starts on 8.
pub fn beginStruct(decoder: *Decoder) Error!void {
    try decoder.alignTo(8);
}

/// Opens a variant and returns the single complete type of the value it
/// holds, which is read next.
pub fn readVariant(decoder: *Decoder) Error![]const u8 {
    const contents = try decoder.readSignature();
    if (!signature.isSingleCompleteType(contents)) return error.InvalidValue;
    return contents;
}

/// Moves past one value of the single complete type `type_signature`, and
/// checks it as reading it would.
pub fn skip(decoder: *Decoder, type_signature: []const u8) Error!void {
    if (!signature.isSingleCompleteType(type_signature)) return error.InvalidValue;
    try decoder.skipType(type_signature, 0);
}

fn skipType(decoder: *Decoder, text: []const u8, start: usize) Error!void {
    const code: signature.Code = @fromBackingInt(text[start]);
    switch (code) {
        .byte => _ = try decoder.readByte(),
        .boolean => _ = try decoder.readBoolean(),
        .int16, .uint16 => _ = try decoder.readInt(u16),
        .int32, .uint32, .unix_fd => _ = try decoder.readInt(u32),
        .int64, .uint64, .double => _ = try decoder.readInt(u64),
        .string => _ = try decoder.readString(),
        .object_path => _ = try decoder.readObjectPath(),
        .signature => _ = try decoder.readSignature(),
        .variant => {
            const contents = try decoder.readVariant();
            try decoder.skipType(contents, 0);
        },
        .array => {
            const element: signature.Code = @fromBackingInt(text[start + 1]);
            const array = try decoder.beginArray(element);
            while (decoder.hasNext(array)) try decoder.skipType(text, start + 1);
            try decoder.endArray(array);
        },
        .struct_begin, .dict_entry_begin => {
            try decoder.beginStruct();
            var index = start + 1;
            while (text[index] != ')' and text[index] != '}') {
                try decoder.skipType(text, index);
                index = signature.completeTypeEnd(text, index, .{}) catch return error.InvalidValue;
            }
        },
        .struct_end, .dict_entry_end, _ => return error.InvalidValue,
    }
}

const testing = std.testing;

test "the specification's strings 'foo', '+' and 'bar'" {
    var decoder: Decoder = .init(&.{
        0x03, 0x00, 0x00, 0x00, 'f', 'o',  'o',  0x00,
        0x01, 0x00, 0x00, 0x00, '+', 0x00, 0x00, 0x00,
        0x03, 0x00, 0x00, 0x00, 'b', 'a',  'r',  0x00,
    }, .little);
    try testing.expectEqualStrings("foo", try decoder.readString());
    try testing.expectEqualStrings("+", try decoder.readString());
    try testing.expectEqualStrings("bar", try decoder.readString());
    try testing.expect(decoder.isDone());
}

test "the specification's big-endian array of one 64-bit integer" {
    var decoder: Decoder = .init(&.{
        0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x05,
    }, .big);
    const array = try decoder.beginArray(.uint64);
    var values: [2]u64 = undefined;
    var count: usize = 0;
    while (decoder.hasNext(array)) : (count += 1) values[count] = try decoder.readInt(u64);
    try decoder.endArray(array);
    try testing.expectEqualSlices(u64, &.{5}, values[0..count]);
}

test "the specification's big-endian variant that holds a 64-bit integer" {
    var decoder: Decoder = .init(&.{
        0x01, 't',  0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x05,
    }, .big);
    try testing.expectEqualStrings("t", try decoder.readVariant());
    try testing.expectEqual(5, try decoder.readInt(u64));
}

test "what a receiver must refuse" {
    // A boolean that is neither 0 nor 1.
    var boolean: Decoder = .init(&.{ 2, 0, 0, 0 }, .little);
    try testing.expectError(error.InvalidValue, boolean.readBoolean());
    // Padding that is not zero.
    var padding: Decoder = .init(&.{ 7, 1, 0, 0, 5, 0, 0, 0 }, .little);
    _ = try padding.readByte();
    try testing.expectError(error.InvalidValue, padding.readInt(u32));
    // A string with no NUL after it, and one with a NUL inside.
    var unterminated: Decoder = .init(&.{ 1, 0, 0, 0, 'a', 'b' }, .little);
    try testing.expectError(error.InvalidValue, unterminated.readString());
    var inner_nul: Decoder = .init(&.{ 2, 0, 0, 0, 'a', 0, 0 }, .little);
    try testing.expectError(error.InvalidValue, inner_nul.readString());
    // Bytes that are not UTF-8.
    var not_utf8: Decoder = .init(&.{ 1, 0, 0, 0, 0xff, 0 }, .little);
    try testing.expectError(error.InvalidValue, not_utf8.readString());
    // An object path with a trailing slash.
    var path: Decoder = .init(&.{ 3, 0, 0, 0, '/', 'a', '/', 0 }, .little);
    try testing.expectError(error.InvalidValue, path.readObjectPath());
    // A variant that holds two types.
    var two: Decoder = .init(&.{ 2, 'i', 'i', 0 }, .little);
    try testing.expectError(error.InvalidValue, two.readVariant());
    // A length that runs past the end.
    var short: Decoder = .init(&.{ 9, 0, 0, 0, 'a', 0 }, .little);
    try testing.expectError(error.EndOfMessage, short.readString());
}

test "skip moves past a value of any type" {
    const Encoder = @import("Encoder.zig");
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    // a{sv}: {"a": <int32 1>, "b": <(so) ("x", "/y")>}, then a byte.
    const array = try encoder.beginArray(.dict_entry_begin);
    try encoder.beginStruct();
    try encoder.writeString("a");
    try encoder.beginVariant("i");
    try encoder.writeInt(i32, 1);
    try encoder.beginStruct();
    try encoder.writeString("b");
    try encoder.beginVariant("(so)");
    try encoder.beginStruct();
    try encoder.writeString("x");
    try encoder.writeObjectPath("/y");
    encoder.endArray(array);
    try encoder.writeByte(42);

    var decoder: Decoder = .init(encoder.bytes.items, .little);
    try decoder.skip("a{sv}");
    try testing.expectEqual(42, try decoder.readByte());
    try testing.expect(decoder.isDone());
}

test "an array of bytes comes out whole, and one that runs past the end does not" {
    var decoder: Decoder = .init(&.{ 9, 0, 0, 0, 3, 0, 0, 0, 'a', 'b', 'c', 7 }, .little);
    try std.testing.expectEqual(9, try decoder.readByte());
    try std.testing.expectEqualStrings("abc", try decoder.readBytes());
    try std.testing.expectEqual(7, try decoder.readByte());
    var short: Decoder = .init(&.{ 4, 0, 0, 0, 'a', 'b', 'c' }, .little);
    try std.testing.expectError(error.EndOfMessage, short.readBytes());
}
