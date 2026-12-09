//! A type's name at run time, for a header that stands in front of a value
//! whose type the code that holds the header cannot name, as `view.Header`
//! and `element_state.Header` do.
//!
//! The name is the address of a byte kept for that type alone. A function
//! pointer cannot serve, though each type has functions of its own: a
//! release build folds into one the functions whose code is the same, such
//! as the `free` of two types of one size. Both headers once named their
//! type by `header.freeFn == &free`, and a release build then took a view
//! of one type for a view of another (`.audit/probes/inspector/README.md`).
//! A build gives each variable an address of its own, and keeps it so for a
//! variable whose address the program compares.
//!
//! `lint/checks/no-function-identity.sh` refuses a comparison with a
//! function's address, and the build runs this file's tests in the fast
//! mode as well, which folds what a debug build keeps apart.

const std = @import("std");

/// The run-time name of a type, which `of` gives. Two tags are equal only
/// when they name one type.
pub const Tag = *const u8;

/// The tag of `T`.
pub fn of(comptime T: type) Tag {
    return &Kept(T).byte;
}

/// The byte whose address names `T`. The container names `T`, which makes
/// it a type of its own for each `T`: a container that names none of its
/// function's parameters is one type for every call, and its byte would
/// name every type.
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
