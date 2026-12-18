//! The build steps of the CSS reference tests of web-platform-tests: zui's
//! picture of each test beside its picture of the test's reference.
//!
//! `zig build wpt` fetches the tests at the commit `tests/wpt/fetch.sh`
//! pins, when they are not there yet, runs every reference test under
//! `css/`, writes the results to `zig-out/wpt/`, and fails naming each test
//! that `tests/wpt/passes.txt` records as passing and that no longer
//! passes, and each test that crashes zui. `-Dwpt-quick` runs the recorded
//! tests alone and the tests that `tests/wpt/crashes.txt` lists, which once
//! crashed zui, and `-Dwpt-gains` adds each new pass to the record, as
//! `bench-check -Dgains` writes a lower count to its baseline.
//!
//! The loader's tests, which need neither the checkout nor the XML reader,
//! run with the shared test step. The XML reader is a lazy dependency that
//! only the wpt step takes, so a project that fetches zui, whose copy holds
//! no `tests/`, never fetches it.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    const target = zui.resolved_target.?;
    const compare = b.createModule(.{
        .root_source_file = b.path("tests/reftest/compare.zig"),
        .target = target,
        .optimize = zui.optimize,
    });
    const tests = b.addTest(.{
        .name = "wpt-loader",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/wpt/tests.zig"),
            .target = target,
            .optimize = zui.optimize,
            .imports = &.{
                .{ .name = "zui", .module = zui },
                .{ .name = "compare", .module = compare },
            },
        }),
    });
    test_step.dependOn(&@import("tests.zig").run(b, tests).step);

    // A project that fetches zui holds no tests/, since .paths of
    // build.zig.zon leaves it out, and gets no wpt step.
    b.package.root.access(b.graph.io, "tests/wpt/main.zig", .{}) catch return;

    const quick = b.option(bool, "wpt-quick", "Make zig build wpt run only the tests tests/wpt/passes.txt records and those tests/wpt/crashes.txt lists") orelse false;
    const gains = b.option(bool, "wpt-gains", "Make zig build wpt add each test that newly passes to tests/wpt/passes.txt") orelse false;
    const jobs = b.option(u32, "wpt-jobs", "How many tests zig build wpt runs at once, by default one for each processor");
    const step = b.step("wpt", "Run the CSS reference tests of web-platform-tests and fail on a test tests/wpt/passes.txt records that no longer passes or a test that crashes zui");
    const draw_step = b.step("wpt-draw", "Draw one page of web-platform-tests as the wpt step does: zig build wpt-draw -- <page> <out.png> [<root of the page>]");

    // The build fetches the XML reader only when one of the two steps
    // runs, as `dependencyStep` of std/Build.zig describes. It comes from a
    // namespace of its own, as build/icons.zig takes svg2tvg, whose own XML
    // reader is the same package: a program that builds two copies of zui
    // for two targets, as one does that takes zui and a package that takes
    // zui for a test of its own, met this one from the namespace of the
    // other's svg2tvg, and std refused the package with two sets of options
    // (.audit/probes/two-copies/).
    b.declareDependencyStep(draw_step, "xml");
    const xml = b.createNamespace().dependencyStep(step, "xml", .{ .target = target, .optimize = .safe }) orelse return;

    // A frame of 800 by 600 pixels on the software renderer is slow in a
    // debug build, so the runner takes a copy of zui in the safe mode, as
    // build/bench.zig takes one in the fast mode. Zig's own code generator
    // builds it, on many cores, where LLVM took about 15 minutes of each
    // landing on one; it stops on an out-of-range read as LLVM's safe build
    // does, and gives the same results (.audit/probes/test-time/README.md).
    const zui_safe = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = .safe,
    });
    @import("core.zig").addImports(b, zui_safe);
    const compare_safe = b.createModule(.{
        .root_source_file = b.path("tests/reftest/compare.zig"),
        .target = target,
        .optimize = .safe,
    });
    const imports: []const std.Build.Module.Import = &.{
        .{ .name = "zui", .module = zui_safe },
        .{ .name = "text", .module = @import("text.zig").module(b, zui_safe) },
        .{ .name = "compare", .module = compare_safe },
        .{ .name = "xml", .module = xml.module("xml") },
    };
    const exe = b.addExecutable(.{
        .name = "wpt",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/wpt/main.zig"),
            .target = target,
            .optimize = .safe,
            .imports = imports,
        }),
        .use_llvm = false,
    });

    // The XML reader's tests and the manifest's run before the tests, in
    // the same mode.
    const xml_tests = b.addTest(.{
        .name = "wpt-xml",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/wpt/xhtml.zig"),
            .target = target,
            .optimize = .safe,
            .imports = imports,
        }),
        .use_llvm = false,
    });
    const xml_run = @import("tests.zig").run(b, xml_tests);

    const fetch = b.addSystemCommand(&.{"sh"});
    fetch.setName("fetch web-platform-tests");
    fetch.addFileArg(b.path("tests/wpt/fetch.sh"));
    fetch.has_side_effects = true;

    const run = b.addRunArtifact(exe);
    run.addArg("run");
    run.addDirectoryArg(b.path("tests/wpt/upstream"));
    run.addDirectoryArg(b.graph.path(.install_prefix, "wpt"));
    run.addFileArg(b.path("tests/wpt/passes.txt"));
    run.addFileArg(b.path("tests/wpt/flaky.txt"));
    run.addFileArg(b.path("tests/wpt/crashes.txt"));
    if (quick) run.addArg("--quick");
    if (jobs) |n| run.addArgs(&.{ "--jobs", b.fmt("{d}", .{n}) });
    run.stdio = .inherit;
    run.has_side_effects = true;
    run.step.dependOn(&fetch.step);
    run.step.dependOn(&xml_run.step);

    if (gains) {
        // The way std's build writes a generated file back into the source
        // tree, as `std/Build/Step/UpdateSourceFiles.zig` describes.
        run.addArg("--gains");
        const record = run.addOutputFileArg("passes.txt");
        const write = b.addUpdateSourceFiles();
        write.addCopyFileToSource(record, "tests/wpt/passes.txt");
        step.dependOn(&write.step);
    } else {
        step.dependOn(&run.step);
    }

    // One page drawn as zui draws it, for a person to look at.
    const draw = b.addRunArtifact(exe);
    draw.addArg("draw");
    draw.addDirectoryArg(b.path("tests/wpt/upstream"));
    draw.addPassthruArgs();
    draw.has_side_effects = true;
    draw.step.dependOn(&fetch.step);
    draw_step.dependOn(&draw.step);
}
