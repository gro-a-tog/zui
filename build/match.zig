//! The build steps of CSS selector matching: the program that times it per
//! element, which `.audit/probes/css-match/README.md` reads.
//!
//! The program is built in release mode with its own copy of zui in that
//! mode, as build/bench.zig builds the benchmark, since a module is compiled
//! in the mode it was made with. It counts instructions with the counter of
//! the benchmark, bench/zui/Counter.zig, as a module of its own.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    _ = test_step;
    const target = zui.resolved_target.?;
    const zui_fast = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = .fast,
    });
    @import("core.zig").addImports(b, zui_fast);
    const counter = b.createModule(.{
        .root_source_file = b.path("bench/zui/Counter.zig"),
        .target = target,
        .optimize = .fast,
    });
    const exe = b.addExecutable(.{
        .name = "match-time",
        .root_module = b.createModule(.{
            .root_source_file = b.path(".audit/probes/css-match/time.zig"),
            .target = target,
            .optimize = .fast,
            .imports = &.{
                .{ .name = "zui", .module = zui_fast },
                .{ .name = "Counter", .module = counter },
            },
        }),
    });
    const step = b.step("match-time", "Build the program that times CSS selector matching per element into zig-out/bin");
    step.dependOn(&b.addInstallArtifact(exe, .{}).step);
}
