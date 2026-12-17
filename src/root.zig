//! zui is a GPU-accelerated user interface library.
//!
//! `docs/design.md` has the shape. This module is the core: the frame
//! pipeline from a view's `render` to the scene a renderer draws, and the
//! contracts that a platform, a renderer and a text stack meet it at. It
//! links nothing.
//!
//! The names are in the order `std.zig` keeps: types first, then namespaces,
//! each by the alphabet. A new line goes where the alphabet puts it.

const std = @import("std");

pub const App = @import("app.zig").App;
pub const CustomValues = @import("CustomValues.zig");
pub const Keyboard = @import("Keyboard.zig");
pub const Pointer = @import("Pointer.zig");
pub const Tape = @import("Tape.zig");
pub const TextInput = @import("TextInput.zig");
pub const Ui = @import("Ui.zig");
pub const Window = @import("Window.zig").Window;

pub const accessibility = @import("accessibility.zig");
pub const animation = @import("animation.zig");
pub const autoscroll = @import("autoscroll.zig");
pub const backend = @import("backend.zig");
pub const color = @import("color.zig");
pub const css = @import("css/root.zig");
pub const debug = @import("debug/root.zig");
pub const desktop = @import("desktop.zig");
pub const dialog = @import("dialog.zig");
pub const edit = @import("edit.zig");
pub const element_rect = @import("element_rect.zig");
pub const element_state = @import("element_state.zig");
pub const event_pass = @import("event_pass.zig");
pub const field = @import("field.zig");
pub const float = @import("layout/float.zig");
pub const focus = @import("focus.zig");
pub const geometry = @import("geometry.zig");
pub const grid = @import("layout/grid.zig");
pub const hit = @import("hit.zig");
pub const hud = @import("hud/root.zig");
pub const icon = @import("icon.zig");
pub const image = @import("image.zig");
pub const inherit = @import("inherit.zig");
pub const input = @import("input.zig");
pub const inspect = @import("inspect.zig");
pub const layout = @import("layout.zig");
pub const looks = @import("looks.zig");
pub const measured_list = @import("measured_list.zig");
pub const modal = @import("modal.zig");
pub const motion = @import("motion.zig");
pub const overlay = @import("overlay/root.zig");
pub const paragraph = @import("layout/inline.zig");
pub const path = @import("path.zig");
pub const position = @import("layout/position.zig");
pub const scene = @import("scene.zig");
pub const scroll = @import("scroll.zig");
pub const scrollbar = @import("scrollbar.zig");
pub const selection = @import("selection.zig");
pub const slider = @import("slider.zig");
pub const software = @import("software/root.zig");
pub const space = @import("space.zig");
pub const style = @import("style.zig");
pub const table = @import("layout/table.zig");
pub const testing = @import("testing.zig");
pub const text = @import("text.zig");
pub const theme = @import("theme.zig");
pub const timer = @import("timer.zig");
pub const view_transition = @import("view_transition.zig");
pub const trace = @import("trace.zig");
pub const video = @import("video.zig");
pub const view = @import("view.zig");
pub const visibility = @import("visibility.zig");
pub const windowing = @import("windowing.zig");

test {
    std.testing.refAllDecls(@This());
}
