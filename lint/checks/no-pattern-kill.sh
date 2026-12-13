#!/bin/sh
# usage: no-pattern-kill.sh [file...]
#
# Fails when a script or a recipe finds processes by a name or a pattern
# that the processes of other checkouts match: `pkill` or `killall` in a
# shell script, a recipe or a Python file, and in a shell script a `pgrep`
# that is neither by a parent (`-P`) nor by a pattern that starts at a path.
#
# Every lane and the lander run the same commands, each in a checkout of
# its own. On 2026-12-12 lane text-select ran `pkill -f` on the command line
# of `zig build test` to stop its own run, and ended the test step of the
# landing of lane text-area in the main checkout. The same day lane video
# committed a probe that found its player with `pgrep -n -f` on a command
# line that the compositor running it carried too, so that only `-n` picked
# the player. The hook of `.claude/settings.json` refuses such a command
# when an agent types it, and this check refuses it in a file, where the
# hook sees only the name of the script. `.audit/swarm/own.py` reads the
# shell for both.
#
# With files named, it reads those. With none, it reads every shell script,
# Python file and recipe that git tracks or would add. Run from the
# repository root.
set -u

if [ $# -gt 0 ]; then
    files=$(printf '%s\n' "$@")
else
    files=$({
        git ls-files
        git ls-files --others --exclude-standard
    } | sort -u | grep -E -e '\.(sh|py)$' -e '^\.claude/skills/.*\.md$')
fi

# own.py names the programs it refuses.
printf '%s\n' "$files" | grep -v -x -F '.audit/swarm/own.py' | tr '\n' '\0' |
    xargs -0 python3 -I .audit/swarm/own.py check || exit 1
