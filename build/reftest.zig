//! The build steps of the reference tests: zui's rendering of a layout set
//! beside WebKitGTK's rendering of the same HTML and CSS.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    _ = b;
    _ = zui;
    _ = test_step;
}
