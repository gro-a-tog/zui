//! The native backend on Linux: Wayland windows, a Vulkan renderer, and text
//! through Fontconfig, HarfBuzz and FreeType. An app names it once:
//!
//!     const Native = @import("native");
//!     var app: zui.App(Native) = try .init(gpa, io, .{ .app_id = "dev.example" });
//!
//! It is a module of its own so that the core links nothing. A program that
//! imports it links libc, wayland-client, xkbcommon, Vulkan and the three
//! text libraries.
//!
//! A struct of nothing but declarations that the core checks at compile
//! time, as std/start.zig checks the root file of a program.

const zui = @import("zui");

pub const Platform = @import("Platform.zig");
// The annotations are for the linter. It looks a named import up among the
// imports of the program's root module, finds neither of these there, and
// would take each for a value that wants a snake_case name.
pub const Renderer: type = @import("vulkan");
pub const Text: type = @import("text");

comptime {
    zui.backend.check(@This());
}

test {
    _ = Platform;
}
