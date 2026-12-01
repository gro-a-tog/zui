#!/bin/sh
# usage: no-scratch-paths.sh [file...]
#
# Fails when a tracked file names a path in an agent session's scratch
# directory. Such a directory is emptied when the session ends or the machine
# restarts, so a document that cites it as evidence cites nothing. Evidence
# belongs in the repository: a probe under `.audit/probes/`, a run under
# `.verify/`.
#
# `.audit/` is left out, since it records what was done, where, at the time,
# except `.audit/probes/`: a probe is evidence that someone runs again, and a
# probe that reads or writes a scratch path runs nowhere else.
#
# It also fails when a recipe of the verification map names a fixed path
# under `.verify/`. Git ignores that directory, so the file is in the one
# checkout that made it and in no other. The web benchmark's recipe read
# `.verify/web-bench-final/runs.jsonl`, which only an old lane's worktree
# held. A recipe writes under `$RUN` and reads what another run made from a
# file committed under `.audit/probes/`.
#
# Run from the repository root.
set -u

# In two parts, so that this script does not find itself.
scratch='/tmp/''claude-'
recipes=.claude/skills/verify-zui/features
# A path below .verify/, which `RUN=$PWD/.verify/$(date ...)` is not.
fixed_verify='\.verify/[A-Za-z0-9_-]'

if [ $# -gt 0 ]; then
    # Named files, for a look at one before it is committed.
    hits=$(grep -n -H -I -F -e "$scratch" "$@" | cut -c1-160)
    fixed=$(for file in "$@"; do
        case $file in
        *"$recipes"/*.md) grep -n -H -E -e "$fixed_verify" "$file" ;;
        esac
    done | cut -c1-160)
else
    # Two searches, because in a pathspec an exclusion wins over an inclusion.
    hits=$({
        git grep -n -I -F -e "$scratch" -- . ':!.audit'
        git grep -n -I -F -e "$scratch" -- .audit/probes
    } | cut -c1-160)
    fixed=$(grep -n -H -E -e "$fixed_verify" "$recipes"/*.md | cut -c1-160)
fi
status=0
if [ -n "$hits" ]; then
    echo "These lines name a session's scratch directory, which does not last:" >&2
    printf '%s\n' "$hits" | sed 's/^/  /' >&2
    echo "Copy what they cite into .audit/probes/ and name that path. A probe names its files relative to its own directory." >&2
    status=1
fi
if [ -n "$fixed" ]; then
    echo "These lines of a recipe name a fixed path under .verify/, which git ignores, so one checkout has the file and no other does:" >&2
    printf '%s\n' "$fixed" | sed 's/^/  /' >&2
    echo "Write what the run makes under \$RUN, and read what another run made from a file committed under .audit/probes/. $recipes/README.md has the rule." >&2
    status=1
fi
exit "$status"
