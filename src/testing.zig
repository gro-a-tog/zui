//! The frame pipeline with no display: a backend whose renderer keeps the
//! scene it was handed, so that a test or a benchmark runs the frame a real
//! window runs and then reads what a renderer would draw.

const std = @import("std");
const backend = @import("backend.zig");

pub const Backend = struct {
    pub const Platform = @import("testing/Platform.zig");
    pub const Renderer = @import("testing/Renderer.zig");
};

/// A window on the testing backend.
pub const Window = @import("Window.zig").Window(Backend);

/// Drives windows on the testing backend as a user does.
pub const Harness = @import("testing/Harness.zig");

test Backend {
    comptime backend.checkPlatform(Backend.Platform);
    comptime backend.checkRenderer(Backend.Renderer);
    std.testing.refAllDecls(Backend.Platform);
    std.testing.refAllDecls(Backend.Renderer);
}

test Harness {
    _ = Harness;
}
