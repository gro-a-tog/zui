//! Anchored elements and the top layer: an element placed beside another
//! once layout has placed both, which draws above every view, takes the
//! pointer before anything else, and closes on a press outside it or on the
//! action `dismiss`. A body declares one with `.position = .{ .anchored =
//! ... }` on its `Box`, and `Layer` keeps a window's open ones.

const std = @import("std");

pub const Layer = @import("Layer.zig");

pub const Popups = @import("popups.zig").Popups;

pub const anchor = @import("anchor.zig");

pub const tooltip = @import("tooltip.zig");

test {
    std.testing.refAllDecls(@This());
    _ = @import("last_drawn_test.zig");
    _ = @import("outset_test.zig");
    _ = @import("popup_test.zig");
    _ = @import("under_test.zig");
}
