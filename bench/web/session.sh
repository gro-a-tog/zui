#!/bin/sh
# usage: session.sh <state-dir> <command...>
#
# What run-web.sh gives compositor.sh to run inside the isolated
# compositor. It writes the wall clock in nanoseconds to
# <state-dir>/launch_ns just before it starts <command>, so that the time to
# the first frame leaves out the compositor's own start, and it sends what
# <command> prints on stdout to <state-dir>/out.jsonl. What it prints on
# stderr goes to the compositor's log, as compositor.sh arranges.
#
# The trap keeps the shell alive when compositor.sh stops the session, so
# that the exit code of <command> reaches the log.
set -eu
state=$1
shift
trap '' TERM
date +%s%N >"$state/launch_ns"
code=0
env -u DISPLAY "$@" >"$state/out.jsonl" || code=$?
echo "client exit $code" >&2
