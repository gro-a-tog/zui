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

    // A project that fetches zui has no tests/reftest, since .paths of
    // build.zig.zon leaves it out, and gets no reftest step.
    const names = pageNames(b, "tests/reftest") orelse return;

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
                .{ .name = "pages", .module = pagesModule(b, zui, names) },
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

/// The directories of `directory`, a path from the build root, that hold a
/// `test.zig`, sorted, so that the generated list is the same on every
/// machine. Null when the directory is missing. A page is added by adding
/// its directory, and no list names it by hand, as `svgNames` in
/// build/icons.zig lists the icons.
fn pageNames(b: *std.Build, directory: []const u8) ?[]const []const u8 {
    const io = b.graph.io;
    var dir = b.package.root.openDir(io, directory, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => std.debug.panic("unable to open the reference tests in {s}: {t}", .{ directory, err }),
    };
    defer dir.close(io);
    // A page added, removed or renamed there configures the build again.
    b.dependOnDirectoryMetadata(b.path(directory));

    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch |err| std.debug.panic("unable to list {s}: {t}", .{ directory, err })) |entry| {
        if (entry.kind != .directory) continue;
        const declared = b.fmt("{s}/test.zig", .{entry.name});
        dir.access(io, declared, .{}) catch continue;
        names.append(b.allocator, b.graph.dupeString(entry.name)) catch @panic("OOM");
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    return names.items;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// A module whose `tests` names each page and imports its `test.zig`, for
/// tests/reftest/main.zig to run.
fn pagesModule(b: *std.Build, zui: *std.Build.Module, names: []const []const u8) *std.Build.Module {
    var source: std.ArrayList(u8) = .empty;
    source.appendSlice(b.allocator, "//! Every reference test, by the name of its directory, as build/reftest.zig\n//! lists them from tests/reftest.\n\npub const tests = .{\n") catch @panic("OOM");
    for (names) |name| source.print(b.allocator, "    .{{ \"{s}\", @import(\"{s}\") }},\n", .{ name, name }) catch @panic("OOM");
    source.appendSlice(b.allocator, "};\n") catch @panic("OOM");
    const generated = b.addWriteFiles().add("pages.zig", source.items);

    const pages = b.createModule(.{ .root_source_file = generated, .target = zui.resolved_target, .optimize = zui.optimize });
    for (names) |name| {
        pages.addImport(name, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/reftest/{s}/test.zig", .{name})),
            .target = zui.resolved_target,
            .optimize = zui.optimize,
            .imports = &.{.{ .name = "zui", .module = zui }},
        }));
    }
    return pages;
}
