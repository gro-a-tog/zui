//! The libraries the core module imports.
//!
//! The build makes more than one copy of the core: the one a dependent
//! project imports, and a release copy for the benchmark, since a module is
//! compiled in the mode it was made with. Every copy gets its imports here,
//! so a library the core gains reaches all of them.

const std = @import("std");

/// Gives `zui`, a copy of the core module, every library the core imports,
/// each built for that copy's target and mode.
pub fn addImports(b: *std.Build, zui: *std.Build.Module) void {
    @import("debug.zig").import(b, zui);
    @import("icons.zig").import(b, zui);
    @import("image.zig").import(b, zui);
    @import("tracy.zig").import(b, zui);
    @import("unicode.zig").import(b, zui);
}
