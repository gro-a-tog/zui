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
