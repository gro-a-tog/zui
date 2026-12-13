//! Marshals values into the bytes of one message, in little-endian order.
//! The D-Bus Specification 0.43, "Marshaling (Wire Format)": each value
//! starts on its natural boundary counted from the first byte of the
//! message, padding is the fewest zero bytes that reach it, and an array
//! carries its length in bytes ahead of its elements.
//!
//! The calls follow `std.json.Stringify` (std/json/Stringify.zig): a value
//! is written with one call, and a container is opened and closed around
//! the values it holds. An array's length is known only once its elements
//! are written, so the bytes go to a buffer that `endArray` patches, and
//! the buffer keeps its capacity from one message to the next.

const Encoder = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

const names = @import("names.zig");
const signature = @import("signature.zig");

gpa: Allocator,
/// The message so far. Its first byte is the first byte of the message,
/// which every alignment counts from.
bytes: std.ArrayList(u8) = .empty,

/// The longest array, in bytes, that the wire allows.
pub const max_array_len = 1 << 26;

pub fn init(gpa: Allocator) Encoder {
    return .{ .gpa = gpa };
}

pub fn deinit(encoder: *Encoder) void {
    encoder.bytes.deinit(encoder.gpa);
    encoder.* = undefined;
}

/// Empties the buffer for the next message and keeps its capacity.
pub fn reset(encoder: *Encoder) void {
    encoder.bytes.clearRetainingCapacity();
}

/// Appends zero bytes until the next value starts on `alignment`.
pub fn pad(encoder: *Encoder, alignment: u4) Allocator.Error!void {
    const len = encoder.bytes.items.len;
    const padded = std.mem.alignForward(usize, len, alignment);
    @memset(try encoder.bytes.addManyAsSlice(encoder.gpa, padded - len), 0);
}

pub fn writeByte(encoder: *Encoder, value: u8) Allocator.Error!void {
    try encoder.bytes.append(encoder.gpa, value);
}

/// A boolean takes 32 bits on the wire, of which only the lowest is used.
pub fn writeBoolean(encoder: *Encoder, value: bool) Allocator.Error!void {
    try encoder.writeInt(u32, @intFromBool(value));
}

/// Writes an integer of 16, 32 or 64 bits on its natural boundary.
pub fn writeInt(encoder: *Encoder, comptime T: type, value: T) Allocator.Error!void {
    comptime assert(@sizeOf(T) == 2 or @sizeOf(T) == 4 or @sizeOf(T) == 8);
    try encoder.pad(@sizeOf(T));
    var buffer: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &buffer, value, .little);
    try encoder.bytes.appendSlice(encoder.gpa, &buffer);
}

pub fn writeDouble(encoder: *Encoder, value: f64) Allocator.Error!void {
    try encoder.writeInt(u64, @bitCast(value));
}

/// Writes UTF-8 that holds no NUL, as a 32-bit length, the bytes and a NUL.
pub fn writeString(encoder: *Encoder, text: []const u8) Allocator.Error!void {
    assert(std.mem.findScalar(u8, text, 0) == null);
    try encoder.writeInt(u32, @intCast(text.len));
    try encoder.bytes.ensureUnusedCapacity(encoder.gpa, text.len + 1);
    encoder.bytes.appendSliceAssumeCapacity(text);
    encoder.bytes.appendAssumeCapacity(0);
}

/// Writes an object path, which is marshalled as a string.
pub fn writeObjectPath(encoder: *Encoder, path: []const u8) Allocator.Error!void {
    assert(names.isObjectPath(path));
    try encoder.writeString(path);
}

/// Writes a signature, as a one-byte length, the type codes and a NUL.
pub fn writeSignature(encoder: *Encoder, text: []const u8) Allocator.Error!void {
    assert(signature.isValid(text));
    try encoder.bytes.ensureUnusedCapacity(encoder.gpa, text.len + 2);
    encoder.bytes.appendAssumeCapacity(@intCast(text.len));
    encoder.bytes.appendSliceAssumeCapacity(text);
    encoder.bytes.appendAssumeCapacity(0);
}

/// An array whose elements are being written.
pub const Array = struct {
    /// Where its length goes.
    length_at: usize,
    /// Where its first element starts, after the padding that follows the
    /// length. The length does not count that padding.
    start: usize,
};

/// Opens an array of `element`. The padding to the element's boundary is
/// written even when no element follows.
pub fn beginArray(encoder: *Encoder, element: signature.Code) Allocator.Error!Array {
    try encoder.writeInt(u32, 0);
    const length_at = encoder.bytes.items.len - 4;
    try encoder.pad(element.alignment());
    return .{ .length_at = length_at, .start = encoder.bytes.items.len };
}

/// Closes an array, which writes its length.
pub fn endArray(encoder: *Encoder, array: Array) void {
    const len = encoder.bytes.items.len - array.start;
    assert(len <= max_array_len);
    std.mem.writeInt(u32, encoder.bytes.items[array.length_at..][0..4], @intCast(len), .little);
}

/// Writes an array of bytes, `ay`, whole.
pub fn writeBytes(encoder: *Encoder, bytes: []const u8) Allocator.Error!void {
    const array = try encoder.beginArray(.byte);
    try encoder.bytes.appendSlice(encoder.gpa, bytes);
    encoder.endArray(array);
}

/// Opens a struct or a dict entry, which starts on 8 whatever it holds. It
/// needs no closing call, since nothing follows its last field.
pub fn beginStruct(encoder: *Encoder) Allocator.Error!void {
    try encoder.pad(8);
}

/// Opens a variant that holds one value of the single complete type
/// `contents`. The value is written next, with the calls for its type.
pub fn beginVariant(encoder: *Encoder, contents: []const u8) Allocator.Error!void {
    assert(signature.isSingleCompleteType(contents));
    try encoder.writeSignature(contents);
}

const testing = std.testing;

test "strings, as the specification's example 'foo', '+' and 'bar'" {
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    try encoder.writeString("foo");
    try encoder.writeString("+");
    try encoder.writeString("bar");
    try testing.expectEqualSlices(u8, &.{
        0x03, 0x00, 0x00, 0x00, 'f', 'o',  'o',  0x00,
        0x01, 0x00, 0x00, 0x00, '+', 0x00, 0x00, 0x00,
        0x03, 0x00, 0x00, 0x00, 'b', 'a',  'r',  0x00,
    }, encoder.bytes.items);
}

test "an array of one 64-bit integer pads its first element to 8" {
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    const array = try encoder.beginArray(.uint64);
    try encoder.writeInt(u64, 5);
    encoder.endArray(array);
    // The specification's example is big-endian. This is the same in
    // little-endian order.
    try testing.expectEqualSlices(u8, &.{
        0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x05, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    }, encoder.bytes.items);
}

test "an empty array still pads to its element's boundary" {
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    const array = try encoder.beginArray(.struct_begin);
    encoder.endArray(array);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0, 0, 0, 0 }, encoder.bytes.items);
}

test "a variant that holds a 64-bit integer pads the integer, not the variant" {
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    try encoder.beginVariant("t");
    try encoder.writeInt(u64, 5);
    try testing.expectEqualSlices(u8, &.{
        0x01, 't',  0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x05, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    }, encoder.bytes.items);
}

test "a boolean takes four bytes and a struct starts on eight" {
    var encoder: Encoder = .init(testing.allocator);
    defer encoder.deinit();
    try encoder.writeByte(7);
    try encoder.beginStruct();
    try encoder.writeBoolean(true);
    try encoder.writeInt(i16, -2);
    try testing.expectEqualSlices(u8, &.{
        7, 0, 0, 0, 0,    0,    0, 0,
        1, 0, 0, 0, 0xfe, 0xff,
    }, encoder.bytes.items);
}

test "an array of bytes is its length and the bytes" {
    var encoder: Encoder = .init(std.testing.allocator);
    defer encoder.deinit();
    try encoder.writeByte(9);
    try encoder.writeBytes("abc");
    try std.testing.expectEqualSlices(u8, &.{ 9, 0, 0, 0, 3, 0, 0, 0, 'a', 'b', 'c' }, encoder.bytes.items);
}
