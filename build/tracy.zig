//! The build steps of profiling: `-Dtracy`, which links Tracy's client into
//! zui, `-Dtrace-marks`, which makes `zui.trace`'s marks print for the
//! probes, Tracy's tools that record and read a capture without the
//! viewer, and the tests of the Vulkan renderer's RenderDoc hook.
//!
//! Tracy comes from upstream at v0.13.1, the release the owner's engine
//! takes, so that one viewer serves both: the forge has no fork of it. It is
//! a lazy dependency that only `-Dtracy` fetches, and a project that fetches
//! zui fetches no Tracy unless it asks. The client goes in as the engine's
//! `build/modules.zig` puts it in: `public/tracy/TracyC.h` translated with
//! translate-c's `Translator`, and `public/TracyClient.cpp` compiled into the
//! module.

const std = @import("std");
const Translator = @import("translate_c").Translator;

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // The tests of `zui.trace` are tests of the core, which the shared step
    // runs. With -Dtracy they run against the client, which listens for a
    // viewer and exits once none comes.
    _ = test_step;
    addTools(b, zui);
    addRenderDocTests(b, zui);
}

/// Gives `zui`, a copy of the core module, its `trace_options`, and with
/// `-Dtracy` Tracy's client. `core.zig` calls this for every copy.
pub fn import(b: *std.Build, zui: *std.Build.Module) void {
    zui.addImport("trace_options", optionsModule(b, zui));
    const client = b.package.modules.get("tracy_c") orelse return;
    const tracy = b.dependencyLazy("tracy", .{}) catch return;
    zui.addImport("tracy_c", client);
    // Unlike the engine's, the client samples no hardware counters. Tracy
    // takes the CPU's counters of instructions, cycles, caches and branches
    // for the whole process from its start, and the benchmark counts
    // instructions with the same counters, which then read short.
    zui.addCSourceFile(.{
        .file = tracy.path("public/TracyClient.cpp"),
        .flags = &.{ "-DTRACY_ENABLE", "-DTRACY_NO_SAMPLE_RETIREMENT", "-DTRACY_NO_SAMPLE_CACHE", "-DTRACY_NO_SAMPLE_BRANCH" },
        .language = .cpp,
    });
    zui.link_libc = true;
    zui.link_libcpp = true;
}

/// Returns the module of the two options, which every copy of the core
/// shares, as `native.zig` returns one native backend for every call. The
/// first call declares the options, and with `-Dtracy` also makes Tracy's
/// translated header, under the name `tracy_c`.
fn optionsModule(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    if (b.package.modules.get("trace_options")) |made| return made;
    const tracy = b.option(bool, "tracy", "Link Tracy's profiler client into zui, for the viewer of Tracy 0.13.1 (see src/trace.zig)") orelse false;
    const marks = b.option(bool, "trace-marks", "Make each mark of zui.trace write a line such as `zui-stage <name> <ns>` to stderr, for the probes under .audit/probes/") orelse false;
    const options = b.addOptions();
    options.addOption(bool, "tracy", tracy);
    options.addOption(bool, "marks", marks);
    const module = options.createModule();
    b.package.modules.put(b.graph.arena, "trace_options", module) catch @panic("OOM");
    if (!tracy) return module;
    // Without the package yet, the build runner fetches it and configures
    // again.
    const dependency = b.dependencyLazy("tracy", .{}) catch return module;
    const translated: Translator = .init(b, b.dependency("translate_c", .{}), .{
        .c_source_file = dependency.path("public/tracy/TracyC.h"),
        .target = zui.resolved_target orelse b.graph.host,
        .optimize = zui.optimize orelse .debug,
        // Fields start from zero, as Zig's own translation had them.
        .default_init = true,
    });
    translated.defineCMacro("TRACY_ENABLE", null);
    b.package.modules.put(b.graph.arena, "tracy_c", translated.mod) catch @panic("OOM");
    return module;
}

/// Tracy's sources that its two tools share: the server, which reads what
/// a client sends and writes a capture, and what it shares with the client
/// (`cmake/server.cmake`).
const server_sources = [_][]const u8{
    "public/common/tracy_lz4.cpp",
    "public/common/tracy_lz4hc.cpp",
    "public/common/TracySocket.cpp",
    "public/common/TracyStackFrames.cpp",
    "public/common/TracySystem.cpp",
    "server/TracyMemory.cpp",
    "server/TracyMmap.cpp",
    "server/TracyPrint.cpp",
    "server/TracySysUtil.cpp",
    "server/TracyTaskDispatch.cpp",
    "server/TracyTextureCompression.cpp",
    "server/TracyThreadCompress.cpp",
    "server/TracyWorker.cpp",
};

/// The step that builds `tracy-capture`, which records what a program
/// sends into a file with no viewer, and `tracy-csvexport`, which prints a
/// capture's zones, from the tarball that `-Dtracy` fetches, into
/// zig-out/bin. Tracy's CMake build downloads Capstone and PPQSort for
/// them, and this one takes the two small stand-ins under `build/tracy/`,
/// which say what they leave out. zstd is the system's.
fn addTools(b: *std.Build, zui: *std.Build.Module) void {
    const step = b.step("tracy-tools", "Build Tracy's tracy-capture and tracy-csvexport of the client's release into zig-out/bin, with -Dtracy");
    if (b.package.modules.get("tracy_c") == null) {
        step.dependOn(&b.addFail("tracy-tools builds from the Tracy that -Dtracy fetches, so pass -Dtracy").step);
        return;
    }
    const tracy = b.dependencyLazy("tracy", .{}) catch return;
    const tools = [_]struct { name: []const u8, source: std.Build.LazyPath, has_statistics: bool }{
        .{ .name = "tracy-capture", .source = tracy.path("capture/src/capture.cpp"), .has_statistics = false },
        .{ .name = "tracy-csvexport", .source = b.path("build/tracy/csvexport.cpp"), .has_statistics = true },
    };
    for (tools) |tool| {
        const module = b.createModule(.{
            .target = zui.resolved_target orelse b.graph.host,
            .optimize = .fast,
            .link_libc = true,
            .link_libcpp = true,
        });
        const flags: []const []const u8 = if (tool.has_statistics) &.{"-std=c++20"} else &.{ "-std=c++20", "-DTRACY_NO_STATISTICS" };
        module.addIncludePath(b.path("build/tracy"));
        module.addIncludePath(tracy.path("server"));
        module.addIncludePath(tracy.path("."));
        module.addCSourceFiles(.{ .root = tracy.path("."), .files = &server_sources, .flags = flags });
        module.addCSourceFile(.{ .file = tool.source, .flags = flags });
        module.addCSourceFile(.{ .file = tracy.path("getopt/getopt.c") });
        module.linkSystemLibrary("zstd", .{});
        const exe = b.addExecutable(.{ .name = tool.name, .root_module = module });
        step.dependOn(&b.addInstallArtifact(exe, .{}).step);
    }
}

/// The step that tests the RenderDoc hook of the Vulkan renderer against
/// the system's RenderDoc: its table of the API against the installed
/// `renderdoc_app.h`, and the library itself. It needs RenderDoc
/// installed, so it is a step of its own.
fn addRenderDocTests(b: *std.Build, zui: *std.Build.Module) void {
    const target = zui.resolved_target orelse b.graph.host;
    const optimize = zui.optimize orelse .debug;
    const header: Translator = .init(b, b.dependency("translate_c", .{}), .{
        .c_source_file = b.graph.cwdRelativePath("/usr/include/renderdoc_app.h"),
        .target = target,
        .optimize = optimize,
        // Fields start from zero, as Zig's own translation had them.
        .default_init = true,
    });
    const tests = b.addTest(.{ .name = "renderdoc", .root_module = b.createModule(.{
        .root_source_file = b.path("src/backend/vulkan/debug/renderdoc_test.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "renderdoc_c", .module = header.mod }},
    }) });
    const step = b.step("test-renderdoc", "Run the tests of the Vulkan renderer's RenderDoc hook against the RenderDoc installed in /usr");
    step.dependOn(&@import("tests.zig").run(b, tests).step);
}
