//! Anchored elements and the top layer: an element placed beside another
//! once layout has placed both, which draws above every view, takes the
//! pointer before anything else, and closes on a press outside it or on the
//! action `dismiss`.
//!
//! A body declares one with `.position = .{ .anchored = ... }` on its
//! `Box`. `anchor` finds where it goes, src/layout/position.zig lays it out
//! and paints it into a run of its own, `Layer` keeps a window's open ones
//! and composes their runs over everything, and src/hit.zig and
//! src/focus.zig give them the pointer and the keyboard first.

const std = @import("std");

pub const Layer = @import("Layer.zig");

pub const Popups = @import("popups.zig").Popups;

pub const anchor = @import("anchor.zig");

pub const tooltip = @import("tooltip.zig");

test {
    std.testing.refAllDecls(@This());
    _ = @import("popup_test.zig");
}
