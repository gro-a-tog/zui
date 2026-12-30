//! Which elements a change can restyle, so a window restyles only those and
//! runs no body. `Sets` holds, for each class, id, attribute, tag and state
//! in a sheet's `match.Index`, the elements a change of it reaches, as
//! Blink's invalidation sets do.

pub const Declared = @import("invalidate/Declared.zig");
pub const looks = @import("invalidate/looks.zig");
pub const Outside = @import("invalidate/Outside.zig");
pub const Seen = @import("invalidate/Seen.zig");
pub const Sets = @import("invalidate/Sets.zig");

test {
    _ = Declared;
    _ = looks;
    _ = Seen;
    _ = Sets;
    _ = @import("invalidate/bodies.zig");
    _ = @import("invalidate/frames.zig");
    _ = @import("invalidate/restyle_test.zig");
    _ = @import("invalidate/time.zig");
}
