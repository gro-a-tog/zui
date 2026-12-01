//! The build of the Wayland platform: libwayland's headers and the
//! protocols translated to the module `wayland_c`, the module that wraps
//! them, its tests and its demo.

const std = @import("std");

/// The protocols a window needs beyond the core one, which libwayland
/// carries. Each is a path under the wayland-protocols directory.
const protocols = [_][]const u8{
    "stable/xdg-shell/xdg-shell.xml",
    "unstable/xdg-decoration/xdg-decoration-unstable-v1.xml",
    "staging/fractional-scale/fractional-scale-v1.xml",
    "stable/viewporter/viewporter.xml",
};

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // These tests open windows, so they stay out of the shared step.
    _ = test_step;
    const platform = module(b, zui);

    const demo = b.createModule(.{
        .root_source_file = b.path("src/backend/wayland/demo.zig"),
        .target = platform.resolved_target,
        .optimize = platform.optimize,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "wayland", .module = platform },
        },
    });
    const demo_exe = b.addExecutable(.{ .name = "wayland-demo", .root_module = demo });
    b.step("wayland-demo", "Build a program that opens a window and prints its events").dependOn(&b.addInstallArtifact(demo_exe, .{}).step);

    const wayland_test_step = b.step("test-wayland", "Run the Wayland platform's tests, which open windows on the display ZUI_TEST_WAYLAND_DISPLAY names");
    const platform_tests = b.addTest(.{ .name = "wayland", .root_module = platform });
    const run_platform_tests = b.addRunArtifact(platform_tests);
    // What these tests see depends on the compositor they talk to, so a
    // result from an earlier run says nothing about this one.
    run_platform_tests.has_side_effects = true;
    wayland_test_step.dependOn(&run_platform_tests.step);
    const demo_tests = b.addTest(.{ .name = "wayland-demo", .root_module = demo });
    wayland_test_step.dependOn(&b.addRunArtifact(demo_tests).step);
}

/// Returns the module whose root is `Platform.zig`, for a build file that
/// puts the platform under a renderer or an app. It imports the core as
/// `zui`, and a compilation that includes it links libc, wayland-client and
/// xkbcommon. Every call returns the same module, which a project that
/// depends on zui finds under the name `wayland`.
pub fn module(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    if (b.modules.get("wayland")) |platform| return platform;
    const target = zui.resolved_target orelse b.graph.host;
    const optimize = zui.optimize orelse .debug;
    return b.addModule("wayland", .{
        .root_source_file = b.path("src/backend/wayland/Platform.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "wayland_c", .module = bindings(b, target, optimize) },
            .{ .name = "keyboard", .module = @import("xkb.zig").module(b, zui) },
        },
    });
}

/// Translates libwayland's client header and the header of each protocol
/// into one module, so that every protocol shares the core's types, and
/// compiles the protocols' interface tables into it.
fn bindings(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) *std.Build.Module {
    const protocols_dir = b.option(
        []const u8,
        "wayland-protocols",
        "The directory that holds the Wayland protocol XML (default: /usr/share/wayland-protocols)",
    ) orelse "/usr/share/wayland-protocols";
    const scanner = b.findProgramLazy(.{ .names = &.{"wayland-scanner"} });

    const headers = b.addWriteFiles();
    var umbrella: std.ArrayList(u8) = .empty;
    umbrella.appendSlice(b.allocator, "#include <wayland-client.h>\n") catch @panic("OOM");
    var sources: [protocols.len]std.Build.LazyPath = undefined;
    for (protocols, &sources) |protocol, *source| {
        const xml = b.graph.cwdRelativePath(b.pathJoin(&.{ protocols_dir, protocol }));
        const stem = std.Io.Dir.path.stem(protocol);
        const header_name = b.fmt("{s}-client-protocol.h", .{stem});

        const scan_header = b.addRunFile(scanner);
        scan_header.addArg("client-header");
        scan_header.addFileArg(xml);
        _ = headers.addCopyFile(scan_header.addOutputFileArg2(header_name, .{}), header_name);
        umbrella.print(b.allocator, "#include \"{s}\"\n", .{header_name}) catch @panic("OOM");

        const scan_code = b.addRunFile(scanner);
        scan_code.addArg("private-code");
        scan_code.addFileArg(xml);
        source.* = scan_code.addOutputFileArg2(b.fmt("{s}-protocol.c", .{stem}), .{});
    }

    const translate = b.addTranslateC(.{
        .root_source_file = headers.add("wayland.h", umbrella.items),
        .target = target,
        .optimize = optimize,
    });
    translate.linkSystemLibrary("wayland-client", .{});
    const translated = translate.createModule();
    for (sources) |source| translated.addCSourceFile(.{ .file = source });
    return translated;
}
