//! The libraries the core module imports.
//!
//! The build makes more than one copy of the core: the one a dependent
//! project imports, and a release copy for the benchmark, since a module is
//! compiled in the mode it was made with. Every copy gets its imports here,
//! so a library the core gains reaches all of them.

const std = @import("std");

/// Gives `zui`, a copy of the core module, every library the core imports,
/// each built for that copy's target and mode. std.Build refuses one
/// package configured two ways in one namespace, so each copy takes its
/// libraries from a namespace of its own, as `std.Build.createNamespace`
/// says a build for another target does.
pub fn addImports(b: *std.Build, zui: *std.Build.Module) void {
    const copy = b.createNamespace();
    @import("debug.zig").import(copy, zui);
    @import("hyphenation.zig").import(copy, zui);
    @import("icons.zig").import(copy, zui);
    @import("image.zig").import(copy, zui);
    @import("tracy.zig").import(copy, zui);
    @import("unicode.zig").import(copy, zui);
    @import("video.zig").import(copy, zui);
}
