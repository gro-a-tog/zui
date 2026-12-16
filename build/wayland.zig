//! The build of the Wayland platform: the protocols as zig-wayland generates
//! them from their XML, the module that speaks them, its tests and its demo.

const std = @import("std");

const Scanner = @import("wayland").Scanner;

/// The protocols a window needs beyond the core one. Each is a path under
/// the directory that pkg-config names for wayland-protocols.
const protocols = [_][]const u8{
    "stable/xdg-shell/xdg-shell.xml",
    "unstable/xdg-decoration/xdg-decoration-unstable-v1.xml",
    "staging/fractional-scale/fractional-scale-v1.xml",
    "stable/viewporter/viewporter.xml",
    "staging/cursor-shape/cursor-shape-v1.xml",
    // The cursor shape protocol names a tablet tool, so the scanner needs
    // that protocol too.
    "unstable/tablet/tablet-unstable-v2.xml",
    "unstable/primary-selection/primary-selection-unstable-v1.xml",
    "unstable/text-input/text-input-unstable-v3.xml",
    "staging/xdg-activation/xdg-activation-v1.xml",
    "unstable/xdg-output/xdg-output-unstable-v1.xml",
    "unstable/xdg-foreign/xdg-foreign-unstable-v2.xml",
    "staging/ext-background-effect/ext-background-effect-v1.xml",
    "stable/presentation-time/presentation-time.xml",
    "unstable/idle-inhibit/idle-inhibit-unstable-v1.xml",
    "staging/xdg-system-bell/xdg-system-bell-v1.xml",
    "staging/xdg-toplevel-icon/xdg-toplevel-icon-v1.xml",
};

/// Protocols that wayland-protocols does not have, each a path from the
/// build root. KDE's blur comes from plasma-wayland-protocols, which ships
/// no pkg-config file to find it by, so a copy of its `blur.xml` is here.
const own_protocols = [_][]const u8{
    "src/backend/wayland/protocols/blur.xml",
};

/// A global the platform binds, and the newest version of it that the
/// platform's listeners handle. zig-wayland generates nothing newer, and
/// its `wl_registry.bind` never asks the compositor for more.
const Global = struct {
    interface: []const u8,
    version: u32,
};

const globals = [_]Global{
    // Version 6 has a surface say which integer scale it prefers.
    .{ .interface = "wl_compositor", .version = 6 },
    .{ .interface = "wl_shm", .version = 1 },
    // Version 9 is the last one in which the client repeats a held key
    // itself, as this platform does.
    .{ .interface = "wl_seat", .version = 9 },
    .{ .interface = "xdg_wm_base", .version = 6 },
    .{ .interface = "zxdg_decoration_manager_v1", .version = 1 },
    .{ .interface = "wp_fractional_scale_manager_v1", .version = 1 },
    .{ .interface = "wp_viewporter", .version = 1 },
    // Version 2 adds shapes that zui does not name.
    .{ .interface = "wp_cursor_shape_manager_v1", .version = 1 },
    // Version 4 says each display's name and description.
    .{ .interface = "wl_output", .version = 4 },
    // Version 3 ends a group of its events with `wl_output.done`.
    .{ .interface = "zxdg_output_manager_v1", .version = 3 },
    .{ .interface = "xdg_activation_v1", .version = 1 },
    .{ .interface = "zxdg_exporter_v2", .version = 1 },
    // Version 3 is the newest. It lets a drag say which actions it offers.
    .{ .interface = "wl_data_device_manager", .version = 3 },
    .{ .interface = "zwp_primary_selection_device_manager_v1", .version = 1 },
    // Version 2 changes when the cursor rectangle applies and adds requests
    // the platform does not make.
    .{ .interface = "zwp_text_input_manager_v3", .version = 1 },
    .{ .interface = "ext_background_effect_manager_v1", .version = 1 },
    .{ .interface = "org_kde_kwin_blur_manager", .version = 1 },
    // Version 2 lets a compositor say that a frame showed later than its
    // refresh. The window reads only when it showed.
    .{ .interface = "wp_presentation", .version = 1 },
    .{ .interface = "zwp_idle_inhibit_manager_v1", .version = 1 },
    .{ .interface = "xdg_system_bell_v1", .version = 1 },
    .{ .interface = "xdg_toplevel_icon_manager_v1", .version = 1 },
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
    const run_platform_tests = @import("tests.zig").run(b, platform_tests);
    wayland_test_step.dependOn(&run_platform_tests.step);
    const demo_tests = b.addTest(.{ .name = "wayland-demo", .root_module = demo });
    wayland_test_step.dependOn(&@import("tests.zig").run(b, demo_tests).step);
}

/// Returns the module whose root is `Platform.zig`, for a build file that
/// puts the platform under a renderer or an app. It imports the core as
/// `zui`, and a compilation that includes it links libc, wayland-client and
/// xkbcommon. Every call returns the same module, which a project that
/// depends on zui finds under the name `wayland`.
///
/// The platform imports zig-wayland's bindings as `wayland_protocols`. The
/// name `wayland`, which zig-wayland's own examples use for them, is the
/// platform's here.
pub fn module(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    if (b.package.modules.get("wayland")) |platform| return platform;
    const target = zui.resolved_target orelse b.graph.host;
    const optimize = zui.optimize orelse .debug;
    return b.addModule("wayland", .{
        .root_source_file = b.path("src/backend/wayland/Platform.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "wayland_protocols", .module = bindings(b, target, optimize) },
            .{ .name = "keyboard", .module = @import("xkb.zig").module(b, zui) },
        },
    });
}

/// Has zig-wayland's scanner write one Zig file for the core protocol and
/// the ones in `protocols`, and returns it as a module that links
/// wayland-client and wayland-cursor. The scanner asks pkg-config where the
/// XML is. The scanner's source comes from the zig-wayland package that
/// zui depends on, which `Scanner.create` takes as its dependency.
fn bindings(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) *std.Build.Module {
    const scanner = Scanner.create(b, .{ .dependency = b.dependency("wayland", .{}) });
    for (protocols) |protocol| scanner.addSystemProtocol(protocol);
    for (own_protocols) |protocol| scanner.addCustomProtocol(b.path(protocol));
    for (globals) |global| scanner.generate(global.interface, global.version);

    const generated = b.createModule(.{
        .root_source_file = scanner.result,
        .target = target,
        .optimize = optimize,
    });
    generated.linkSystemLibrary("wayland-client", .{});
    // The cursor theme that shows a pointer again after a hide, where the
    // compositor offers no cursor shape manager.
    generated.linkSystemLibrary("wayland-cursor", .{});
    return generated;
}
