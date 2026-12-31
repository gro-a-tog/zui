//! The build steps of the CSS tests of web-platform-tests: of a reference
//! test, zui's picture beside its picture of the test's reference, of a
//! test of positions, where zui puts each element beside where the page says,
//! and of a crash test, that zui draws the page and lives.
//! `zig build wpt` fetches the tests at the commit `tests/wpt/fetch.sh`
//! pins, runs every such test of theirs, writes the results to
//! `zig-out/wpt/`, and fails naming each test that `tests/wpt/passes.txt`
//! records and that no longer passes, and each test that crashes zui.
//! `-Dwpt-quick` runs only the recorded tests and those of
//! `tests/wpt/crashes.txt`, and `-Dwpt-gains` first adds each new pass to the
//! record and takes it out of `tests/wpt/waiting.txt`. `zig build wpt-live`
//! changes the pages of the recorded tests while a window shows them, and lists
//! each change after which the window differs from a new one. `zig build
//! wpt-values` runs the checks of values, which `zig build wpt` runs too, and then
//! the transitions among them again, each from a starting style in the place of
//! what its element showed before.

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
    const gains = b.option(bool, "wpt-gains", "Make zig build wpt add each test that newly passes to tests/wpt/passes.txt and take it out of tests/wpt/waiting.txt") orelse false;
    const jobs = b.option(u32, "wpt-jobs", "How many tests zig build wpt runs at once, by default one for each processor");
    const step = b.step("wpt", "Run the CSS tests of web-platform-tests that compare pictures or positions or that crashed a browser, and fail on a test tests/wpt/passes.txt records that no longer passes or a test that crashes zui");
    const draw_step = b.step("wpt-draw", "Draw one page of web-platform-tests as the wpt step does: zig build wpt-draw -- <page> <out.png> [<root of the page>]");

    const changes = b.option(u32, "wpt-changes", "How many changes zig build wpt-live makes to each page, by default 6") orelse 6;
    const live_step = b.step("wpt-live", "Change the pages of the recorded tests while a window shows them, and list each change after which the window differs from a new one");

    const values_step = b.step("wpt-values", "Run the checks of values of web-platform-tests, and fail on one that tests/wpt/value-passes.txt records and that no longer passes");

    // The build fetches the XML reader only when one of the four steps runs.
    // It comes from a namespace of its own, as build/icons.zig takes
    // svg2tvg, whose XML reader is the same package: otherwise a program
    // that builds zui for two targets meets the package with two sets of
    // options, which std refuses.
    b.declareDependencyStep(draw_step, "xml");
    b.declareDependencyStep(live_step, "xml");
    b.declareDependencyStep(values_step, "xml");
    const xml = b.createNamespace().dependencyStep(step, "xml", .{ .target = target, .optimize = .safe }) orelse return;

    // A frame of 800 by 600 pixels on the software renderer is slow in a
    // debug build, so the runner takes a copy of zui in the safe mode. Zig's
    // own code generator builds it on many cores, where LLVM takes about 15
    // minutes on one, with the same safety checks and the same results.
    const zui_safe = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = .safe,
    });
    @import("core.zig").addImports(b, zui_safe);
    @import("debug.zig").importForPages(b, zui_safe);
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

    // The Japanese font of the suite, which Fontconfig reads unwrapped.
    const fonts = b.addRunArtifact(exe);
    fonts.addArg("fonts");
    fonts.addFileArg(b.path("tests/wpt/upstream/fonts/mplus-1p-regular.woff"));
    const fonts_dir = fonts.addOutputDirectoryArg("fonts");
    fonts.step.dependOn(&fetch.step);

    // The checks of values, beside the tests that draw.
    const values_exe = b.addExecutable(.{
        .name = "wpt-values",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/wpt/values.zig"),
            .target = target,
            .optimize = .safe,
            .imports = imports,
        }),
        .use_llvm = false,
    });
    const values = b.addRunArtifact(values_exe);
    values.addArg("run");
    values.addDirectoryArg(b.path("tests/wpt/upstream"));
    values.addDirectoryArg(b.graph.path(.install_prefix, "wpt"));
    values.addFileArg(b.path("tests/wpt/value-passes.txt"));
    if (quick) values.addArg("--quick");
    if (jobs) |n| values.addArgs(&.{ "--jobs", b.fmt("{d}", .{n}) });
    values.stdio = .inherit;
    values.has_side_effects = true;
    values.step.dependOn(&fetch.step);
    if (gains) {
        values.addArg("--gains");
        const record = values.addOutputFileArg("value-passes.txt");
        const write = b.addUpdateSourceFiles();
        write.addCopyFileToSource(record, "tests/wpt/value-passes.txt");
        // As for the tests that draw, below.
        const lost = b.addRunArtifact(exe);
        lost.addArg("lost");
        lost.addFileArg(values.addOutputFileArg("lost-values.txt"));
        lost.stdio = .inherit;
        lost.has_side_effects = true;
        lost.step.dependOn(&write.step);
        values_step.dependOn(&lost.step);
    } else values_step.dependOn(&values.step);
    const starting = b.addRunArtifact(values_exe);
    starting.addArg("run");
    starting.addDirectoryArg(b.path("tests/wpt/upstream"));
    starting.addDirectoryArg(b.graph.path(.install_prefix, "wpt"));
    starting.addFileArg(b.path("tests/wpt/value-passes.txt"));
    starting.addArg("--starting");
    if (jobs) |n| starting.addArgs(&.{ "--jobs", b.fmt("{d}", .{n}) });
    starting.stdio = .inherit;
    starting.has_side_effects = true;
    // Each of the two runs takes every processor.
    starting.step.dependOn(&values.step);
    values_step.dependOn(&starting.step);
    step.dependOn(values_step);

    const run = b.addRunArtifact(exe);
    run.addArg("--fonts");
    run.addDirectoryArg(fonts_dir);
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
        run.addFileArg(b.path("tests/wpt/waiting.txt"));
        const waiting = run.addOutputFileArg("waiting.txt");
        const write = b.addUpdateSourceFiles();
        write.addCopyFileToSource(record, "tests/wpt/passes.txt");
        write.addCopyFileToSource(waiting, "tests/wpt/waiting.txt");
        // A run that failed would leave its gains uncopied, so what it lost
        // fails the build only after the copy.
        const lost = b.addRunArtifact(exe);
        lost.addArg("lost");
        lost.addFileArg(run.addOutputFileArg("lost.txt"));
        lost.stdio = .inherit;
        lost.has_side_effects = true;
        lost.step.dependOn(&write.step);
        step.dependOn(&lost.step);
    } else {
        step.dependOn(&run.step);
    }

    // Asked for by name, since a run takes several minutes.
    const live = b.addRunArtifact(exe);
    live.addArg("--fonts");
    live.addDirectoryArg(fonts_dir);
    live.addArg("live");
    live.addDirectoryArg(b.path("tests/wpt/upstream"));
    live.addDirectoryArg(b.graph.path(.install_prefix, "wpt"));
    live.addFileArg(b.path("tests/wpt/passes.txt"));
    live.addArg(b.fmt("{d}", .{changes}));
    if (jobs) |n| live.addArgs(&.{ "--jobs", b.fmt("{d}", .{n}) });
    live.stdio = .inherit;
    live.has_side_effects = true;
    live.step.dependOn(&fetch.step);
    live_step.dependOn(&live.step);

    // One page drawn as zui draws it, for a person to look at.
    const draw = b.addRunArtifact(exe);
    draw.addArg("--fonts");
    draw.addDirectoryArg(fonts_dir);
    draw.addArg("draw");
    draw.addDirectoryArg(b.path("tests/wpt/upstream"));
    draw.addPassthruArgs();
    draw.has_side_effects = true;
    draw.step.dependOn(&fetch.step);
    draw_step.dependOn(&draw.step);
}
