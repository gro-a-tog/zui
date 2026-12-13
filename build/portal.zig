//! The build of zui's desktop on Linux: the module `portal`, which speaks
//! the XDG desktop portal, `org.freedesktop.Application` and the Secret
//! Service over zui's D-Bus client, its tests, the fake portal and secret
//! service that a proof serves on a private bus, and the demo window that
//! follows the portal. `build/native.zig` calls `add` and imports `module` into the
//! native backend.

const std = @import("std");
const tests = @import("tests.zig");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    const portal = module(b, zui);
    // Its own tests start no bus, so they run in the shared step.
    test_step.dependOn(&tests.run(b, b.addTest(.{ .name = "portal", .root_module = portal })).step);

    const bus_tests = b.addTest(.{
        .name = "portal-bus",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/backend/linux/portal/portal_test.zig"),
            .target = portal.resolved_target,
            .optimize = portal.optimize,
            .imports = &.{
                .{ .name = "portal", .module = portal },
                .{ .name = "dbus", .module = dbusModule(b, zui) },
                .{ .name = "zui", .module = zui },
            },
        }),
    });
    const bus_run = tests.run(b, bus_tests);
    // Each test names the bus it starts. A test that reads the environment
    // finds a session bus that nothing serves, never the desktop's.
    tests.setVariable(bus_run, "DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent/zui-verify-no-bus");
    // What a launcher gives a program it starts, which a launch hands on.
    tests.setVariable(bus_run, "XDG_ACTIVATION_TOKEN", "zui-test-token");
    b.step("test-portal", "Run the tests of the desktop's services that start a bus with dbus-daemon and serve a fake portal and a fake secret service on it").dependOn(&bus_run.step);

    const fake = b.addExecutable(.{
        .name = "portal-fake",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/backend/linux/portal/fake.zig"),
            .target = portal.resolved_target,
            .optimize = portal.optimize,
            .imports = &.{
                .{ .name = "portal", .module = portal },
                .{ .name = "dbus", .module = dbusModule(b, zui) },
            },
        }),
    });
    b.step("portal-fake", "Build the fake desktop portal that a proof serves on a private bus into zig-out/bin").dependOn(&b.addInstallArtifact(fake, .{}).step);

    const native = @import("native.zig").module(b, zui);
    const demo = b.addExecutable(.{
        .name = "portal-demo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/backend/linux/portal/demo.zig"),
            .target = native.resolved_target,
            .optimize = native.optimize,
            .imports = &.{
                .{ .name = "zui", .module = zui },
                .{ .name = "native", .module = native },
            },
        }),
    });
    b.step("portal-demo", "Build the window that follows the desktop portal's color scheme and asks it for a file into zig-out/bin").dependOn(&b.addInstallArtifact(demo, .{}).step);
}

/// Returns the desktop portal's module, which imports the core and the
/// D-Bus client and links nothing. Every call returns the same module.
pub fn module(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    if (b.package.modules.get("portal")) |portal| return portal;
    return b.addModule("portal", .{
        .root_source_file = b.path("src/backend/linux/portal/root.zig"),
        .target = zui.resolved_target orelse b.graph.host,
        .optimize = zui.optimize orelse .debug,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "dbus", .module = dbusModule(b, zui) },
        },
    });
}

/// The D-Bus client, which `build/native.zig` makes under the same name.
/// Whichever file asks first makes it, so the build has one.
fn dbusModule(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    if (b.package.modules.get("dbus")) |bus| return bus;
    return b.addModule("dbus", .{
        .root_source_file = b.path("src/backend/linux/dbus/root.zig"),
        .target = zui.resolved_target orelse b.graph.host,
        .optimize = zui.optimize orelse .debug,
    });
}
