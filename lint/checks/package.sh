#!/bin/sh
# Fails when a project that fetches zui cannot build it. A fetched package
# holds only the files that `.paths` of build.zig.zon names, so zui's build
# may read nothing else while it configures or builds what a dependent
# imports. The probe in .audit/probes/package/ builds such a project from
# an archive of the index.
#
# Run from the repository root.
set -u

if ! out=$(.audit/probes/package/run.sh 2>&1); then
    # The reason, without the stack trace that follows a panic.
    reason=$(printf '%s\n' "$out" | grep -E '^(panic|error)[: ]|: error: ' | head -n 5)
    [ -n "$reason" ] || reason=$(printf '%s\n' "$out" | tail -n 15)
    printf '%s\n' "$reason" | sed 's/^/  /' >&2
    echo "A project that fetches zui cannot build it. Name each file that zui's build reads in .paths of build.zig.zon, or read it only in a step that a dependent never runs." >&2
    exit 1
fi
