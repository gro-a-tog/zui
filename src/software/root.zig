//! Drawing on the CPU. `Renderer` draws a scene into an image of its own,
//! with no GPU and no window. `zui.image` saves such an image as a PNG.

pub const Renderer = @import("Renderer.zig");

test {
    _ = Renderer;
}
