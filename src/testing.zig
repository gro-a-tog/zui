//! The frame pipeline with no display: a renderer that keeps the scene it is
//! handed and a text stack that needs no font. A test or a benchmark runs a
//! real window's frame on it and reads what a renderer would draw.

const std = @import("std");
const backend = @import("backend.zig");

pub const Backend = struct {
    pub const Platform = @import("testing/Platform.zig");
    pub const Renderer = @import("testing/Renderer.zig");
    pub const Text = @import("testing/Text.zig");
};

/// The testing platform for an app whose elements show in pop-up windows.
pub const PopupPlatform = @import("testing/PopupPlatform.zig");

/// The testing backend with fallback faces, named families and a shade for
/// each glyph.
pub const FallbackBackend = struct {
    pub const Platform = Backend.Platform;
    pub const Renderer = Backend.Renderer;
    pub const Text = @import("testing/FallbackText.zig");
};

/// A window on the testing backend.
pub const Window = @import("Window.zig").Window(Backend);

/// Drives windows on the testing backend as a user does.
pub const Harness = @import("testing/Harness.zig");

/// Checks that every allocation of a frame can fail, as
/// `std.testing.checkAllAllocationFailures` checks a function.
pub const checkFrameAllocationFailures = @import("testing/allocation_failures.zig").checkFrame;

/// Runs a window's tasks, wakes, timers and frames in an order a seed
/// picks, and `checkSeeds` runs a test under many seeds.
pub const schedule = @import("testing/schedule.zig");

/// Random trees, sheets and edits that a window applies frame by frame and
/// a fresh window builds at once, which must show the same.
pub const random_trees = @import("testing/random_trees.zig");

test Backend {
    comptime backend.check(Backend);
    comptime backend.check(FallbackBackend);
    comptime std.safety.assert(backend.hasPopups(PopupPlatform));
    std.testing.refAllDecls(Backend.Platform);
    std.testing.refAllDecls(Backend.Renderer);
}

test {
    // Naming only the type would leave the harness's own tests out.
    _ = @import("testing/Harness.zig");
    _ = @import("testing/Renderer.zig");
    _ = @import("testing/allocation_failures.zig");
    _ = random_trees;
    _ = schedule;
}
