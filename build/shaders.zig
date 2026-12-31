//! Build steps for the shaders that draw a `scene.Record`, in
//! `src/backend/vulkan/shaders/`. GLSL compiles to SPIR-V with the glslang
//! of the `glslang_zig` package, so the build needs no shader tool of the
//! system. `test-shaders` draws records with the GLSL pair and the Zig shader
//! on a GPU and checks pixels, so it stays out of the shared `test` step.
//! That step counts what a driver compiles of each shader.

const std = @import("std");
const Translator = @import("translate_c").Translator;

const directory = "src/backend/vulkan/shaders/";

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    const target = zui.resolved_target.?;
    const optimize = zui.optimize.?;

    const vulkan_c: Translator = .init(b, b.dependency("translate_c", .{}), .{
        .c_source_file = b.path(directory ++ "harness/vulkan.h"),
        .target = target,
        .optimize = optimize,
        // Fields start from zero, so that a struct can be made with `.{}`.
        .default_init = true,
        .link_system_libs = &.{.{ .name = "vulkan" }},
    });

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
            .{ .name = "vulkan_c", .module = vulkan_c.mod },
            .{ .name = "build_options", .module = options.createModule() },
        },
    });
    for ([_][]const u8{ "record.vert", "record.frag" }) |source| {
        tests_module.addAnonymousImport(b.fmt("{s}.spv", .{source}), .{ .root_source_file = compileGlsl(b, source) });
    }

    tests_module.addAnonymousImport("record.zig.spv", .{ .root_source_file = compileZig(b).getEmittedBin() });

    const tests = b.addTest(.{ .name = "shaders", .root_module = tests_module });
    const run = @import("tests.zig").run(b, tests);
    // The tests save images under a path that starts at the build root.
    run.setCwd(b.path("."));
    b.step("test-shaders", "Draw records with the shaders on a GPU and check pixels").dependOn(&run.step);

    const size_module = b.createModule(.{
        .root_source_file = b.path(directory ++ "size_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    for ([_][]const u8{ "record.vert", "record.frag", "video.vert", "video.frag" }) |source| {
        size_module.addAnonymousImport(b.fmt("{s}.spv", .{source}), .{ .root_source_file = compileGlsl(b, source) });
    }
    const size_tests = b.addTest(.{ .name = "shader-size", .root_module = size_module });
    test_step.dependOn(&@import("tests.zig").run(b, size_tests).step);
}

/// Returns the SPIR-V of one GLSL shader in the shader directory, compiled
/// for Vulkan 1.3. glslang takes the stage from the extension of `source`.
/// Every call with the same `source` returns the same file, which a project
/// that depends on zui finds under the name of `source` with `.spv` added.
pub fn compileGlsl(b: *std.Build, source: []const u8) std.Build.LazyPath {
    const name = b.fmt("{s}.spv", .{source});
    if (b.package.named_lazy_paths.get(name)) |compiled| return compiled;

    // glslang runs while zui builds, so it is built for the machine that
    // builds and in one mode, whatever zui is built for. Its SPIR-V optimizer
    // stays out: it doubles the time glslang takes to build, and a driver
    // optimizes the SPIR-V it is given anyway.
    const glslang = b.dependency("glslang_zig", .{
        .target = b.graph.host,
        .optimize = .debug,
        .@"enable-opt" = false,
    });
    const run = b.addRunArtifact(glslang.artifact("glslangValidator"));
    run.addArgs(&.{ "-V", "--target-env", "vulkan1.3", "--quiet" });
    // glslang reports errors and warnings on stdout, and the build shows a
    // step's stdout only when it differs from what the step expects.
    run.expectStdOutEqual("");
    // The depfile makes a change to a file the shader includes compile it
    // again.
    run.addArg("--depfile");
    _ = run.addDepFileOutputArg2("shader.d", .{});
    run.addArg("-o");
    const compiled = run.addOutputFileArg2(name, .{});
    run.addFileArg(b.path(b.fmt("{s}{s}", .{ directory, source })));
    b.addNamedLazyPath(name, compiled);
    return compiled;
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
