#!/bin/sh
# usage: recipe-counts.sh [file...]
#
# Fails when a recipe of the verification map pins an exact test count. Other
# lanes add tests, and every filtered run of the core also runs the core's
# unnamed test blocks, which grow as the core gains files. An exact count
# then goes stale with no change to the feature it proves, and the next
# agent to follow the recipe chases a difference that means nothing.
#
# A recipe states a count as a floor, such as "at least 40 passed and none
# failed", and a break recipe names a test that must fail.
#
# With no file named, it reads every recipe under the map. Run from the
# repository root.
set -u

if [ $# -eq 0 ]; then
    set -- .claude/skills/verify-zui/features/*.md
fi

# Only the text between a pair of backticks is a recipe's quote of what a
# command prints, so the even pieces of a line split at its backticks are the
# ones to read.
hits=$(awk '
    {
        n = split($0, piece, "`")
        for (i = 2; i <= n; i += 2) {
            if (piece[i] ~ /[0-9]+ pass/ || piece[i] ~ /[0-9]+\/[0-9]+ tests passed/) {
                printf "%s:%d: `%s`\n", FILENAME, FNR, piece[i]
                break
            }
        }
    }' "$@")
if [ -n "$hits" ]; then
    echo "These lines pin an exact test count, which goes stale whenever any lane adds a test:" >&2
    printf '%s\n' "$hits" | sed 's/^/  /' >&2
    echo "Write the count as a floor, such as \"at least 40 passed and none failed\", and name a test that must fail in a break recipe. .claude/skills/verify-zui/features/README.md has the rule." >&2
    exit 1
fi
