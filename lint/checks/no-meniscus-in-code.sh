#!/bin/sh
# usage: no-meniscus-in-code.sh [file...]
#
# Fails when zui's code names Meniscus: a file under `src/` or `build/`, or
# `build.zig`. Meniscus, the design language of the owner's Matrix client,
# is a product of zui's CSS engine and not a thing forced into it
# (`docs/roadmap.md`, "Decisions the owner made"). Its glass, paper, droplet
# and frost are sheets that any program can take, drawn by CSS features as
# their specifications define them. A type, a constant, a preset, a branch
# or a comment in zui's code that names Meniscus means the engine draws
# Meniscus by special case, which no other design and no other program gets.
#
# A reference page under `tests/reftest/` may name it, since a page is a
# sheet that the engine renders, as may a brief or a probe. So may
# `build/checks.zig`, which runs this script by its name.
#
# With files named, it reads those. With none, it reads every file git
# tracks or would add. Run from the repository root.
set -u

if [ $# -gt 0 ]; then
    files=$(printf '%s\n' "$@")
else
    files=$({
        git ls-files
        git ls-files --others --exclude-standard
    } | sort -u)
fi

hits=$(printf '%s\n' "$files" | grep -E -e '^(src|build)/' -e '^build\.zig$' | grep -v -x -F -e build/checks.zig |
    while IFS= read -r file; do
        [ -f "$file" ] && grep -n -H -I -i -e 'meniscus' "$file"
    done | cut -c1-160)

if [ -n "$hits" ]; then
    echo "These lines of zui's code name Meniscus:" >&2
    printf '%s\n' "$hits" | sed 's/^/  /' >&2
    echo "Meniscus is a product of the CSS engine (docs/roadmap.md, \"Decisions the owner made\"). Build the CSS feature it needs as its specification defines it, name that specification in the code, and keep Meniscus's values in its sheet or in a page under tests/reftest/." >&2
    exit 1
fi
