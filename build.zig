const std = @import("std");

/// A package that depends on zui converts a directory of its own SVG icons
/// into zui icons with this, from its `build.zig` as `@import("zui").Icons`.
pub const Icons = @import("build/icons.zig").Icons;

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
    // Like Zig's own build, this one takes the filters from `-Dtest-filter`,
    // which may be given more than once.
    const filters = b.option([]const []const u8, "test-filter", "Skip tests that do not match any filter") orelse &.{};
    const run_tables = @import("build/tests.zig").run(b, @import("build/tests.zig").tables(b, target));
    test_step.dependOn(&run_tables.step);
    b.step("test-tables", "Run the tests that go through a whole table: Unicode's bidirectional tests and the sorts of 3D scenes").dependOn(&run_tables.step);
    // Every other test program of `test` compiles zui again and takes no
    // filter.
    const zui_step = b.step("test-zui", "Run the tests of the library alone, which is the program that -Dtest-filter filters");
    for (@import("build/tests.zig").runSplit(b, .{ .name = "zui", .root_module = zui, .filters = filters, .count = 4 })) |run_tests| {
        test_step.dependOn(&run_tests.step);
        zui_step.dependOn(&run_tests.step);
    }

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

    // The linter is a package of its own, in lint/, run as a child build,
    // so a linter that lags Zig master fails `zig build lint` and nothing
    // else. The child prints its errors in the minimal style, which leaves
    // out zlinter's command line of every Zig file, and its findings go to
    // stderr so that the build runner prints them when the step ends.
    const lint = b.addSystemCommand(&.{ "sh", "-c", "exec \"$0\" build lint --error-style minimal -- \"$@\" 1>&2", b.graph.zig_exe });
    lint.setCwd(b.path("lint"));
    lint.addPassthruArgs();
    lint.has_side_effects = true;
    lint.expectExitCode(0);
    const lint_step = b.step("lint", "Check the code against the conventions std follows, and the repository against its own rules");
    lint_step.dependOn(&lint.step);

    // Each part of zui that has build steps of its own keeps them in a file
    // under build/, so that work on one part does not touch another's.
    @import("build/bench.zig").add(b, zui, test_step);
    @import("build/icons.zig").add(b, zui, test_step);
    @import("build/image.zig").add(b, zui, test_step);
    @import("build/reftest.zig").add(b, zui, test_step);
    @import("build/shaders.zig").add(b, zui, test_step);
    @import("build/text.zig").add(b, zui, test_step);
    @import("build/tracy.zig").add(b, zui, test_step);
    @import("build/unicode.zig").add(b, zui, test_step);
    @import("build/video.zig").add(b, zui, test_step);
    @import("build/vulkan.zig").add(b, zui, test_step, filters);
    @import("build/wayland.zig").add(b, zui, test_step);
    @import("build/wpt.zig").add(b, zui, test_step);
    @import("build/xkb.zig").add(b, zui, test_step);
    // The native backend is made of the parts above, so it comes last.
    @import("build/native.zig").add(b, zui, test_step);

    @import("build/checks.zig").add(b, lint_step);
    // Last, so that they find every step above.
    stripPrograms(b, b.option(bool, "strip", "Omit debug information from every program a step installs"));
    addPrograms(b, optimize);
}

/// Applies `-Dstrip` to every program that a top-level step installs. With
/// no choice, each keeps what its optimize mode gives: debug information in
/// every mode but `small`.
fn stripPrograms(b: *std.Build, strip: ?bool) void {
    const choice = strip orelse return;
    for (b.package.top_level_steps.values()) |top_level| {
        for (top_level.step.dependencies.items) |dependency| {
            const install = dependency.cast(std.Build.Step.InstallArtifact) orelse continue;
            if (install.artifact.kind == .exe) install.artifact.root_module.strip = choice;
        }
    }
}

/// The step `programs`: compiles every program that a top-level step
/// installs, since each other step builds only the programs it runs. The
/// copies emit no binary, so the step misses what only the linker finds.
/// It also fails on a compile step that LLVM builds in the safe mode, which
/// Zig's own code generator builds far faster with the same checks. It reads
/// each module's graph, which std caches, so it runs after every module has
/// its imports.
fn addPrograms(b: *std.Build, optimize: std.lang.Optimize) void {
    const programs = b.step("programs", "Compile every program that a step installs, without making a binary");
    const arena = b.graph.arena;

    // Every step a top-level step needs, and the steps that make a generated
    // root of a module that a compile step imports, as std/Build/Serialize.zig
    // walks the graph. The list grows behind the cursor.
    var steps: std.array_hash_map.Auto(*std.Build.Step, void) = .empty;
    for (b.package.top_level_steps.values()) |top_level| {
        // Its own list grows below, so it is not read while it grows.
        if (&top_level.step == programs) continue;
        steps.put(arena, &top_level.step, {}) catch @panic("OOM");
    }
    var next: usize = 0;
    while (next < steps.count()) : (next += 1) {
        const step = steps.keys()[next];
        for (step.dependencies.items) |dependency| steps.put(arena, dependency, {}) catch @panic("OOM");
        const compile = step.cast(std.Build.Step.Compile) orelse continue;
        for (compile.root_module.getGraph().modules) |module| {
            const generated = switch (module.root_source_file orelse continue) {
                .generated => |generated| generated,
                else => continue,
            };
            steps.put(arena, b.graph.generated_files.items[@backingInt(generated.index)], {}) catch @panic("OOM");
        }
    }

    var checked: std.array_hash_map.Auto(*std.Build.Step.Compile, void) = .empty;
    // A package that several copies of the core take makes its programs once
    // for each copy, under one name.
    var refused: std.array_hash_map.String(void) = .empty;
    for (steps.keys()) |step| {
        if (step.cast(std.Build.Step.InstallArtifact)) |install| {
            const artifact = install.artifact;
            if (artifact.kind != .exe) continue;
            if ((checked.getOrPut(arena, artifact) catch @panic("OOM")).found_existing) continue;
            const check = b.addExecutable(.{
                .name = artifact.name,
                .root_module = artifact.root_module,
                .version = artifact.version,
                .linkage = artifact.linkage,
                .use_llvm = artifact.use_llvm,
                .use_lld = artifact.use_lld,
                .zig_lib_dir = artifact.zig_lib_dir,
            });
            programs.dependOn(&check.step);
        }
        const compile = step.cast(std.Build.Step.Compile) orelse continue;
        if (optimize == .safe or compile.root_module.optimize != .safe or compile.use_llvm == false) continue;
        if ((refused.getOrPut(arena, compile.step.name) catch @panic("OOM")).found_existing) continue;
        programs.dependOn(&b.addFail(b.fmt(
            "{s} is built in the safe mode by LLVM; give it `.use_llvm = false`, as build/wpt.zig gives the runner of web-platform-tests",
            .{compile.step.name},
        )).step);
    }
}
