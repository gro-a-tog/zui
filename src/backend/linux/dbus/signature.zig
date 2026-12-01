//! Type signatures: the type codes of the D-Bus type system, how each is
//! aligned on the wire, and the rules a valid signature follows. The D-Bus
//! Specification 0.43, "Type System", its "Valid Signatures", and the
//! alignment column of "Summary of D-Bus marshalling".
//!
//! The checks follow `std.unicode.utf8ValidateSlice` (std/unicode.zig): a
//! slice goes in and an answer comes out, with no allocation.

const std = @import("std");

/// The longest signature the wire can carry, since its length is one byte.
pub const max_len = 255;

/// How deeply arrays may nest, and separately how deeply structs and dict
/// entries may nest, inside one signature.
pub const max_depth = 32;

/// One character of a signature.
pub const Code = enum(u8) {
    byte = 'y',
    boolean = 'b',
    int16 = 'n',
    uint16 = 'q',
    int32 = 'i',
    uint32 = 'u',
    int64 = 'x',
    uint64 = 't',
    double = 'd',
    string = 's',
    object_path = 'o',
    signature = 'g',
    unix_fd = 'h',
    array = 'a',
    variant = 'v',
    struct_begin = '(',
    struct_end = ')',
    dict_entry_begin = '{',
    dict_entry_end = '}',
    _,

    /// The boundary a value of this type starts on, counted from the first
    /// byte of the message. A struct and a dict entry start on 8 whatever
    /// they hold.
    pub fn alignment(code: Code) u4 {
        return switch (code) {
            .byte, .signature, .variant => 1,
            .int16, .uint16 => 2,
            .boolean, .int32, .uint32, .string, .object_path, .unix_fd, .array => 4,
            .int64, .uint64, .double, .struct_begin, .dict_entry_begin => 8,
            .struct_end, .dict_entry_end, _ => unreachable,
        };
    }

    /// Whether a value of this type is a basic one, which a dict entry may
    /// take for its key.
    pub fn isBasic(code: Code) bool {
        return switch (code) {
            .byte, .boolean, .int16, .uint16, .int32, .uint32, .int64, .uint64, .double, .string, .object_path, .signature, .unix_fd => true,
            else => false,
        };
    }
};

pub const Error = error{InvalidSignature};

/// Whether `text` is a valid signature: zero or more single complete types,
/// no longer than `max_len`, nested no deeper than `max_depth`.
pub fn isValid(text: []const u8) bool {
    if (text.len > max_len) return false;
    var index: usize = 0;
    while (index < text.len) index = completeTypeEnd(text, index, .{}) catch return false;
    return true;
}

/// Whether `text` is exactly one single complete type, which is what a
/// variant may hold.
pub fn isSingleCompleteType(text: []const u8) bool {
    if (text.len == 0 or text.len > max_len) return false;
    const end = completeTypeEnd(text, 0, .{}) catch return false;
    return end == text.len;
}

/// The index one past the single complete type that starts at `start`.
pub fn completeTypeEnd(text: []const u8, start: usize, depth: Depth) Error!usize {
    if (start >= text.len) return error.InvalidSignature;
    const code: Code = @fromBackingInt(text[start]);
    if (code.isBasic() or code == .variant) return start + 1;
    switch (code) {
        .array => {
            if (depth.arrays == max_depth) return error.InvalidSignature;
            const inner: Depth = .{ .arrays = depth.arrays + 1, .structs = depth.structs };
            if (start + 1 < text.len and text[start + 1] == '{') return dictEntryEnd(text, start + 1, inner);
            return completeTypeEnd(text, start + 1, inner);
        },
        .struct_begin => {
            if (depth.structs == max_depth) return error.InvalidSignature;
            const inner: Depth = .{ .arrays = depth.arrays, .structs = depth.structs + 1 };
            var index = start + 1;
            // A struct holds at least one type.
            if (index < text.len and text[index] == ')') return error.InvalidSignature;
            while (index < text.len and text[index] != ')') index = try completeTypeEnd(text, index, inner);
            if (index == text.len) return error.InvalidSignature;
            return index + 1;
        },
        // A dict entry outside an array, a closing bracket with no opening
        // one, or a character that is no type code.
        else => return error.InvalidSignature,
    }
}

/// How deeply the type being read is nested.
pub const Depth = struct {
    arrays: u8 = 0,
    structs: u8 = 0,
};

/// The index one past the dict entry that starts at `start`: a basic key and
/// one single complete type, in curly brackets.
fn dictEntryEnd(text: []const u8, start: usize, depth: Depth) Error!usize {
    if (depth.structs == max_depth) return error.InvalidSignature;
    const inner: Depth = .{ .arrays = depth.arrays, .structs = depth.structs + 1 };
    const key = start + 1;
    if (key >= text.len or !(@as(Code, @fromBackingInt(text[key]))).isBasic()) return error.InvalidSignature;
    const value_end = try completeTypeEnd(text, key + 1, inner);
    if (value_end >= text.len or text[value_end] != '}') return error.InvalidSignature;
    return value_end + 1;
}

const testing = std.testing;

test "the signatures the specification gives as valid" {
    for ([_][]const u8{ "", "i", "ii", "(ii)", "(i(ii))", "ai", "a(ii)", "aai", "a{sv}", "yyyyuua(yv)", "siiva{sv}", "a((so)(so)(so)iiassusau)" }) |text| {
        try testing.expect(isValid(text));
    }
}

test "the signatures the specification rules out" {
    for ([_][]const u8{
        // An array with no element type, and empty or unclosed structs.
        "a",      "()",    "(i",   "i)",
        // The type codes that bindings use and the wire does not.
        "r",      "e",     "m",    "*",
        // A dict entry outside an array, with a container key, with one or
        // three fields.
        "{sv}",   "a{vs}", "a{s}", "a{sss}",
        // A NUL is not a type code.
        "i\x00i",
    }) |text| {
        try testing.expect(!isValid(text));
    }
}

test "nesting stops at 32 arrays and 32 structs" {
    const arrays: [32]u8 = @splat('a');
    try testing.expect(isValid(arrays ++ "i"));
    try testing.expect(!isValid(arrays ++ "ai"));

    const open: [32]u8 = @splat('(');
    const close: [32]u8 = @splat(')');
    try testing.expect(isValid(open ++ "i" ++ close));
    try testing.expect(!isValid("(" ++ open ++ "i" ++ close ++ ")"));
}

test "a signature longer than 255 bytes is invalid" {
    const long: [256]u8 = @splat('i');
    try testing.expect(isValid(long[0..255]));
    try testing.expect(!isValid(&long));
}

test "a variant holds exactly one single complete type" {
    try testing.expect(isSingleCompleteType("i"));
    try testing.expect(isSingleCompleteType("ai"));
    try testing.expect(isSingleCompleteType("(ii)"));
    try testing.expect(!isSingleCompleteType("ii"));
    try testing.expect(!isSingleCompleteType(""));
}

test "alignment follows the summary of marshalling" {
    try testing.expectEqual(1, Code.byte.alignment());
    try testing.expectEqual(4, Code.boolean.alignment());
    try testing.expectEqual(2, Code.int16.alignment());
    try testing.expectEqual(8, Code.double.alignment());
    try testing.expectEqual(4, Code.string.alignment());
    try testing.expectEqual(1, Code.signature.alignment());
    try testing.expectEqual(4, Code.array.alignment());
    try testing.expectEqual(1, Code.variant.alignment());
    try testing.expectEqual(8, Code.struct_begin.alignment());
    try testing.expectEqual(8, Code.dict_entry_begin.alignment());
}
