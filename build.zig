const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The library, as a project that depends on zui imports it.
    const zui = b.addModule("zui", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    @import("build/core.zig").addImports(b, zui);

    const test_step = b.step("test", "Run tests");
    const tests = b.addTest(.{
        .name = "zui",
        .root_module = zui,
        // Like Zig's own build, this one takes the filters from
        // `-Dtest-filter`, which may be given more than once.
        .filters = b.option([]const []const u8, "test-filter", "Skip tests that do not match any filter") orelse &.{},
    });
    test_step.dependOn(&@import("build/tests.zig").run(b, tests).step);

    // A type's tag must name one type where a build folds functions whose
    // code is the same, which a debug build never does, so the test of
    // src/type_tag.zig, which imports nothing of zui's, runs in the fast
    // mode too.
    const type_tag_tests = b.addTest(.{
        .name = "type-tag-fast",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/type_tag.zig"),
            .target = target,
            .optimize = .fast,
        }),
    });
    test_step.dependOn(&@import("build/tests.zig").run(b, type_tag_tests).step);

    // The linters are a package of their own, in lint/, and run as a child
    // build. This build never compiles their build scripts, so a linter that
    // lags Zig master fails `zig build lint` and nothing else.
    const lint = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "lint", "--" });
    lint.setCwd(b.path("lint"));
    lint.addPassthruArgs();
    lint.has_side_effects = true;
    const lint_step = b.step("lint", "Check the code against the conventions std follows, and the repository against its own rules");
    lint_step.dependOn(&lint.step);

    // Each part of zui that has build steps of its own keeps them in a file
    // under build/, so that work on one part does not touch another's.
    @import("build/bench.zig").add(b, zui, test_step);
    @import("build/icons.zig").add(b, zui, test_step);
    @import("build/image.zig").add(b, zui, test_step);
    @import("build/match.zig").add(b, zui, test_step);
    @import("build/reftest.zig").add(b, zui, test_step);
    @import("build/shaders.zig").add(b, zui, test_step);
    @import("build/text.zig").add(b, zui, test_step);
    @import("build/tracy.zig").add(b, zui, test_step);
    @import("build/unicode.zig").add(b, zui, test_step);
    @import("build/video.zig").add(b, zui, test_step);
    @import("build/vulkan.zig").add(b, zui, test_step);
    @import("build/wayland.zig").add(b, zui, test_step);
    @import("build/wpt.zig").add(b, zui, test_step);
    @import("build/xkb.zig").add(b, zui, test_step);
    // The native backend is made of the parts above, so it comes last.
    @import("build/native.zig").add(b, zui, test_step);

    @import("build/checks.zig").add(b, lint_step);
    // Last, so that they find every step above.
    stripPrograms(b, b.option(bool, "strip", "Omit debug information from every program a step installs"));
    addPrograms(b);
}

/// Gives every program that a top-level step installs the choice of
/// `-Dstrip`, found as `addPrograms` finds them, so that a new program needs
/// no list. A program's root module decides for the whole of it
/// (`std.Build.Step.Compile`), and with no choice each keeps what its
/// optimize mode gives it: debug information in every mode but `small`.
fn stripPrograms(b: *std.Build, strip: ?bool) void {
    const choice = strip orelse return;
    for (b.package.top_level_steps.values()) |top_level| {
        for (top_level.step.dependencies.items) |dependency| {
            const install = dependency.cast(std.Build.Step.InstallArtifact) orelse continue;
            if (install.artifact.kind == .exe) install.artifact.root_module.strip = choice;
        }
    }
}

/// The step `programs`, which builds every executable that a top-level step
/// installs. `.audit/swarm/land.sh` runs it, since the tests, the linters and
/// the reference pages each build only the programs they run: on 2026-12-02
/// lane paint-gaps made a shadow's blur `f16`, and `vulkan-demo` stopped
/// compiling while every check of a landing passed.
///
/// It depends on each program's compile step and not on its install, so it
/// links every program into the cache and copies none to zig-out/bin. The
/// install has asked for the binary already (`InstallArtifact.create` calls
/// `getEmittedBin`), so the compile step still links it. A copy in
/// zig-out/bin cost each lane about 10 GB on 2026-12-08, since zig's own
/// linker leaves room to grow in each Debug program and makes it about
/// 300 MB, and the disk filled.
fn addPrograms(b: *std.Build) void {
    const programs = b.step("programs", "Build every program that a step installs, as land.sh does at each landing, and install none");
    for (b.package.top_level_steps.values()) |top_level| {
        // Its own list grows below, so it is not read while it grows.
        if (&top_level.step == programs) continue;
        for (top_level.step.dependencies.items) |dependency| {
            const install = dependency.cast(std.Build.Step.InstallArtifact) orelse continue;
            if (install.artifact.kind == .exe) programs.dependOn(&install.artifact.step);
        }
    }
}
