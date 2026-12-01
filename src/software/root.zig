//! Drawing on the CPU. `Renderer` draws a scene into an image of its own,
//! with no GPU and no window, and `png` saves such an image as a file that
//! opens anywhere.

pub const Renderer = @import("Renderer.zig");
pub const png = @import("png.zig");

test {
    _ = Renderer;
    _ = png;
}
