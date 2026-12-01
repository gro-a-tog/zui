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

    const imports = [_]std.Build.Module.Import{
        .{ .name = "zui", .module = zui },
        .{ .name = "vulkan_c", .module = translate.createModule() },
    };
    const renderer = b.addModule("vulkan", .{
        .root_source_file = b.path("src/backend/vulkan/Renderer.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &imports,
    });
    addShaders(b, renderer);

    // The tests are the renderer again, as a module of their own, so that
    // the module a project imports carries nothing that only they need.
    const options = b.addOptions();
    options.addOption([]const u8, "images_dir", b.option(
        []const u8,
        "vulkan-images",
        "Where test-vulkan saves what it compared, from the build root (default: .verify/vulkan)",
    ) orelse ".verify/vulkan");
    const tests_module = b.createModule(.{
        .root_source_file = b.path("src/backend/vulkan/Renderer.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &imports,
    });
    tests_module.addImport("build_options", options.createModule());
    addShaders(b, tests_module);

    const tests = b.addTest(.{ .name = "vulkan", .root_module = tests_module });
    const run_tests = b.addRunArtifact(tests);
    // The tests save a report under a path that starts at the build root.
    run_tests.setCwd(b.path("."));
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

/// Gives `module` the SPIR-V of the record shader, under the names
/// `Renderer.zig` embeds.
fn addShaders(b: *std.Build, module: *std.Build.Module) void {
    for ([_][]const u8{ "record.vert", "record.frag" }) |name| {
        module.addAnonymousImport(b.fmt("{s}.spv", .{name}), .{
            .root_source_file = @import("shaders.zig").compileGlsl(b, name),
        });
    }
}
