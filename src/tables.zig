//! The root of a program of its own for the tests that go through a whole
//! table: every line of a file of Unicode's, or every pixel of a picture.
//! `tables` of `build/tests.zig` says how it is built.

test {
    _ = @import("space/scenes.zig");
    _ = @import("text/bidi/tables.zig");
}
