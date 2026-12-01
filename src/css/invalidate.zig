//! Invalidation: which elements a change can restyle, so that a window
//! matches and restyles only those, with no body run.
//!
//! `Sets` builds from a sheet's `match.Index`, for each class, id,
//! attribute, tag, declared state and user action pseudo-class, where a
//! change of it on an element reaches, as Blink's invalidation sets do.
//! `cascade.Styles` applies them: to what the pointer and the keyboard
//! change, which runs no body, and to what a body that ran changed in the
//! elements it declares, which reaches the views it mounts whose bodies did
//! not run.

pub const Declared = @import("invalidate/Declared.zig");
pub const looks = @import("invalidate/looks.zig");
pub const Seen = @import("invalidate/Seen.zig");
pub const Sets = @import("invalidate/Sets.zig");

test {
    _ = Declared;
    _ = looks;
    _ = Seen;
    _ = Sets;
    _ = @import("invalidate/bodies.zig");
    _ = @import("invalidate/frames.zig");
    _ = @import("invalidate/time.zig");
}
