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

# Steps that had no entry when this check was written. A lane is writing
# each. Take a step off this list in the change that gives it an entry, and
# delete the list with its last step. Add nothing to it.
known_gaps="bench test-vulkan vulkan-demo wayland-demo test-wayland test-xkb test-text-stack"

is_known_gap() {
    case " $known_gaps " in
    *" $1 "*) return 0 ;;
    esac
    return 1
}

status=0
for step in "$@"; do
    case $step in
    # zui installs nothing of its own through these two.
    install | uninstall) continue ;;
    esac
    if grep -q -r --include='*.md' -E -e "zig build $step([^A-Za-z0-9_-]|\$)" "$map"; then
        if is_known_gap "$step"; then
            echo "lint/checks/steps-in-map.sh: the step \`$step\` has an entry in the verification map now. Take it off \`known_gaps\` in this script." >&2
            status=1
        fi
    elif ! is_known_gap "$step"; then
        echo "$map: no file names \`zig build $step\`. Add a file there for what the step lets a person do, in the form $map/README.md describes, with the commands you ran. Or name the step in the file of the feature it belongs to." >&2
        status=1
    fi
done

for step in $known_gaps; do
    case " $* " in
    *" $step "*) ;;
    *)
        echo "lint/checks/steps-in-map.sh: \`$step\` is on \`known_gaps\` and is no build step. Take it off the list." >&2
        status=1
        ;;
    esac
done
exit "$status"
