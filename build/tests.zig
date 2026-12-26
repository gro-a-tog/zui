//! How the build runs a test binary: each time it is asked to, never from
//! the cache, so that every run prints its count of tests and a test that
//! reads the machine, such as a display, a GPU or an environment variable,
//! answers for this run. The binary still builds from the cache. The run is
//! a `std.Build.Step.Run` with `has_side_effects` set.
//!
//! The library's tests are two programs, `library` and `tables`.

const std = @import("std");

/// The program of the tests of `zui`, or of those that match `filters`.
///
/// Std's test runner has `std.testing.allocator` keep a stack trace of each
/// allocation and each free, which takes a third of the time of a whole run. So
/// a whole run has a runner that keeps none and still fails a test that leaks,
/// frees twice or writes after a free. With `filters` it is std's own, which
/// says where the memory came from.
pub fn library(b: *std.Build, zui: *std.Build.Module, filters: []const []const u8) *std.Build.Step.Compile {
    return b.addTest(.{
        .name = "zui",
        .root_module = zui,
        .filters = filters,
        .test_runner = if (filters.len == 0) .{ .path = untracedRunner(b), .mode = .server } else null,
    });
}

/// Std's test runner with no stack traces of allocations, which `main` writes
/// from the installed one, so that it never falls behind it.
fn untracedRunner(b: *std.Build) std.Build.LazyPath {
    const writer = b.addExecutable(.{
        .name = "untraced-runner",
        .root_module = b.createModule(.{
            .root_source_file = b.path("build/tests.zig"),
            .target = b.graph.host,
            .optimize = .debug,
        }),
    });
    const write = b.addRunArtifact(writer);
    write.addFileArg(std.Build.LazyPath.zig_lib.path(b, "compiler/test_runner.zig"));
    return write.addOutputFileArg("test_runner.zig");
}

/// Reads std's test runner from the first argument, and writes to the second
/// the same with `stack_trace_frames` of its allocators at zero.
pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const cwd = std.Io.Dir.cwd();
    const runner = try cwd.readFileAlloc(init.io, args[1], arena, .limited(1 << 20));
    const option = ".check_write_after_free = true,";
    // Another std may name the option otherwise. The tests then run as slowly
    // as std has them.
    if (std.mem.find(u8, runner, option) == null) std.log.warn("std's test runner has no `{s}`, so each allocation of a test keeps a stack trace", .{option});
    const untraced = try std.mem.replaceOwned(u8, arena, runner, option, option ++ " .stack_trace_frames = 0,");
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = untraced });
}

/// The program of the tests of the files that `src/tables.zig` names, each of
/// which takes seconds, so that they run beside those of `library`. In the
/// safe mode std's test runner keeps no stack traces of allocations.
pub fn tables(b: *std.Build, target: std.Build.ResolvedTarget) *std.Build.Step.Compile {
    const root = b.createModule(.{
        .root_source_file = b.path("src/tables.zig"),
        .target = target,
        .optimize = .safe,
    });
    @import("unicode.zig").import(b.createNamespace(), root);
    return b.addTest(.{
        .name = "tables",
        .root_module = root,
        // The files that those import have tests of their own, which `library`
        // runs.
        .filters = &.{ "space.scenes.", "text.bidi.tables." },
        .use_llvm = false,
    });
}

/// A step that runs `tests` each time the build is asked to, so that
/// `--summary all` prints its count on every run.
pub fn run(b: *std.Build, tests: *std.Build.Step.Compile) *std.Build.Step.Run {
    const step = b.addRunArtifact(tests);
    step.has_side_effects = true;
    return step;
}

/// Sets `key` to `value` in the environment of a test run, as
/// `std.Build.Step.Run.setEnvironmentVariable` does, after `isolate`.
pub fn setVariable(step: *std.Build.Step.Run, key: []const u8, value: []const u8) void {
    isolate(step);
    step.setEnvironmentVariable(key, value);
}

/// Drops `key` from the environment of a test run, as
/// `std.Build.Step.Run.removeEnvironmentVariable` does, after `isolate`.
pub fn removeVariable(step: *std.Build.Step.Run, key: []const u8) void {
    isolate(step);
    step.removeEnvironmentVariable(key);
}

/// A run that sets or drops a variable takes its whole environment from the
/// one the build was configured in, which Zig caches, and not from the
/// command that runs it, so it may be a desktop's. Such a run gets a display
/// and a session bus that nothing serves, and no X display. A Wayland client
/// falls back to `wayland-0` when the variable is unset, so it is set.
fn isolate(step: *std.Build.Step.Run) void {
    step.setEnvironmentVariable("WAYLAND_DISPLAY", "zui-verify-no-display");
    step.setEnvironmentVariable("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent/zui-verify-no-bus");
    inline for (.{ "DISPLAY", "XAUTHORITY", "AT_SPI_BUS_ADDRESS" }) |name| step.removeEnvironmentVariable(name);
}
