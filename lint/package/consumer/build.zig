const std = @import("std");

pub fn build(b: *std.Build) void {
    const zui = b.dependency("zui", .{});
    const exe = b.addExecutable(.{
        .name = "consumer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("main.zig"),
            .target = b.graph.host,
            .imports = &.{.{ .name = "zui", .module = zui.module("zui") }},
        }),
    });
    b.installArtifact(exe);
}
