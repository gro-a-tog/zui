#!/bin/sh
# Builds and runs a project that depends on zui as a fetched package, which
# holds only the files that `.paths` of build.zig.zon names. The package is
# an archive of the repository's index, so this tests what is staged.
# Run from anywhere.
#
# ZUI_LOCAL_PACKAGES names a directory of fetched packages, laid out as
# zig-pkg/ is, which the project takes instead of fetching them. It is for a
# dependency pinned at a commit that is not published yet.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(git -C "$here" rev-parse --show-toplevel)
global=$(zig env | sed -n 's/^ *\.global_cache_dir = "\(.*\)",$/\1/p')
work=$(mktemp -d "${TMPDIR:-/tmp}/zui-package.XXXXXX")
hash=
# The fetch keeps a copy of the package in the global cache, one for each
# tree tested, which nothing else will read. The shell leaves the directory
# it removes.
trap 'cd "$root"; rm -rf "$work"; [ -z "$hash" ] || rm -f "$global/p/$hash.tar.gz"' EXIT

git -C "$root" archive --format=tar.gz --prefix=zui/ -o "$work/zui.tar.gz" "$(git -C "$root" write-tree)"
cp -R "$here/consumer" "$work/consumer"
cd "$work/consumer"
# zig fetch unpacks the archive under "$global/tmp" and, when it fails to
# delete that copy, leaves it there and says so in a warning. It left 15 MB
# for each fetch on 2026-12-16, and `zig build lint` runs this probe, so
# the probe deletes the copy each warning names and prints the rest of what
# zig fetch said.
fetch() {
    zig fetch "$@" 2> "$work/fetch.err" || { cat "$work/fetch.err" >&2; return 1; }
    sed -n "s|^warning(fetch): failed to delete temporary directory \($global/tmp/\.tmp-[0-9a-f]*\): DirNotEmpty\$|\1|p" "$work/fetch.err" |
        while read -r left; do rm -rf "$left"; done
    grep -v '^warning(fetch): failed to delete temporary directory ' "$work/fetch.err" >&2 || true
}
hash=$(fetch "$work/zui.tar.gz")
fetch --save=zui "$work/zui.tar.gz"
if [ -n "${ZUI_LOCAL_PACKAGES:-}" ]; then
    mkdir -p zig-pkg
    cp -R "$ZUI_LOCAL_PACKAGES"/. zig-pkg/
fi
# A download may hang with its connection open, which zig waits for forever.
timeout 600 zig build --cache-dir "$root/.zig-cache/package-probe" || {
    code=$?
    [ $code -ne 124 ] || echo "error: the project did not build within ten minutes, as when a download hangs. Run the check again." >&2
    exit $code
}
./zig-out/bin/consumer
