//! How the build runs a test binary: each time it is asked to, never from
//! the cache.
//!
//! A cached run prints `cached` where the count of tests would be, so a
//! proof that reads the count had to point the build at an empty cache and
//! rebuild every library first, and sixteen recipes of the verification map
//! did. A test that reads the machine, such as a display, a GPU or an
//! environment variable, also answers for this run only. The binary still
//! builds from the cache as any artifact does. Only its run is repeated,
//! which takes seconds.
//!
//! The run is a `std.Build.Step.Run` with `has_side_effects` set, the field
//! that std/Build/Step/Run.zig gives for a run whose result must not be
//! cached.

const std = @import("std");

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

/// A run that sets or drops a variable takes its whole environment from
/// the one that the build was configured in, which Zig keeps in its cache,
/// and not from the command that runs it. On 2026-12-01 a `zig build --help`
/// on the owner's desktop configured a worktree, and the keyboard tests then
/// ran with the desktop's Wayland display, X display and session bus,
/// though `capture.sh` of the `verify-zui` skill had given them dead ones.
/// So such a run gets the same dead ones here: a display and a session bus
/// that nothing serves, and no X display. A Wayland client falls back to
/// `wayland-0` when the variable is unset, so it is set, not dropped.
fn isolate(step: *std.Build.Step.Run) void {
    step.setEnvironmentVariable("WAYLAND_DISPLAY", "zui-verify-no-display");
    step.setEnvironmentVariable("DBUS_SESSION_BUS_ADDRESS", "unix:path=/nonexistent/zui-verify-no-bus");
    inline for (.{ "DISPLAY", "XAUTHORITY", "AT_SPI_BUS_ADDRESS" }) |name| step.removeEnvironmentVariable(name);
}
