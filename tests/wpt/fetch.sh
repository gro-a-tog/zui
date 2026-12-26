#!/bin/sh
# usage: tests/wpt/fetch.sh
#
# Fetches the parts of web-platform-tests that the CSS reference tests need,
# at one pinned commit, into tests/wpt/upstream, which git ignores and no
# cache cleaner empties. Only `zig build wpt` reads it, and a project that
# fetches zui never does, since .paths of build.zig.zon names no part of
# tests/.
#
# It takes css/ and scroll-animations/css/, the tests, and fonts/, images/,
# common/ and resources/, which the tests name by absolute paths such as
# /fonts/ahem.css, and the two directories of encoding/ whose indexes
# encoding.zig reads, by a sparse checkout of one commit with no history and
# no blob outside those directories.
# Run it again after the commit below changes: it moves the checkout to it.
#
# Run from anywhere.
set -eu

commit=baaf9e6fc0c2124a7a89d2f473ac5616b7758d39
url=https://github.com/web-platform-tests/wpt
dir=$(cd "$(dirname "$0")" && pwd)/upstream

if [ ! -d "$dir/.git" ]; then
    mkdir -p "$dir"
    git -C "$dir" init -q
    git -C "$dir" remote add origin "$url"
fi
git -C "$dir" sparse-checkout set --cone css scroll-animations/css \
    fonts images common resources \
    encoding/legacy-mb-japanese/euc-jp encoding/legacy-mb-tchinese/big5
if [ "$(git -C "$dir" rev-parse -q --verify HEAD 2>/dev/null)" != "$commit" ]; then
    git -C "$dir" fetch -q --depth 1 --filter=blob:none origin "$commit"
    git -C "$dir" -c advice.detachedHead=false checkout -q "$commit"
fi
echo "web-platform-tests $(git -C "$dir" rev-parse HEAD) in $dir"
