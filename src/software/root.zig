//! Drawing on the CPU. `Renderer` draws a scene into an image of its own,
//! with no GPU and no window. `zui.image` saves such an image as a PNG.

pub const Renderer = @import("Renderer.zig");

test {
    _ = @import("ClipCoverage.zig");
    _ = Renderer;
    _ = @import("effects.zig");
    _ = @import("group_test.zig");
    _ = @import("hidden_test.zig");
    _ = @import("paint_test.zig");
}
