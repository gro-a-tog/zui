//! The build of the keyboard module: xkbcommon's headers translated to the
//! module `xkb_c`, the module that wraps them, and its tests.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // These tests need libxkbcommon and the system's keyboard data, so they
    // stay out of the shared step.
    _ = test_step;

    const tests = b.addTest(.{ .name = "xkb", .root_module = module(b, zui) });
    const run = b.addRunArtifact(tests);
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
    }) |name| run.removeEnvironmentVariable(name);
    // Some tests hand xkbcommon a keymap that cannot compile, and what it
    // then logs would read as a failure.
    run.setEnvironmentVariable("XKB_LOG_LEVEL", "critical");
    // One test takes the locale from the environment. It passes only when
    // an empty variable is skipped and `LC_CTYPE` is read ahead of `LANG`.
    run.setEnvironmentVariable("LC_ALL", "");
    run.setEnvironmentVariable("LC_CTYPE", "en_US.UTF-8");
    run.setEnvironmentVariable("LANG", "xx_XX.no-such-charset");
    b.step("test-xkb", "Run the keyboard tests, which need libxkbcommon").dependOn(&run.step);
}

/// Returns a new module whose root is `Keyboard.zig`, for the platform that
/// feeds it keys. It imports the core as `zui`, and a compilation that
/// includes it links libc and xkbcommon.
pub fn module(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    const target = zui.resolved_target orelse b.graph.host;
    const optimize = zui.optimize orelse .debug;

    const headers = b.addWriteFiles().add("xkb.h",
        \\#include <xkbcommon/xkbcommon.h>
        \\#include <xkbcommon/xkbcommon-compose.h>
        \\
    );
    const translate_c = b.addTranslateC(.{ .root_source_file = headers, .target = target, .optimize = optimize });
    translate_c.linkSystemLibrary("xkbcommon", .{});

    return b.createModule(.{
        .root_source_file = b.path("src/backend/wayland/xkb/Keyboard.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "xkb_c", .module = translate_c.createModule() },
        },
    });
}
