#!/bin/sh
# usage: reference.sh <out-dir> <font-dir> <tests-dir>
#
# Runs reference.py on every <tests-dir>/*/test.html as the only client of an isolated headless compositor,
# the one the verify-zui skill uses, and waits for it to save a PNG of each
# page. Nothing appears on the desktop, and the owner's session is never
# used. Exits 1 when a page could not be rendered as asked.
set -eu

if [ $# -ne 3 ]; then
    sed -n '2p' "$0" >&2
    exit 2
fi
here=$(cd "$(dirname "$0")" && pwd)
compositor=$here/../../.claude/skills/verify-zui/scripts/compositor.sh
out=$1
mkdir -p "$out"
# The build keeps this directory between runs, so a page removed or renamed
# would leave its picture, and the run would fail for a page that is gone.
rm -f "$out/status" "$out"/*.png
state=$(mktemp -d "${TMPDIR:-/tmp}/zui-reftest.XXXXXX")
trap '"$compositor" stop "$state" >/dev/null 2>&1 || true; rm -rf "$state"' EXIT INT TERM

"$compositor" start "$state" -- python3 "$here/reference.py" "$out" "$2" "$3"/*/test.html >/dev/null
# cage exits when its only client does. WebKit renders every page in about
# 30 seconds alone. Beside the builds of a landing, or with
# ZUI_REFTEST_LAG set, it takes longer: beside 64 spinning loops on 2026-12-16
# it took more than 60 seconds (.audit/probes/reftest-clock/README.md).
pid=$(cat "$state/cage.pid")
tries=0
while kill -0 "$pid" 2>/dev/null; do
    tries=$((tries + 1))
    if [ $tries -gt 6000 ]; then
        echo "reference.sh: WebKit took more than 300 seconds; see the log below" >&2
        break
    fi
    sleep 0.05
done
if [ "$(cat "$out/status" 2>/dev/null)" != ok ]; then
    grep -v '^[0-9:.]* \[' "$state/cage.log" >&2 || true
    echo "reference.sh: the references were not all rendered" >&2
    exit 1
fi
