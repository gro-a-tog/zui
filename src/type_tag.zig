//! A type's name at run time, for a header in front of a value whose type
//! its holder cannot name, as `view.Header` and `element_state.Header` are.
//!
//! The name is the address of a byte kept for that type alone. A function
//! pointer cannot serve: a release build folds functions with the same code,
//! such as the `free` of two types of one size, into one. The build runs
//! these tests in the fast mode too, which folds what a debug build keeps apart.

const std = @import("std");

/// The run-time name of a type, which `of` gives. Two tags are equal only
/// when they name one type.
pub const Tag = *const u8;

/// The tag of `T`.
pub fn of(comptime T: type) Tag {
    return &Kept(T).byte;
}

/// The byte whose address names `T`. The container names `T` so that each
/// `T` gets a type of its own; one that names none of its function's
/// parameters is one type for every call.
fn Kept(comptime T: type) type {
    return struct {
        comptime {
            _ = T;
        }

        /// Read by no one. Only its address counts.
        var byte: u8 = 0;
    };
}

test "two types of one size have two tags, and a type has one, in every build" {
    const Whole = struct { count: u32 };
    const Ratio = struct { ratio: f32 };
    const Bare = struct {};
    const Blank = struct {};
    // The tags are read back through a volatile pointer, as a header's are
    // loaded from the heap, so that no build compares them at compile time.
    var tags: [5]Tag = .{ of(Whole), of(Ratio), of(Bare), of(Blank), of(Whole) };
    const kept: *volatile [5]Tag = &tags;
    try std.testing.expect(kept[0] != kept[1]);
    try std.testing.expect(kept[2] != kept[3]);
    try std.testing.expect(kept[0] == kept[4]);
}
