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
    @import("build/vulkan.zig").add(b, zui, test_step);
    @import("build/wayland.zig").add(b, zui, test_step);
    @import("build/xkb.zig").add(b, zui, test_step);
    // The native backend is made of the parts above, so it comes last.
    @import("build/native.zig").add(b, zui, test_step);

    @import("build/checks.zig").add(b, lint_step);
}
