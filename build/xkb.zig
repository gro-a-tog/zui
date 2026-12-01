//! The build of the keyboard module: zig-xkbcommon's bindings as the module
//! `xkbcommon`, the module that uses them, and its tests.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // These tests need libxkbcommon and the system's keyboard data, so they
    // stay out of the shared step.
    _ = test_step;

    const tests = b.addTest(.{ .name = "xkb", .root_module = module(b, zui) });
    const test_runs = @import("tests.zig");
    const run = test_runs.run(b, tests);
    // xkbcommon reads the default names, the user's keymaps and the user's
    // compose file from these, and the tests must not depend on whose
    // machine they run on.
    for ([_][]const u8{
        "XKB_DEFAULT_RULES",
        "XKB_DEFAULT_MODEL",
        "XKB_DEFAULT_LAYOUT",
        "XKB_DEFAULT_VARIANT",
        "XKB_DEFAULT_OPTIONS",
        "XCOMPOSEFILE",
        "XDG_CONFIG_HOME",
        "HOME",
    }) |name| test_runs.removeVariable(run, name);
    // Some tests hand xkbcommon a keymap that cannot compile, and what it
    // then logs would read as a failure.
    test_runs.setVariable(run, "XKB_LOG_LEVEL", "critical");
    // One test takes the locale from the environment. It passes only when
    // an empty variable is skipped and `LC_CTYPE` is read ahead of `LANG`.
    test_runs.setVariable(run, "LC_ALL", "");
    test_runs.setVariable(run, "LC_CTYPE", "en_US.UTF-8");
    test_runs.setVariable(run, "LANG", "xx_XX.no-such-charset");
    b.step("test-xkb", "Run the keyboard tests, which need libxkbcommon").dependOn(&run.step);
}

/// Returns a new module whose root is `Keyboard.zig`, for the platform that
/// feeds it keys. It imports the core as `zui`, and a compilation that
/// includes it links libc and xkbcommon.
pub fn module(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    const target = zui.resolved_target orelse b.graph.host;
    const optimize = zui.optimize orelse .debug;

    const keyboard = b.createModule(.{
        .root_source_file = b.path("src/backend/wayland/xkb/Keyboard.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "xkbcommon", .module = b.dependency("xkbcommon", .{}).module("xkbcommon") },
        },
    });
    keyboard.linkSystemLibrary("xkbcommon", .{});
    return keyboard;
}
