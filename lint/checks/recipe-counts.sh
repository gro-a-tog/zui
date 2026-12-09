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
# failed", and a break recipe names a test that must fail and gives how many
# fail as a floor too, "shows at least 2 failed": a break that a later lane's
# test also catches fails one more. On 2026-12-02 four breaks of the floats,
# positioning and layout gaps recipes said "shows 1 failed" or "shows 3
# failed" after other lanes had added tests that caught them as well.
#
# It also fails when a recipe quotes an exact count of instructions as what a
# command prints, such as `median 1092656 instructions`. Every lane that
# changes a frame, a layout or `style.Box` moves such a count, and the quote
# then fails a run that proves the feature as well as it ever did. Between
# 2026-12-01 and 2026-12-02 six commits did nothing but quote the new counts
# of a box's probes, the paragraph's and the sheet scene's, and a pass of the
# whole map found about thirty steps that printed something else. The cost
# itself has its guard: `zig build bench-check` against `bench/baseline.zon`.
# A recipe says what the count shows, such as that five runs print the same
# count or that one count is below another, and gives its size in prose with
# "about". A count read from a file kept under `.audit/probes/` does not
# move, and the prose may give it exactly.
#
# It also fails when a recipe gives a number of the benchmark's scenes,
# such as `every one of 22 scenes is within 0.1%`, in a quote or in its
# prose. A lane that adds a scene makes every such number stale: about
# forty recipes said 22 after the gradients scene made 23 on 2026-12-08,
# and one still said 16 from before the grid scenes were counted. A recipe
# says "every scene" or "each scene", and bench-check prints no count of
# them.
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
        # The prose between the quotes says how many a break fails.
        for (i = 1; i <= n; i += 2) {
            if (match(piece[i], /(^|[^a-z])shows? [0-9]+ failed|among [0-9]+ failures/)) {
                printf "%s:%d: %s\n", FILENAME, FNR, substr(piece[i], RSTART, RLENGTH)
                break
            }
        }
    }' "$@")
instructions=$(awk '
    {
        n = split($0, piece, "`")
        for (i = 2; i <= n; i += 2) {
            if (piece[i] ~ /[0-9] instructions/) {
                printf "%s:%d: `%s`\n", FILENAME, FNR, piece[i]
                break
            }
        }
    }' "$@")
# A number of scenes is stale in the prose as much as in a quote, so the
# whole line is read.
scenes=$(awk '
    match($0, /[0-9]+ scenes?([^a-z]|$)/) {
        printf "%s:%d: %s\n", FILENAME, FNR, substr($0, RSTART, RLENGTH)
    }' "$@")
status=0
if [ -n "$hits" ]; then
    echo "These lines pin an exact test count, which goes stale whenever any lane adds a test:" >&2
    printf '%s\n' "$hits" | sed 's/^/  /' >&2
    echo "Write the count as a floor, such as \"at least 40 passed and none failed\", and in a break recipe name a test that must fail and write \"shows at least 2 failed\". .claude/skills/verify-zui/features/README.md has the rule." >&2
    status=1
fi
if [ -n "$instructions" ]; then
    echo "These lines quote an exact count of instructions, which goes stale whenever any lane changes what the code costs:" >&2
    printf '%s\n' "$instructions" | sed 's/^/  /' >&2
    echo "Quote the words around the count, such as \`warm: 50 frames, median\`, say what the count shows, such as \"the same in all five runs\", and give its size in prose with \"about\". zig build bench-check guards the cost against bench/baseline.zon. .claude/skills/verify-zui/features/README.md has the rule." >&2
    status=1
fi
if [ -n "$scenes" ]; then
    echo "These lines give a number of the benchmark's scenes, which goes stale whenever a lane adds a scene:" >&2
    printf '%s\n' "$scenes" | sed 's/^/  /' >&2
    echo "Write \"every scene\" or \"each scene\", and quote bench-check as it prints, \`zui-bench: every scene is within 0.1% of ./bench/baseline.zon\`. .claude/skills/verify-zui/features/README.md has the rule." >&2
    status=1
fi
exit "$status"
