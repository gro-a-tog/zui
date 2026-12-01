#!/bin/sh
# usage: run-env.sh [file...]
#
# Fails when a build file sets or drops an environment variable of a run
# step with std.Build.Step.Run's own methods. Such a run takes its whole
# environment from the one that Zig caches when the build is first
# configured, not from the command that runs it. On 2026-12-01 a
# `zig build --help` on the owner's desktop configured a worktree, and the
# keyboard tests, which set XKB_LOG_LEVEL, then ran with the desktop's
# Wayland display, X display and session bus, though capture.sh of the
# verify-zui skill had given them dead ones. setVariable and removeVariable
# of build/tests.zig give such a run a display and a session bus that
# nothing serves first.
#
# With no file named, it reads build.zig and every file under build/ but
# build/tests.zig. Run from the repository root.
set -u

if [ $# -eq 0 ]; then
    set -- build.zig $(ls build/*.zig | grep -v '^build/tests\.zig$')
fi

hits=$(grep -n -E '\.(setEnvironmentVariable|removeEnvironmentVariable|getEnvMap|clearEnvironment)\(' "$@")
if [ -n "$hits" ]; then
    printf '%s\n' "$hits"
    echo "run-env.sh: set or drop a run's variable with setVariable or removeVariable of build/tests.zig, which keep a run off the desktop's display and session bus that Zig's cached environment may hold." >&2
    exit 1
fi
