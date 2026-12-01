//! zui is a GPU-accelerated user interface library.
//!
//! `docs/design.md` has the shape. These modules are the contracts that the
//! parts of zui meet at: the scene a renderer draws, the events a platform
//! reports, the text stack, the backend seams, and the tape and style that
//! layout reads.

const std = @import("std");

pub const geometry = @import("geometry.zig");
pub const style = @import("style.zig");
pub const Tape = @import("Tape.zig");
pub const scene = @import("scene.zig");
pub const software = @import("software/root.zig");
pub const testing = @import("testing.zig");
pub const text = @import("text.zig");
pub const input = @import("input.zig");
pub const layout = @import("layout.zig");
pub const backend = @import("backend.zig");
pub const Ui = @import("Ui.zig");
pub const view = @import("view.zig");
pub const Window = @import("Window.zig").Window;

test {
    std.testing.refAllDecls(@This());
    _ = @import("text/line_break.zig");
}
