#!/bin/sh
# usage: probe-patches.sh [patch...]
#
# Fails when a patch under `.audit/probes/` or
# `.claude/skills/verify-zui/breaks/` adds a line that calls
# `std.debug.print`. Such a patch printed when a stage of a program ran,
# and it stopped applying whenever its files moved: on 2026-12-02 lane
# startup-stall made startup-speed's patches again, and lanes portal and
# window-control made startup-stall's again, because `src/app.zig` had
# moved under them. A mark of `zui.trace` (`src/trace.zig`) stands in the
# source and moves with its code, and `-Dtrace-marks` prints it.
#
# A patch that a probe applies to a fixed past commit is left alone, since
# that commit never moves. The probe says so by checking the commit out
# first: a script in the probe's directory names the patch, or the
# directory the patch is in, and runs `git archive`, `git worktree add` or
# `git checkout` of the commit.
#
# With no arguments it reads every patch git tracks there. Run from the
# repository root.
set -u

if [ $# -gt 0 ]; then
    patches=$*
else
    patches=$(git ls-files -- '.audit/probes/*.patch' '.claude/skills/verify-zui/breaks/*.patch')
fi

# checks_out <patch>: whether a script of the patch's probe checks out a
# commit before it applies the patch.
checks_out() {
    case $1 in
    .audit/probes/*) ;;
    *) return 1 ;;
    esac
    probe=$(printf '%s\n' "$1" | cut -d/ -f1-3)
    name=$(basename "$1")
    dir=$(basename "$(dirname "$1")")
    for script in $(find "$probe" -name '*.sh' -type f); do
        grep -q -E 'git( -C [^ ]+)? (archive|worktree add|checkout [0-9a-f$])' "$script" || continue
        if grep -q -F -e "$name" "$script"; then return 0; fi
        if [ "$dir" != "$(basename "$probe")" ] && grep -q -F -e "$dir/" "$script"; then return 0; fi
    done
    return 1
}

status=0
for patch in $patches; do
    hits=$(grep -n -E '^\+[^+].*std\.debug\.print' "$patch" | cut -c1-160)
    [ -n "$hits" ] || continue
    checks_out "$patch" && continue
    echo "$patch adds prints to the source it is applied to:" >&2
    printf '%s\n' "$hits" | sed 's/^/  /' >&2
    status=1
done
if [ "$status" -ne 0 ]; then
    echo "A patch of prints stops applying when its files move. Put each print in the source as a mark of zui.trace (src/trace.zig), which -Dtrace-marks writes to stderr, and delete the patch. A patch for a fixed past commit stays when a script of its probe checks that commit out before it applies the patch." >&2
fi
exit "$status"
