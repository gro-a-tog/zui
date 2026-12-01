#!/bin/sh
# usage: no-scratch-paths.sh
#
# Fails when a tracked file names a path in an agent session's scratch
# directory. Such a directory is emptied when the session ends or the machine
# restarts, so a document that cites it as evidence cites nothing. Evidence
# belongs in the repository: a probe under `.audit/probes/`, a run under
# `.verify/`.
#
# `.audit/` is left out. It records what was done, where, at the time.
#
# Run from the repository root.
set -u

# In two parts, so that this script does not find itself.
scratch='/tmp/''claude-'

hits=$(git grep -n -I -F -e "$scratch" -- . ':!.audit' | cut -c1-160)
if [ -n "$hits" ]; then
    echo "These lines name a session's scratch directory, which does not last:" >&2
    printf '%s\n' "$hits" | sed 's/^/  /' >&2
    echo "Copy what they cite into .audit/probes/ and name that path." >&2
    exit 1
fi
