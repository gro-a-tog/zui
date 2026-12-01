//! The build steps of the Vulkan renderer: the module, its shaders, and the
//! tests and the demo that need a GPU.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // These tests need a GPU, so they have a step of their own.
    _ = test_step;
    const target = zui.resolved_target.?;
    const optimize = zui.optimize.?;

    // Raw Vulkan, for `src/backend/vulkan/ffi/` only.
    const translate = b.addTranslateC(.{
        .root_source_file = b.path("src/backend/vulkan/ffi/vulkan.h"),
        .target = target,
        .optimize = optimize,
    });
    translate.linkSystemLibrary("vulkan", .{});

    const renderer = b.addModule("vulkan", .{
        .root_source_file = b.path("src/backend/vulkan/Renderer.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "vulkan_c", .module = translate.createModule() },
        },
    });
    const glslc = b.findProgramLazy(.{ .names = &.{"glslc"} });
    for ([_][]const u8{ "record.vert", "record.frag" }) |name| {
        renderer.addAnonymousImport(b.fmt("{s}.spv", .{name}), .{
            .root_source_file = compileShader(b, glslc, b.fmt("src/backend/vulkan/shaders/{s}", .{name})),
        });
    }

    const tests = b.addTest(.{ .name = "vulkan", .root_module = renderer });
    const run_tests = b.addRunArtifact(tests);
    // The result depends on the driver, which no cache key covers.
    run_tests.has_side_effects = true;
    b.step("test-vulkan", "Run the Vulkan renderer's tests, which need a GPU").dependOn(&run_tests.step);
}

/// Compiles one GLSL shader to SPIR-V with the system's `glslc`. The depfile
/// makes a change to a file the shader includes compile it again.
fn compileShader(b: *std.Build, glslc: std.Build.LazyPath, source: []const u8) std.Build.LazyPath {
    const run = b.addRunFile(glslc);
    run.addArgs(&.{ "--target-env=vulkan1.3", "-O" });
    run.addFileArg(b.path(source));
    run.addArgs(&.{ "-MD", "-MF" });
    _ = run.addDepFileOutputArg2("shader.d", .{});
    run.addArg("-o");
    return run.addOutputFileArg2(b.fmt("{s}.spv", .{std.Io.Dir.path.basename(source)}), .{});
}
