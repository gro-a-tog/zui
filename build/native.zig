//! The build steps of the native backend and the examples that open a window with it.

const std = @import("std");

/// The programs under `examples/`. Each is `examples/<name>.zig`, and the
/// step `example-<name>` builds it into `zig-out/bin/example-<name>`.
const examples = [_][]const u8{
    "boxes",
    "cards",
    "chat",
    "clock",
    "counter",
    "drag",
    "field",
    "focus",
    "glass",
    "icons",
    "images",
    "inspector",
    "menu",
    "notes",
    "panel",
    "paragraph",
    "paths",
    "popup",
    "scroll",
    "sheet",
    "styled",
    "table",
    "todo",
    "window",
    "worker",
};

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // The backend's own code runs only against a compositor and a GPU. The
    // loop it plugs into is tested in the core, on the testing backend.
    const native = module(b, zui);
    addScreenReader(b, zui, test_step);
    @import("portal.zig").add(b, zui, test_step);

    for (examples) |name| {
        const exe = b.addExecutable(.{
            .name = b.fmt("example-{s}", .{name}),
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("examples/{s}.zig", .{name})),
                .target = native.resolved_target,
                .optimize = native.optimize,
                .imports = &.{
                    .{ .name = "zui", .module = zui },
                    .{ .name = "native", .module = native },
                },
            }),
        });
        b.step(
            b.fmt("example-{s}", .{name}),
            b.fmt("Build examples/{s}.zig, which opens a window, into zig-out/bin", .{name}),
        ).dependOn(&b.addInstallArtifact(exe, .{}).step);
    }

    // The todo example's test drives its views on the testing backend, with
    // no display. The file imports the native backend for `main`, so the
    // test links the backend's libraries and has a step of its own.
    const todo_test = b.addTest(.{
        .name = "example-todo-test",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/todo.zig"),
            .target = native.resolved_target,
            .optimize = native.optimize,
            .imports = &.{
                .{ .name = "zui", .module = zui },
                .{ .name = "native", .module = native },
            },
        }),
    });
    b.step("test-todo", "Run the test of examples/todo.zig, which opens no window").dependOn(&@import("tests.zig").run(b, todo_test).step);
}

/// The screen reader provider and the D-Bus client under it. Their own
/// tests need nothing from the system and run in the shared step. The tests
/// that start a bus need `dbus-daemon`, and the test that the native backend
/// declares the provider links the backend's libraries, so they have a step
/// of their own.
fn addScreenReader(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    const tests = @import("tests.zig");
    const bus = dbusModule(b, zui);
    test_step.dependOn(&tests.run(b, b.addTest(.{ .name = "dbus", .root_module = bus })).step);
    const provider = atspiModule(b, zui);
    test_step.dependOn(&tests.run(b, b.addTest(.{ .name = "atspi", .root_module = provider })).step);

    const bus_tests = b.addTest(.{
        .name = "dbus-bus",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/backend/linux/dbus/bus_test.zig"),
            .target = bus.resolved_target,
            .optimize = bus.optimize,
            .imports = &.{.{ .name = "dbus", .module = bus }},
        }),
    });
    const provider_tests = b.addTest(.{
        .name = "atspi-bus",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/backend/linux/atspi/provider_test.zig"),
            .target = bus.resolved_target,
            .optimize = bus.optimize,
            .imports = &.{
                .{ .name = "atspi", .module = provider },
                .{ .name = "dbus", .module = bus },
                .{ .name = "zui", .module = zui },
            },
        }),
    });
    const native_tests = b.addTest(.{ .name = "native", .root_module = module(b, zui) });
    const step = b.step("test-atspi", "Run the tests of the D-Bus client and the screen reader provider that start a bus with dbus-daemon, and the native backend's test that it declares the provider");
    step.dependOn(&tests.run(b, bus_tests).step);
    step.dependOn(&tests.run(b, provider_tests).step);
    step.dependOn(&tests.run(b, native_tests).step);
}

/// Returns the D-Bus client, a module with no import and nothing linked.
/// Every call returns the same module.
fn dbusModule(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    if (b.modules.get("dbus")) |bus| return bus;
    return b.addModule("dbus", .{
        .root_source_file = b.path("src/backend/linux/dbus/root.zig"),
        .target = zui.resolved_target orelse b.graph.host,
        .optimize = zui.optimize orelse .debug,
    });
}

/// Returns the screen reader provider, which imports the D-Bus client and
/// the core and links nothing. Every call returns the same module.
fn atspiModule(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    if (b.modules.get("atspi")) |provider| return provider;
    return b.addModule("atspi", .{
        .root_source_file = b.path("src/backend/linux/atspi/root.zig"),
        .target = zui.resolved_target orelse b.graph.host,
        .optimize = zui.optimize orelse .debug,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "dbus", .module = dbusModule(b, zui) },
        },
    });
}

/// Returns the module whose root is `src/backend/native/root.zig`, the backend an app hands
/// to `zui.App`. It imports the core as `zui`, and a compilation that
/// includes it links libc, wayland-client, xkbcommon, Vulkan, Fontconfig,
/// FreeType and HarfBuzz. Every call returns the same module, which a
/// project that depends on zui finds under the name `native`.
pub fn module(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    if (b.modules.get("native")) |native| return native;
    return b.addModule("native", .{
        .root_source_file = b.path("src/backend/native/root.zig"),
        .target = zui.resolved_target orelse b.graph.host,
        .optimize = zui.optimize orelse .debug,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "wayland", .module = @import("wayland.zig").module(b, zui) },
            .{ .name = "vulkan", .module = @import("vulkan.zig").module(b, zui) },
            .{ .name = "text", .module = @import("text.zig").module(b, zui) },
            .{ .name = "atspi", .module = atspiModule(b, zui) },
            .{ .name = "portal", .module = @import("portal.zig").module(b, zui) },
        },
    });
}
