//! The build steps of zui's icons: SVG turned into TinyVG at build time.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    _ = b;
    _ = zui;
    _ = test_step;
}
