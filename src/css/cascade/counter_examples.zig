//! Counters, list items and their markers, and `attr()` in `content`, as
//! a window with a sheet read at run time shows them: each test drives the
//! real pipeline through `testing.Window` and reads the texts that
//! generated boxes show.

test {
    _ = @import("../lists.zig");
}
