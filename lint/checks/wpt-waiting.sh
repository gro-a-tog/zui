#!/bin/sh
# usage: wpt-waiting.sh [waiting [passes]]
#
# Fails when `tests/wpt/waiting.txt` is no longer true or gives no reason.
# The file lists the tests of web-platform-tests that `tests/wpt/passes.txt`
# once recorded and that the owner let go, each under a `#` line that says
# what it waits for: a feature zui has not, or a test that contradicts its
# specification. Nothing else takes a line out of the record, since
# `zig build wpt` fails on a recorded test that no longer passes.
#
# A test in both files passes again: `zig build wpt -Dwpt-gains` recorded
# it, and the waiting list would go on saying that zui lacks what it now
# has. A test with no `#` line above its block tells a later reader nothing
# to act on.
#
# With no arguments it reads the two files of `tests/wpt/`. Run from the
# repository root.
set -u

waiting=${1:-tests/wpt/waiting.txt}
passes=${2:-tests/wpt/passes.txt}
[ -f "$waiting" ] || exit 0

status=0

paths() {
    sed -e 's/#.*//' -e 's/[[:space:]]*$//' -e 's/^[[:space:]]*//' "$1" | grep . | LC_ALL=C sort -u
}

waiting_paths=$(paths "$waiting")
passing_paths=$(paths "$passes")
both=$(printf '%s\n' "$waiting_paths" | grep -x -F -f /dev/fd/3 3<<EOF
$passing_paths
EOF
)
if [ -n "$both" ] && [ -n "$waiting_paths" ] && [ -n "$passing_paths" ]; then
    echo "These tests are in $waiting and in $passes, so they pass again:" >&2
    printf '%s\n' "$both" | sed 's/^/  /' >&2
    echo "Delete their lines from $waiting, and the comment above a block that is left empty." >&2
    status=1
fi

# A path whose block starts with no comment: the line before the first
# path of a block is blank, or the file starts with it.
bare=$(awk '
    /^[[:space:]]*$/ { reasoned = 0; next }
    /^[[:space:]]*#/ { reasoned = 1; next }
    !reasoned { print FILENAME ":" FNR ": " $0 }
' "$waiting")
if [ -n "$bare" ]; then
    echo "These tests of $waiting stand under no reason:" >&2
    printf '%s\n' "$bare" | sed 's/^/  /' >&2
    echo "Put a line that starts with # above each block, saying which feature the tests wait for or which section of a specification they contradict." >&2
    status=1
fi

exit $status
