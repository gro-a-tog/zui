//! The build steps of the Vulkan renderer: the module, its shaders, and the
//! tests and the demo that need a GPU.

const std = @import("std");
const Translator = @import("translate_c").Translator;

/// `filters` are those of `-Dtest-filter`, which `test-vulkan` takes as well.
pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step, filters: []const []const u8) void {
    // These tests need a GPU, so they have a step of their own.
    _ = test_step;
    const target = zui.resolved_target.?;
    const optimize = zui.optimize.?;

    const renderer = module(b, zui);
    const imports = [_]std.Build.Module.Import{
        .{ .name = "zui", .module = zui },
        .{ .name = "vulkan_c", .module = renderer.import_table.get("vulkan_c").? },
    };

    // The tests are the renderer again, as a module of their own, so that
    // the module a project imports carries nothing that only they need.
    const options = b.addOptions();
    options.addOption([]const u8, "images_dir", b.option(
        []const u8,
        "vulkan-images",
        "Where test-vulkan saves what it compared, from the build root (default: .verify/vulkan)",
    ) orelse ".verify/vulkan");
    const tests_module = b.createModule(.{
        .root_source_file = b.path("src/backend/vulkan/Renderer.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &imports,
    });
    tests_module.addImport("build_options", options.createModule());
    // The tests of a window open one with the Wayland platform.
    tests_module.addImport("wayland", @import("wayland.zig").module(b, zui));
    addShaders(b, tests_module);

    const gpu_step = b.step("test-vulkan", "Run the Vulkan renderer's tests, or those that match -Dtest-filter, which need a GPU");
    for (@import("tests.zig").runSplit(b, .{ .name = "vulkan", .root_module = tests_module, .filters = filters, .count = 4 })) |run_tests| {
        // The tests save a report under a path that starts at the build root.
        run_tests.setCwd(b.path("."));
        gpu_step.dependOn(&run_tests.step);
    }

    // The same tests, only those whose name says the GPU has no room.
    const room_tests = b.addTest(.{ .name = "vulkan-room", .root_module = tests_module, .filters = &.{"room"} });
    const run_room_tests = @import("tests.zig").run(b, room_tests);
    run_room_tests.setCwd(b.path("."));
    const room_step = b.step("test-gpu-room", "Run the Vulkan renderer's tests of a GPU with no room, which need a GPU");
    room_step.dependOn(&run_room_tests.step);

    // The tests of many renderers on one context run in a process of their
    // own. The driver stays loaded while any instance lives, and the other
    // tests keep one alive, which would hide a renderer that loads the
    // driver for itself.
    const context_tests = b.addTest(.{ .name = "vulkan-context", .filters = filters, .root_module = b.createModule(.{
        .root_source_file = b.path("src/backend/vulkan/context_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "vulkan", .module = renderer },
        },
    }) });
    const run_context_tests = @import("tests.zig").run(b, context_tests);
    gpu_step.dependOn(&run_context_tests.step);

    // The demo draws into a file, or into a window of the Wayland platform.
    const demo = b.createModule(.{
        .root_source_file = b.path("src/backend/vulkan/demo/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "vulkan", .module = renderer },
            .{ .name = "wayland", .module = @import("wayland.zig").module(b, zui) },
        },
    });
    const demo_exe = b.addExecutable(.{ .name = "vulkan-demo", .root_module = demo });
    b.step("vulkan-demo", "Build the Vulkan renderer's demo into zig-out/bin").dependOn(&b.addInstallArtifact(demo_exe, .{}).step);

    // The benchmark draws the core benchmark's grid, so it takes that
    // program's scene as a module. It times the build's mode, so a
    // measurement passes -Doptimize=fast.
    const grid = b.createModule(.{
        .root_source_file = b.path("bench/zui/grid.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zui", .module = zui }},
    });
    const bench = b.createModule(.{
        .root_source_file = b.path("src/backend/vulkan/bench.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "vulkan", .module = renderer },
            .{ .name = "grid", .module = grid },
        },
    });
    const bench_exe = b.addExecutable(.{ .name = "vulkan-bench", .root_module = bench });
    b.step("vulkan-bench", "Build the program that times the Vulkan renderer's draw into zig-out/bin").dependOn(&b.addInstallArtifact(bench_exe, .{}).step);
}

/// Returns the module whose root is `src/backend/vulkan/Renderer.zig`, the
/// renderer of the native backend, with the SPIR-V of its shaders and raw
/// Vulkan under the name `vulkan_c`, for `src/backend/vulkan/ffi/` only. A
/// compilation that includes it links libc and Vulkan. Every call returns
/// the same module, which a project that depends on zui finds under the
/// name `vulkan`.
pub fn module(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    if (b.package.modules.get("vulkan")) |renderer| return renderer;
    const target = zui.resolved_target orelse b.graph.host;
    const optimize = zui.optimize orelse .debug;
    const translated: Translator = .init(b, b.dependency("translate_c", .{}), .{
        .c_source_file = b.path("src/backend/vulkan/ffi/vulkan.h"),
        .target = target,
        .optimize = optimize,
        // Fields start from zero, so that a struct can be made with `.{}`.
        .default_init = true,
        .link_system_libs = &.{.{ .name = "vulkan" }},
    });
    const renderer = b.addModule("vulkan", .{
        .root_source_file = b.path("src/backend/vulkan/Renderer.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "vulkan_c", .module = translated.mod },
        },
    });
    addShaders(b, renderer);
    return renderer;
}

/// Gives `renderer` the SPIR-V of the record shader, under the names
/// `Renderer.zig` embeds.
fn addShaders(b: *std.Build, renderer: *std.Build.Module) void {
    for ([_][]const u8{ "record.vert", "record.frag" }) |name| {
        renderer.addAnonymousImport(b.fmt("{s}.spv", .{name}), .{
            .root_source_file = @import("shaders.zig").compileGlsl(b, name),
        });
    }
    @import("video.zig").addShaders(b, renderer);
}
