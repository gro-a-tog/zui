#!/bin/sh
# usage: recipe-steps.sh [file...]
#
# Fails when a step of a recipe in the verification map points at another
# step instead of giving its own commands, as in "the same way" or "the
# three commands of the step above". A reader who runs one step alone, or a
# script that runs each step's commands, then skips the work: the keys of
# the counter recipe and the break of the Wayland recipe were each skipped
# that way.
#
# With no file named, it reads every recipe under the map. Run from the
# repository root.
set -u

if [ $# -eq 0 ]; then
    set -- .claude/skills/verify-zui/features/*.md
fi

hits=$(awk '
    FNR == 1 { driving = 0 }
    /^## Driving/ { driving = 1; next }
    /^## / { driving = 0 }
    driving && /^- \*\*/ {
        line = tolower($0)
        if (line ~ /the same way|of the step above|the commands above|the step before|as above|as before|likewise/)
            printf "%s:%d: %s\n", FILENAME, FNR, substr($0, 1, 120)
    }' "$@")
if [ -n "$hits" ]; then
    echo "These steps point at another step instead of giving their own commands:" >&2
    printf '%s\n' "$hits" | sed 's/^/  /' >&2
    echo "Write each command out in the step, so that it runs alone. .claude/skills/verify-zui/features/README.md has the rule." >&2
    exit 1
fi
