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

    addTextExample(b, zui);
}

/// The program that draws a frame of text on the CPU and saves it as a PNG.
/// It is the text lane's, and lives here because this is that lane's file
/// under build/. It shows on the testing backend what the `text` variant of
/// the benchmark draws.
fn addTextExample(b: *std.Build, zui: *std.Build.Module) void {
    const example = b.addExecutable(.{
        .name = "text-example",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/text/example.zig"),
            .target = zui.resolved_target.?,
            .optimize = zui.optimize.?,
            .imports = &.{.{ .name = "zui", .module = zui }},
        }),
    });
    const step = b.step("text-example", "Build the program that draws a frame of text on the CPU and saves it as a PNG");
    step.dependOn(&b.addInstallArtifact(example, .{}).step);
}
