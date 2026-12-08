//! The frame pipeline with no display: a backend whose renderer keeps the
//! scene it was handed and whose text stack needs no font, so that a test or
//! a benchmark runs the frame a real window runs and then reads what a
//! renderer would draw.

const std = @import("std");
const backend = @import("backend.zig");

pub const Backend = struct {
    pub const Platform = @import("testing/Platform.zig");
    pub const Renderer = @import("testing/Renderer.zig");
    pub const Text = @import("testing/Text.zig");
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
    std.testing.refAllDecls(Backend.Platform);
    std.testing.refAllDecls(Backend.Renderer);
}

test {
    // The harness's own tests run only when its file is imported from a
    // test, as std's files import theirs. A test that names the type alone
    // leaves them out.
    _ = @import("testing/Harness.zig");
    _ = @import("testing/allocation_failures.zig");
    _ = random_trees;
    _ = schedule;
}
