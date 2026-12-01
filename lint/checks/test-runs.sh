#!/bin/sh
# usage: test-runs.sh [file...]
#
# Fails when a build file runs a test binary with `b.addRunArtifact` in
# place of `run` in build/tests.zig. A run from the cache prints `cached`
# where the count of tests would be, so sixteen recipes of the verification
# map pointed the build at an empty cache and rebuilt every library to read
# a count, and a test that reads the machine answered for an earlier run.
#
# With no file named, it reads build.zig and every file under build/. Run
# from the repository root.
set -u

if [ $# -eq 0 ]; then
    set -- build.zig build/*.zig
fi

hits=$(awk '
    FNR == 1 { split("", tests) }
    match($0, /const [a-z_][a-z0-9_]* = b\.addTest\(/) {
        name = substr($0, RSTART + 6, RLENGTH - 6)
        sub(/ = b\.addTest\($/, "", name)
        tests[name] = 1
    }
    match($0, /addRunArtifact\([a-z_][a-z0-9_]*\)/) {
        argument = substr($0, RSTART + 15, RLENGTH - 16)
        if (argument in tests) printf "%s:%d: %s\n", FILENAME, FNR, $0
    }' "$@")
if [ -n "$hits" ]; then
    echo "These lines run a test binary in a way the build may answer from its cache:" >&2
    printf '%s\n' "$hits" | sed 's/^/  /' >&2
    echo "Run it with @import(\"tests.zig\").run(b, tests) from build/tests.zig, which runs it each time and prints its count." >&2
    exit 1
fi
