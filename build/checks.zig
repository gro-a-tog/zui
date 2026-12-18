//! Checks on the repository that no linter makes. `zig build lint` runs
//! them with the linters, so that one command says whether a change may
//! land. Each check is a script that names the file to change when it fails.

const std = @import("std");

/// Adds the checks to `lint_step`. `build.zig` calls this last, so that
/// every step the other files under build/ add is already known.
pub fn add(b: *std.Build, lint_step: *std.Build.Step) void {
    // The git hooks keep private names and attribution lines out of what
    // the repository publishes. Their test makes a repository of its own.
    lint_step.dependOn(&script(b, ".githooks/test.sh").step);

    // Every lane and the lander run the same commands, each in a checkout
    // of its own, so each stops and finds its processes by their ids. The
    // test of the scripts that see to it makes a repository and a lane.
    lint_step.dependOn(&script(b, ".audit/swarm/test.sh").step);
    lint_step.dependOn(&script(b, "lint/checks/no-pattern-kill.sh").step);

    // A build step is something a person can run, so the verification map
    // says how to prove each one.
    const steps_in_map = script(b, "lint/checks/steps-in-map.sh");
    steps_in_map.addArgs(b.package.top_level_steps.keys());
    lint_step.dependOn(&steps_in_map.step);

    // A scratch directory is emptied when its session ends, so nothing the
    // repository keeps may cite one.
    lint_step.dependOn(&script(b, "lint/checks/no-scratch-paths.sh").step);

    // An exact test count in a recipe goes stale whenever any lane adds a
    // test, so recipes state floors.
    lint_step.dependOn(&script(b, "lint/checks/recipe-counts.sh").step);

    // A recipe step that points at another step gets skipped by whoever
    // runs it alone, so each step gives its own commands.
    lint_step.dependOn(&script(b, "lint/checks/recipe-steps.sh").step);

    // A break that edits code which has moved breaks nothing, and its test
    // passes, so every edit a recipe makes must still change its file.
    lint_step.dependOn(&script(b, "lint/checks/recipe-edits.sh").step);

    // A runner gets a step's commands from step.py of verify-zui rather
    // than typing them, so every command must be one step.py finds.
    lint_step.dependOn(&script(b, "lint/checks/recipe-commands.sh").step);

    // Recipes that share a name under $RUN write over each other's
    // evidence when one run drives them all, so each name has one recipe.
    lint_step.dependOn(&script(b, "lint/checks/recipe-names.sh").step);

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

    // A patch of prints stops applying when its files move, so a probe
    // marks the stages it times with zui.trace in the source instead.
    lint_step.dependOn(&script(b, "lint/checks/probe-patches.sh").step);

    // A probe that builds zui by hand names none of zui's imports and stops
    // compiling when the core takes one, so it builds through the package
    // of .audit/probes/probe-builds/.
    lint_step.dependOn(&script(b, "lint/checks/probe-builds.sh").step);

    // The owner takes no Rust software into zui, so Rust lives only as a
    // rival that the benchmark or a probe measures.
    lint_step.dependOn(&script(b, "lint/checks/no-rust.sh").step);

    // Meniscus is a product of the CSS engine, so zui's code draws it by no
    // special case and never names it.
    lint_step.dependOn(&script(b, "lint/checks/no-meniscus-in-code.sh").step);

    // A release build folds functions whose code is the same into one, so
    // a function's address names no type, and a header keeps a type tag.
    lint_step.dependOn(&script(b, "lint/checks/no-function-identity.sh").step);

    // A test the owner let go of the record of web-platform-tests waits
    // under its reason, and leaves the list once it passes again.
    lint_step.dependOn(&script(b, "lint/checks/wpt-waiting.sh").step);
}

/// Runs a shell script from the repository root, with everything it prints
/// on stderr, which the build runner prints once the step ends, whether it
/// passed or failed. A step that writes to the terminal itself holds the
/// terminal while it runs (`lib/compiler/Maker/Step/Run.zig` locks stderr
/// for a step whose stdio it inherits), so until 2026-12-16 the checks and
/// the linter ran one after another; with their output piped, side by side.
/// The step fails on any exit code but 0, as before.
fn script(b: *std.Build, path: []const u8) *std.Build.Step.Run {
    const run = b.addSystemCommand(&.{ "sh", "-c", "exec sh \"$0\" \"$@\" 1>&2" });
    run.addFileArg(b.path(path));
    run.setCwd(b.path("."));
    run.has_side_effects = true;
    run.expectExitCode(0);
    return run;
}
