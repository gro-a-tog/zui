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

    addCheck(b, exe);

    const tests = b.addTest(.{
        .name = "zui-bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/zui/main.zig"),
            .target = target,
            .optimize = zui.optimize.?,
            .imports = &.{.{ .name = "zui", .module = zui }},
        }),
    });
    test_step.dependOn(&@import("tests.zig").run(b, tests).step);

    addTextExample(b, zui);
    addWindows(b, zui, test_step);
}

/// The scenes that the web pages of `bench/run-web.sh` show at start-up,
/// each a window program of its own: the step that builds it, which is also
/// the program's name, and the scene `bench/zui/window.zig` shows.
const windows = [_]struct { step: []const u8, scene: []const u8 }{
    .{ .step = "bench-window-grid-small", .scene = "grid_small" },
    .{ .step = "bench-window-grid-large", .scene = "grid_large" },
    .{ .step = "bench-window-table", .scene = "table" },
};

/// The programs that open a window of one scene each on the native backend,
/// which `bench/run-web.sh` builds with -Doptimize=fast, and the tests of
/// the files they share, which open no window.
fn addWindows(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    const native = nativeBackend(b, zui);
    for (windows) |window| {
        const options = b.addOptions();
        options.addOption([]const u8, "scene", window.scene);
        const exe = b.addExecutable(.{
            .name = window.step,
            .root_module = b.createModule(.{
                .root_source_file = b.path("bench/zui/window.zig"),
                .target = zui.resolved_target.?,
                .optimize = zui.optimize.?,
                .imports = &.{
                    .{ .name = "zui", .module = zui },
                    .{ .name = "native", .module = native },
                    .{ .name = "build_options", .module = options.createModule() },
                },
            }),
        });
        const description = b.fmt("Build the window of the benchmark's scene {s} into zig-out/bin, which a measurement builds with -Doptimize=fast", .{window.scene});
        b.step(window.step, description).dependOn(&b.addInstallArtifact(exe, .{}).step);
    }

    for ([_][]const u8{ "fit", "Report" }) |name| {
        const tests = b.addTest(.{
            .name = b.fmt("zui-bench-{s}", .{name}),
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("bench/zui/{s}.zig", .{name})),
                .target = zui.resolved_target.?,
                .optimize = zui.optimize.?,
                .imports = &.{.{ .name = "zui", .module = zui }},
            }),
        });
        test_step.dependOn(&@import("tests.zig").run(b, tests).step);
    }
}

/// The native backend, made of the modules `build/native.zig` makes it of.
/// `build.zig` runs this file before `build/vulkan.zig`, which adds the
/// renderer module that `native.module` looks up, so this makes a renderer
/// module of its own from the same files, the way `build/vulkan.zig` does,
/// and the screen reader's modules the way `build/native.zig` does. Once
/// `build/vulkan.zig` makes its module through a function that returns the
/// same one on every call, as `build/wayland.zig` does, this can call
/// `native.module` instead.
fn nativeBackend(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    const target = zui.resolved_target.?;
    const optimize = zui.optimize.?;
    const translate = b.addTranslateC(.{
        .root_source_file = b.path("src/backend/vulkan/ffi/vulkan.h"),
        .target = target,
        .optimize = optimize,
    });
    translate.linkSystemLibrary("vulkan", .{});
    const renderer = b.createModule(.{
        .root_source_file = b.path("src/backend/vulkan/Renderer.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "vulkan_c", .module = translate.createModule() },
        },
    });
    for ([_][]const u8{ "record.vert", "record.frag" }) |name| {
        renderer.addAnonymousImport(b.fmt("{s}.spv", .{name}), .{
            .root_source_file = @import("shaders.zig").compileGlsl(b, name),
        });
    }
    const bus = b.createModule(.{
        .root_source_file = b.path("src/backend/linux/dbus/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const provider = b.createModule(.{
        .root_source_file = b.path("src/backend/linux/atspi/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "dbus", .module = bus },
        },
    });
    return b.createModule(.{
        .root_source_file = b.path("src/backend/native/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "wayland", .module = @import("wayland.zig").module(b, zui) },
            .{ .name = "vulkan", .module = renderer },
            .{ .name = "text", .module = @import("text.zig").module(b, zui) },
            .{ .name = "atspi", .module = provider },
        },
    });
}

/// The step that fails when a scene of the benchmark costs more
/// instructions per frame than `bench/baseline.zon` allows, and with
/// `-Dupdate` writes the counts there instead. The program measures every
/// scene each time, so its run never comes from the cache, and it holds
/// the build's lock while it runs.
///
/// A project that fetches zui runs this function too, and its copy of zui
/// holds nothing under `bench/`. So the baseline is a file argument, which
/// only the program reads, when the step runs.
fn addCheck(b: *std.Build, exe: *std.Build.Step.Compile) void {
    const update = b.option(bool, "update", "Make bench-check write the instructions per frame it measured to bench/baseline.zon") orelse false;
    const run = b.addRunArtifact(exe);
    run.addArg("check");
    run.addFileArg(b.path("bench/baseline.zon"));
    run.stdio = .inherit;
    const step = b.step("bench-check", "Fail when a scene of the benchmark costs more instructions per frame than bench/baseline.zon allows");
    if (update) {
        // The way std's build writes a generated file back into the source
        // tree, as `std/Build/Step/UpdateSourceFiles.zig` describes.
        const measured = run.addOutputFileArg("baseline.zon");
        const write = b.addUpdateSourceFiles();
        write.addCopyFileToSource(measured, "bench/baseline.zon");
        step.dependOn(&write.step);
    } else {
        step.dependOn(&run.step);
    }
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
