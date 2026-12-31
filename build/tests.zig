//! How the build runs a test binary: each time it is asked to, never from
//! the cache, so that every run prints its count of tests and a test that
//! reads the machine, such as a display, a GPU or an environment variable,
//! answers for this run. The binary still builds from the cache. The run is
//! a `std.Build.Step.Run` with `has_side_effects` set.
//!
//! The library's tests are two programs, `library` and `tables`.

const std = @import("std");

/// The program of the tests of `zui`, or of those that match `filters`.
pub fn library(b: *std.Build, zui: *std.Build.Module, filters: []const []const u8) *std.Build.Step.Compile {
    return b.addTest(.{ .name = "zui", .root_module = zui, .filters = filters, .test_runner = runnerOf(b, filters) });
}

/// The runner of a program with the tests that match `filters`, null for
/// std's own.
///
/// Std's test runner has `std.testing.allocator` keep a stack trace of each
/// allocation and each free, which takes a third of the time of a whole run. So
/// a whole run has a runner that keeps none and still fails a test that leaks,
/// frees twice or writes after a free. With `filters` it is std's own, which
/// says where the memory came from.
fn runnerOf(b: *std.Build, filters: []const []const u8) ?std.Build.Step.Compile.TestRunner {
    return if (filters.len == 0) .{ .path = untracedRunner(b), .mode = .server } else null;
}

/// Std's test runner with no stack traces of allocations and with
/// `part_option`, which `main` writes from the installed one, so that it never
/// falls behind it.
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

/// The argument that `runSplit` gives a test program: with `--part=2/4` it
/// runs its second test and every fourth one after it.
const part_option =
    \\        } else if (std.mem.startsWith(u8, arg, "--part=")) {
    \\            const number, const count = std.mem.cutScalar(u8, arg["--part=".len..], '/') orelse
    \\                @panic("unable to parse --part command line argument");
    \\            const first = std.fmt.parseUnsigned(usize, number, 10) catch
    \\                @panic("unable to parse --part command line argument");
    \\            const stride = std.fmt.parseUnsigned(usize, count, 10) catch
    \\                @panic("unable to parse --part command line argument");
    \\            var part: std.ArrayList(std.lang.TestFn) = .empty;
    \\            var i = first - 1;
    \\            while (i < builtin.test_functions.len) : (i += stride)
    \\                part.append(std.heap.page_allocator, builtin.test_functions[i]) catch @panic("OOM");
    \\            builtin.test_functions = part.items;
    \\
;

/// Reads std's test runner from the first argument, and writes to the second
/// the same with `stack_trace_frames` of its allocators at zero and with
/// `part_option`.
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
    // A program that is told its part then panics at the argument.
    const next_option = "        } else if (std.mem.startsWith(u8, arg, \"--cache-dir\")) {";
    if (std.mem.find(u8, runner, next_option) == null) std.log.warn("std's test runner has no `{s}`, so no test program runs a part of its tests", .{next_option});
    const parted = try std.mem.replaceOwned(u8, arena, untraced, next_option, part_option ++ next_option);
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = parted });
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

/// What `runSplit` runs.
pub const Split = struct {
    /// The program's name.
    name: []const u8,
    root_module: *std.Build.Module,
    filters: []const []const u8,
    /// How many processes share the tests.
    count: usize,
};

/// The steps that run the tests of a module, each in a process of its own,
/// and all at once. A step takes every `count`th test, so that slow tests that
/// stand together in a file spread over the steps, and has its part in its
/// name. The first line of `--summary all` adds up the counts of all. With
/// filters one step runs every test that matches.
pub fn runSplit(b: *std.Build, split: Split) []const *std.Build.Step.Run {
    const tests = b.addTest(.{ .name = split.name, .root_module = split.root_module, .filters = split.filters, .test_runner = runnerOf(b, split.filters) });
    const count = if (split.filters.len == 0) split.count else 1;
    const steps = b.allocator.alloc(*std.Build.Step.Run, count) catch @panic("OOM");
    for (steps) |*step| step.* = run(b, tests);
    if (count > 1) for (steps, 1..) |step, number| {
        step.setName(b.fmt("{s} {d} of {d}", .{ step.step.name, number, count }));
        step.addArg(b.fmt("--part={d}/{d}", .{ number, count }));
    };
    return steps;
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
