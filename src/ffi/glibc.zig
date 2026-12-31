//! What zui asks of glibc's heap: `trim` gives back the pages glibc keeps
//! free, which the threads of a decoder and of a driver's compiler leave
//! resident in their arenas. std/c.zig has no `malloc_trim`, so it is
//! declared here, and with another C library or none `trim` gives nothing
//! back.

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
