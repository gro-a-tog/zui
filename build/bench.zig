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
    const native = @import("native.zig").module(b, zui);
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

    // The window of the small grid that changes a cell at each click,
    // whose latency `bench/latency.py` times beside gpui's.
    const click = b.addExecutable(.{
        .name = "bench-window-click",
        .root_module = b.createModule(.{
            .root_source_file = b.path("bench/zui/click.zig"),
            .target = zui.resolved_target.?,
            .optimize = zui.optimize.?,
            .imports = &.{
                .{ .name = "zui", .module = zui },
                .{ .name = "native", .module = native },
            },
        }),
    });
    b.step("bench-window-click", "Build the window of the small grid that changes a cell at each click into zig-out/bin, which bench/latency.py builds with -Doptimize=fast").dependOn(&b.addInstallArtifact(click, .{}).step);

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

/// The step that fails when a scene of the benchmark costs more
/// instructions per frame than its baseline allows, and with `-Dupdate`
/// writes the counts there instead. The baseline is `bench/baseline.zon`,
/// and `bench/baseline-video.zon` in a build with `-Dvideo`: FFmpeg needs
/// libc, and in a program that links libc std takes libc's ways for what
/// it otherwise does itself, which counts more instructions in most scenes
/// though none shows a video (`.audit/probes/video/README.md`). `-Dgains` writes each
/// scene's lower count, the baseline's or the run's, so that recording a
/// gain writes in no cost that crept in under the tolerance beside it. The program measures every
/// scene each time, so its run never comes from the cache, and it holds
/// the build's lock while it runs.
///
/// A project that fetches zui runs this function too, and its copy of zui
/// holds nothing under `bench/`. So the baseline is a file argument, which
/// only the program reads, when the step runs.
fn addCheck(b: *std.Build, exe: *std.Build.Step.Compile) void {
    // `build/video.zig` puts the bindings of FFmpeg among the package's
    // modules only with `-Dvideo`.
    const baseline = if (b.package.modules.get("ffmpeg") != null) "bench/baseline-video.zon" else "bench/baseline.zon";
    const update = b.option(bool, "update", "Make bench-check write the instructions per frame it measured to its baseline, bench/baseline.zon or with -Dvideo bench/baseline-video.zon") orelse false;
    const gains = b.option(bool, "gains", "Make bench-check write to its baseline each scene's lower count, its own or the one it measured") orelse false;
    const run = b.addRunArtifact(exe);
    run.addArg("check");
    run.addFileArg(b.path(baseline));
    run.stdio = .inherit;
    const step = b.step("bench-check", "Fail when a scene of the benchmark costs more instructions per frame than bench/baseline.zon allows, or with -Dvideo bench/baseline-video.zon");
    if (update or gains) {
        // The way std's build writes a generated file back into the source
        // tree, as `std/Build/Step/UpdateSourceFiles.zig` describes.
        const measured = run.addOutputFileArg("baseline.zon");
        run.addArg(if (update) "all" else "gains");
        const write = b.addUpdateSourceFiles();
        write.addCopyFileToSource(measured, baseline);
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
