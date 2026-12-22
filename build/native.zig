//! The build steps of the native backend and the examples that open a window with it.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // The backend's own code runs only against a compositor and a GPU. The
    // loop it plugs into is tested in the core, on the testing backend.
    const native = module(b, zui);
    addScreenReader(b, zui, test_step);
    @import("portal.zig").add(b, zui, test_step);

    // A window whose GPU has no memory for its renderer, with the failures
    // injected. The tests draw with the GPU, so they have a step of their
    // own.
    const fallback_tests = b.addTest(.{ .name = "gpu-fallback", .root_module = b.createModule(.{
        .root_source_file = b.path("src/backend/native/fallback_test.zig"),
        .target = native.resolved_target,
        .optimize = native.optimize,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "native", .module = native },
        },
    }) });
    b.step("test-gpu-fallback", "Run the tests of a window that draws on the CPU while the GPU has no memory for its renderer, which need a GPU").dependOn(&@import("tests.zig").run(b, fallback_tests).step);

    // A project that fetches zui has no examples/, since .paths of
    // build.zig.zon leaves it out, and gets no example steps.
    for (exampleNames(b, "examples") orelse &.{}) |name| {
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

/// The programs in `directory`, a path from the build root: the name of
/// each `.zig` file there, sorted, so that the steps are the same on every
/// machine. Null when the directory is missing. Each is `<name>.zig`, and
/// the step `example-<name>` builds it into `zig-out/bin/example-<name>`.
/// An example is added by adding its file, and no list names it by hand, as
/// `pageNames` in build/reftest.zig lists the reference pages.
fn exampleNames(b: *std.Build, directory: []const u8) ?[]const []const u8 {
    const io = b.graph.io;
    var dir = b.package.root.openDir(io, directory, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => std.debug.panic("unable to open the examples in {s}: {t}", .{ directory, err }),
    };
    defer dir.close(io);
    // An example added, removed or renamed there configures the build again.
    b.dependOnDirectoryMetadata(b.path(directory));

    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch |err| std.debug.panic("unable to list {s}: {t}", .{ directory, err })) |entry| {
        if (entry.kind != .file) continue;
        const name = std.mem.cutSuffix(u8, entry.name, ".zig") orelse continue;
        names.append(b.allocator, b.graph.dupeString(name)) catch @panic("OOM");
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    return names.items;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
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
    if (b.package.modules.get("dbus")) |bus| return bus;
    return b.addModule("dbus", .{
        .root_source_file = b.path("src/backend/linux/dbus/root.zig"),
        .target = zui.resolved_target orelse b.graph.host,
        .optimize = zui.optimize orelse .debug,
    });
}

/// Returns the screen reader provider, which imports the D-Bus client and
/// the core and links nothing. Every call returns the same module.
fn atspiModule(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    if (b.package.modules.get("atspi")) |provider| return provider;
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
    if (b.package.modules.get("native")) |native| return native;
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
            .{ .name = "native_options", .module = optionsModule(b) },
        },
    });
}

/// Returns the module of the native backend's options, which inject
/// failures into the build of a window's Vulkan renderer and into the
/// images its draws make, so that a program shows what a window does when
/// the GPU has no memory for it. `module`
/// calls it once, as `optionsModule` in `tracy.zig` declares the options
/// of the trace once.
fn optionsModule(b: *std.Build) *std.Build.Module {
    const builds = b.option(u32, "gpu-failures", "Fail the first N builds of a window's Vulkan renderer with error.OutOfDeviceMemory, so that the window draws on the CPU until a later try builds it (see src/backend/native/Renderer.zig)") orelse 0;
    const first_draws = b.option(u32, "gpu-draw-failures", "Fail the first N first draws of a window's Vulkan renderer with error.OutOfDeviceMemory once they are done, so that the window goes back to the CPU after its swapchain exists") orelse 0;
    const images = b.option(u32, "gpu-image-failures", "Refuse the first N atlas pages and effect layers that a window's Vulkan renderer makes as it draws, as a GPU with no room refuses them, so that the window holds its frames until a try has room (see src/backend/vulkan/Renderer.zig)") orelse 0;
    const buffers = b.option(u32, "gpu-buffer-failures", "Refuse the first N buffers that a window's Vulkan renderer grows once it took the window over, a video's staging buffer among them, so that the window holds its frames until a try has room") orelse 0;
    const swapchains = b.option(u32, "gpu-swapchain-failures", "Refuse the first N swapchains that a window's Vulkan renderer makes again once it took the window over, at a resize or for a surface out of date, so that the window keeps its last frame until a try has room") orelse 0;
    const options = b.addOptions();
    options.addOption(u32, "gpu_failures", builds);
    options.addOption(u32, "gpu_draw_failures", first_draws);
    options.addOption(u32, "gpu_image_failures", images);
    options.addOption(u32, "gpu_buffer_failures", buffers);
    options.addOption(u32, "gpu_swapchain_failures", swapchains);
    return options.createModule();
}
