const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    const target = zui.resolved_target.?;

    // A module is compiled in the mode it was made with, whatever imports
    // it. The benchmark measures a release build, so it takes a copy of zui
    // in that mode and not the one the rest of the build uses.
    const zui_fast = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = .fast,
    });
    @import("core.zig").addImports(b, zui_fast);
    const exe = b.addExecutable(.{
        .name = "zui-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/zui/main.zig"),
            .target = target,
            .optimize = .fast,
            .imports = &.{.{ .name = "zui", .module = zui_fast }},
        }),
    });
    const bench_step = b.step("bench", "Build the benchmark program in release mode");
    bench_step.dependOn(&b.addInstallArtifact(exe, .{}).step);

    const tests = b.addTest(.{
        .name = "zui-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/zui/main.zig"),
            .target = target,
            .optimize = zui.optimize.?,
            .imports = &.{.{ .name = "zui", .module = zui }},
        }),
    });
    test_step.dependOn(&b.addRunArtifact(tests).step);
}
