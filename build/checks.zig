//! Checks on the repository that no linter makes. `zig build lint` runs
//! them with the linters, so that one command says whether a change may
//! land. Each check is a script that names the file to change when it fails.

const std = @import("std");

/// Adds the checks to `lint_step`. `build.zig` calls this last, so that
/// every step the other files under build/ add is already known.
pub fn add(b: *std.Build, lint_step: *std.Build.Step) void {
    // A scratch directory is emptied when its session ends, so nothing the
    // repository keeps may cite one.
    lint_step.dependOn(&script(b, "lint/checks/no-scratch-paths.sh").step);

    // A project that fetches zui gets only the files that `.paths` of
    // build.zig.zon names, and every other test runs inside the repository.
    lint_step.dependOn(&script(b, "lint/checks/package.sh").step);

    // A test run from the cache prints no count, so every test binary runs
    // through build/tests.zig, which runs it each time.
    lint_step.dependOn(&script(b, "lint/checks/test-runs.sh").step);

    // A run that sets a variable takes the environment Zig cached when the
    // build was configured, which may be the desktop's, so every such run
    // goes through build/tests.zig, which points it at dead ones first.
    lint_step.dependOn(&script(b, "lint/checks/run-env.sh").step);

    // zui takes no Rust software, so Rust lives only as a rival that the
    // benchmark measures.
    lint_step.dependOn(&script(b, "lint/checks/no-rust.sh").step);

    // Meniscus is a product of the CSS engine, so zui's code draws it by no
    // special case and never names it.
    lint_step.dependOn(&script(b, "lint/checks/no-meniscus-in-code.sh").step);

    // A release build folds functions whose code is the same into one, so
    // a function's address names no type, and a header keeps a type tag.
    lint_step.dependOn(&script(b, "lint/checks/no-function-identity.sh").step);

    // A test taken out of the record of web-platform-tests waits under its
    // reason, and leaves the list once it passes again.
    lint_step.dependOn(&script(b, "lint/checks/wpt-waiting.sh").step);
}

/// Runs a shell script from the repository root with everything it prints
/// on stderr, which the build runner prints when the step ends. A step that
/// inherits stdio holds the terminal while it runs
/// (`lib/compiler/Maker/Step/Run.zig`), so piped output lets the checks run
/// side by side. The step fails on any exit code but 0.
fn script(b: *std.Build, path: []const u8) *std.Build.Step.Run {
    const run = b.addSystemCommand(&.{ "sh", "-c", "exec sh \"$0\" \"$@\" 1>&2" });
    run.addFileArg(b.path(path));
    run.setCwd(b.path("."));
    run.has_side_effects = true;
    run.expectExitCode(0);
    return run;
}
