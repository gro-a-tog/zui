//! The build steps of the Vulkan renderer: the module, its shaders, and the
//! tests and the demo that need a GPU.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // These tests need a GPU, so they have a step of their own.
    _ = test_step;
    const target = zui.resolved_target.?;
    const optimize = zui.optimize.?;

    // Raw Vulkan, for `src/backend/vulkan/ffi/` only.
    const translate = b.addTranslateC(.{
        .root_source_file = b.path("src/backend/vulkan/ffi/vulkan.h"),
        .target = target,
        .optimize = optimize,
    });
    translate.linkSystemLibrary("vulkan", .{});

    const renderer = b.addModule("vulkan", .{
        .root_source_file = b.path("src/backend/vulkan/Renderer.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "vulkan_c", .module = translate.createModule() },
        },
    });
    const glslc = b.findProgramLazy(.{ .names = &.{"glslc"} });
    for ([_][]const u8{ "record.vert", "record.frag" }) |name| {
        renderer.addAnonymousImport(b.fmt("{s}.spv", .{name}), .{
            .root_source_file = compileShader(b, glslc, b.fmt("src/backend/vulkan/shaders/{s}", .{name})),
        });
    }

    const tests = b.addTest(.{ .name = "vulkan", .root_module = renderer });
    const run_tests = b.addRunArtifact(tests);
    // The result depends on the driver, which no cache key covers.
    run_tests.has_side_effects = true;
    b.step("test-vulkan", "Run the Vulkan renderer's tests, which need a GPU").dependOn(&run_tests.step);

    // The demo makes a bare window of its own, so it needs the xdg-shell
    // protocol, which wayland-scanner turns into a header and its code.
    const scanner = b.findProgramLazy(.{ .names = &.{"wayland-scanner"} });
    const xdg_shell = b.graph.cwdRelativePath("/usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml");
    const scan_header = b.addRunFile(scanner);
    scan_header.addArg("client-header");
    scan_header.addFileArg(xdg_shell);
    const generated = b.addWriteFiles();
    _ = generated.addCopyFile(scan_header.addOutputFileArg2("xdg-shell-client-protocol.h", .{}), "xdg-shell-client-protocol.h");
    const scan_code = b.addRunFile(scanner);
    scan_code.addArg("private-code");
    scan_code.addFileArg(xdg_shell);

    const translate_wayland = b.addTranslateC(.{
        .root_source_file = b.path("src/backend/vulkan/demo/ffi/wayland.h"),
        .target = target,
        .optimize = optimize,
    });
    translate_wayland.addIncludePath(generated.getDirectory());
    translate_wayland.linkSystemLibrary("wayland-client", .{});

    const demo = b.createModule(.{
        .root_source_file = b.path("src/backend/vulkan/demo/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "vulkan", .module = renderer },
            .{ .name = "wayland_c", .module = translate_wayland.createModule() },
        },
    });
    demo.addCSourceFile(.{ .file = scan_code.addOutputFileArg2("xdg-shell-protocol.c", .{}) });
    const demo_exe = b.addExecutable(.{ .name = "vulkan-demo", .root_module = demo });
    b.step("vulkan-demo", "Build the Vulkan renderer's demo into zig-out/bin").dependOn(&b.addInstallArtifact(demo_exe, .{}).step);
}

/// Compiles one GLSL shader to SPIR-V with the system's `glslc`. The depfile
/// makes a change to a file the shader includes compile it again.
fn compileShader(b: *std.Build, glslc: std.Build.LazyPath, source: []const u8) std.Build.LazyPath {
    const run = b.addRunFile(glslc);
    run.addArgs(&.{ "--target-env=vulkan1.3", "-O" });
    run.addFileArg(b.path(source));
    run.addArgs(&.{ "-MD", "-MF" });
    _ = run.addDepFileOutputArg2("shader.d", .{});
    run.addArg("-o");
    return run.addOutputFileArg2(b.fmt("{s}.spv", .{std.Io.Dir.path.basename(source)}), .{});
}
