//! The build steps of image decoding, which zui takes from zigimg.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // The tests of `zui.image` are tests of the core, which the shared step
    // already runs.
    _ = test_step;
    const target = zui.resolved_target.?;
    const optimize = zui.optimize.?;

    const example = b.addExecutable(.{
        .name = "software-example",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/software/example.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zui", .module = zui }},
        }),
    });
    const example_step = b.step("software-example", "Build the program that draws a frame on the CPU and saves it as a PNG");
    example_step.dependOn(&b.addInstallArtifact(example, .{}).step);
}

/// Gives `zui`, a copy of the core module, its `zigimg` import. `core.zig`
/// calls this for every copy.
pub fn import(b: *std.Build, zui: *std.Build.Module) void {
    const zigimg = b.dependency("zigimg", .{ .target = zui.resolved_target.?, .optimize = zui.optimize.? });
    zui.addImport("zigimg", zigimg.module("zigimg"));
}
