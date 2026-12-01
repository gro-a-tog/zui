//! The build steps of the native backend and the examples that open a window with it.

const std = @import("std");

/// The programs under `examples/`. Each is `examples/<name>.zig`, and the
/// step `example-<name>` builds it into `zig-out/bin/example-<name>`.
const examples = [_][]const u8{
    "boxes",
    "clock",
    "counter",
    "icons",
    "paragraph",
    "scroll",
    "styled",
    "table",
    "todo",
};

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // The backend's own code runs only against a compositor and a GPU. The
    // loop it plugs into is tested in the core, on the testing backend.
    _ = test_step;
    const native = module(b, zui);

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
            // `build/vulkan.zig` adds the renderer before this file runs.
            .{ .name = "vulkan", .module = b.modules.get("vulkan").? },
            .{ .name = "text", .module = @import("text.zig").module(b, zui) },
        },
    });
}
