//! The libraries the core module imports. Every copy of the core gets them
//! here: the one a dependent imports, and the release copy of the benchmark,
//! since a module is compiled in the mode it was made with.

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
