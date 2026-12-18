//! What a player asks of glibc's heap: `trim` gives back to the system
//! the pages that glibc keeps free. The threads of a decoder each take an
//! arena of their own, and when they end, what they freed stays resident
//! in it until something trims it.
//!
//! The declaration follows std/c.zig, which declares `malloc` and `free`
//! and has no `malloc_trim`, and so does the test for glibc, which
//! `std.c.versionCheck` makes. A program linked with another C library, or
//! with none, has no such call, and `trim` gives nothing back there.

const builtin = @import("builtin");

/// Whether the program's C library is glibc, which `trim` asks.
pub const is_linked = builtin.link_libc and builtin.target.isGnuLibC();

extern "c" fn malloc_trim(pad: usize) c_int;

/// Gives back to the system each page that holds only free memory, in
/// every arena, and the free top of the main arena. The top of another
/// arena stays, as glibc keeps it. Returns whether it gave any page back.
pub fn trim() bool {
    return if (is_linked) malloc_trim(0) != 0 else false;
}
