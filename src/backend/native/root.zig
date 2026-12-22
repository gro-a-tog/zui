//! The native backend on Linux: Wayland windows, a Vulkan renderer, text
//! through Fontconfig, HarfBuzz and FreeType, and an AT-SPI2 screen reader
//! provider. An app names it once:
//!
//!     const Native = @import("native");
//!     var app: zui.App(Native) = try .init(gpa, io, .{ .app_id = "dev.example" });
//!
//! It is a module of its own so that the core links nothing. A program that
//! imports it links libc, wayland-client, xkbcommon, Vulkan and the three text
//! libraries.

const zui = @import("zui");

pub const Platform = @import("Platform.zig");
/// Vulkan, with a window's first frames drawn on the CPU while the GPU's
/// driver loads.
pub const Renderer = @import("Renderer.zig");
// The linter does not find this named import among the root module's
// imports, and would take it for a value that wants a snake_case name.
pub const Text: type = @import("text");
/// Every window of an app is a frame of one application that a screen
/// reader finds. While no tool listens, the provider costs one idle
/// connection and one sleeping task for the whole app.
pub const Accessibility: type = @import("atspi").Provider;
/// The XDG desktop portal: the user's color scheme, accent color, contrast
/// and wish for less motion, file dialogs, and links.
pub const Desktop: type = @import("portal").Desktop;

comptime {
    zui.backend.check(@This());
}

test {
    _ = Platform;
    _ = Renderer;
}

test "a screen reader can read the windows of the native backend" {
    const std = @import("std");
    const Provider = zui.backend.AccessibilityProvider(@This());
    try std.testing.expect(Provider != zui.backend.NullAccessibility);
    try std.testing.expect(Provider == @import("atspi").Provider);
    try std.testing.expect(zui.Window(@This()).AccessibilityContext == @import("atspi").Context);
}
