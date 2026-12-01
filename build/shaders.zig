//! Build steps for the shaders that draw a `scene.Record`, which live in
//! `src/backend/vulkan/shaders/`.
//!
//! `test-shaders` compiles the GLSL pair with `glslc` and the Zig shader with
//! the self-hosted SPIR-V backend, draws records with each on a GPU through
//! a small Vulkan host, and checks pixels. It needs `glslc`, a Vulkan device
//! and the validation layer, so it stays out of the shared `test` step.

const std = @import("std");

const directory = "src/backend/vulkan/shaders/";

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    _ = test_step;
    const target = zui.resolved_target.?;
    const optimize = zui.optimize.?;

    const glslc = b.findProgramLazy(.{ .names = &.{"glslc"} });

    const vulkan_c = b.addTranslateC(.{
        .root_source_file = b.path(directory ++ "harness/vulkan.h"),
        .target = target,
        .optimize = optimize,
    });
    vulkan_c.linkSystemLibrary("vulkan", .{});

    const options = b.addOptions();
    options.addOption([]const u8, "images_dir", b.option(
        []const u8,
        "shader-images",
        "Where test-shaders saves what it drew, from the build root (default: .verify/shaders)",
    ) orelse ".verify/shaders");

    const tests_module = b.createModule(.{
        .root_source_file = b.path(directory ++ "test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "vulkan_c", .module = vulkan_c.createModule() },
            .{ .name = "build_options", .module = options.createModule() },
        },
    });
    for ([_][]const u8{ "record.vert", "record.frag" }) |source| {
        const name = b.fmt("{s}.spv", .{source});
        tests_module.addAnonymousImport(name, .{ .root_source_file = compileGlsl(b, glslc, source, name) });
    }

    tests_module.addAnonymousImport("record.zig.spv", .{ .root_source_file = compileZig(b).getEmittedBin() });

    const tests = b.addTest(.{ .name = "shaders", .root_module = tests_module });
    const run = b.addRunArtifact(tests);
    // The tests save images under a path that starts at the build root.
    run.setCwd(b.path("."));
    run.has_side_effects = true;
    b.step("test-shaders", "Draw records with the shaders on a GPU and check pixels").dependOn(&run.step);
}

/// Compiles one GLSL shader to SPIR-V.
fn compileGlsl(b: *std.Build, glslc: std.Build.LazyPath, source: []const u8, output: []const u8) std.Build.LazyPath {
    const run = b.addRunFile(glslc);
    run.addArgs(&.{ "--target-env=vulkan1.2", "-O" });
    run.addFileArg(b.path(b.fmt("{s}{s}", .{ directory, source })));
    run.addArg("-o");
    return run.addOutputFileArg2(output, .{});
}

/// Compiles `record.zig` to one SPIR-V module that holds both stages.
fn compileZig(b: *std.Build) *std.Build.Step.Compile {
    return b.addObject(.{
        .name = "record",
        .root_module = b.createModule(.{
            .root_source_file = b.path(directory ++ "record.zig"),
            // The 32-bit target has logical pointers, which Vulkan takes as
            // they are. The 64-bit one asks a device for 64-bit integers and
            // buffer addresses.
            .target = b.resolveTargetQuery(.{
                .cpu_arch = .spirv32,
                .os_tag = .vulkan,
                .cpu_model = .{ .explicit = &std.Target.spirv.cpu.vulkan_v1_2 },
                // The shader asks an atlas for its size.
                .cpu_features_add = std.Target.spirv.featureSet(&.{.image_query}),
            }),
            .optimize = .fast,
        }),
        // Only the self-hosted backend compiles shader entry points.
        .use_llvm = false,
    });
}
