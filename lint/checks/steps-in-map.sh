#!/bin/sh
# usage: steps-in-map.sh <build step>...
#
# Fails when a build step has no entry in the verification map. A step is
# something a person can run, and AGENTS.md says a change that adds one adds
# the commands that prove it. `build/checks.zig` hands this script every
# step `zig build -l` lists.
#
# Run from the repository root.
set -u

map=.claude/skills/verify-zui/features

status=0
for step in "$@"; do
    case $step in
    # zui installs nothing of its own through these two.
    install | uninstall) continue ;;
    esac
    if ! grep -q -r --include='*.md' -E -e "zig build $step([^A-Za-z0-9_-]|\$)" "$map"; then
        echo "$map: no file names \`zig build $step\`. Add a file there for what the step lets a person do, in the form $map/README.md describes, with the commands you ran. Or name the step in the file of the feature it belongs to." >&2
        status=1
    fi
done
exit "$status"
