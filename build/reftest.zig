//! The build steps of the reference tests: zui's rendering of a layout set
//! beside WebKitGTK's rendering of the same HTML and CSS.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // The comparison needs nothing from the machine, so its own tests run
    // with the shared step.
    const compare_tests = b.addTest(.{
        .name = "reftest-compare",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/reftest/compare.zig"),
            .target = zui.resolved_target,
            .optimize = zui.optimize,
        }),
    });
    test_step.dependOn(&@import("tests.zig").run(b, compare_tests).step);

    // WebKitGTK renders each page as a client of an isolated headless
    // compositor. The run takes under a second and reads the pages, the
    // script and the font, so it runs every time rather than trust a cache
    // to see all three.
    const inter = b.dependency("inter", .{});
    const references = b.addSystemCommand(&.{"sh"});
    references.setName("render the references with WebKitGTK");
    references.addFileArg(b.path("tests/reftest/reference.sh"));
    const references_dir = references.addOutputDirectoryArg("references");
    references.addDirectoryArg(inter.path("InterVariable.ttf").dirname());
    references.addDirectoryArg(b.path("tests/reftest"));
    references.has_side_effects = true;

    // zui's side links the native text stack, so that both sides draw the
    // same Inter.
    const exe = b.addExecutable(.{
        .name = "reftest",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/reftest/main.zig"),
            .target = zui.resolved_target,
            .optimize = zui.optimize,
            .imports = &.{
                .{ .name = "zui", .module = zui },
                .{ .name = "text", .module = @import("text.zig").module(b, zui) },
            },
        }),
    });
    const run = b.addRunArtifact(exe);
    run.addDirectoryArg(references_dir);
    // The pictures go where a person finds them, and they matter most when
    // the run fails, so the program writes them itself.
    run.addDirectoryArg(b.graph.path(.install_prefix, "reftest"));
    run.addPassthruArgs();
    run.has_side_effects = true;

    const step = b.step("reftest", "Compare zui's rendering of each test in tests/reftest with WebKitGTK's, inside an isolated compositor");
    step.dependOn(&run.step);
}
