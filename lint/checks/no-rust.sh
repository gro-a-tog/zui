#!/bin/sh
# usage: no-rust.sh [file...]
#
# Fails when Rust enters what zui ships: a Rust source, a cargo manifest, a
# lock file or a toolchain file outside the directories that hold rivals,
# or a build file that runs cargo or rustc, or fetches a crate.
#
# The owner takes no Rust software into zui or its app (`docs/roadmap.md`,
# "Decisions the owner made"). On 2026-12-01 the accessibility research
# offered AccessKit, built from Rust, and the owner chose a provider written
# in Zig. On 2026-12-02 an agent offered vodozemac for the Matrix client's
# encryption, and the owner chose Olm and Megolm written in Zig. Rust lives
# here only as a rival that zui is measured against: gpui and Tauri under
# `bench/`, and a probe's rival under `.audit/probes/<lane>/`. No step that
# another step depends on builds them.
#
# With files named, it reads those. With none, it reads every file git
# tracks or would add. Run from the repository root.
set -u

# Directories where a rival may keep Rust.
rivals='^(bench|\.audit/probes)/'
# Files that make a directory a Rust crate or toolchain.
rust_files='(^|/)([^/]+\.rs|Cargo\.toml|Cargo\.lock|rust-toolchain(\.toml)?)$'

if [ $# -gt 0 ]; then
    files=$(printf '%s\n' "$@")
else
    files=$({
        git ls-files
        git ls-files --others --exclude-standard
    } | sort -u)
fi

crates=$(printf '%s\n' "$files" | grep -E -e "$rust_files" | grep -v -E -e "$rivals")
# A build file names the programs it runs and the packages it fetches.
builds=$(printf '%s\n' "$files" | grep -E -e '(^|/)build\.zig(\.zon)?$' -e '^build/.*\.zig$' | grep -v -E -e "$rivals" |
    while IFS= read -r file; do
        [ -f "$file" ] && grep -n -H -E -e '"(cargo|rustc|rustup)"' -e 'crates\.io' "$file"
    done | cut -c1-160)

status=0
if [ -n "$crates" ]; then
    echo "These files put Rust into what zui ships:" >&2
    printf '%s\n' "$crates" | sed 's/^/  /' >&2
    status=1
fi
if [ -n "$builds" ]; then
    echo "These lines of a build file run cargo or rustc, or fetch a crate:" >&2
    printf '%s\n' "$builds" | sed 's/^/  /' >&2
    status=1
fi
if [ "$status" -ne 0 ]; then
    echo "zui takes no Rust software (docs/roadmap.md, \"Decisions the owner made\"). Write it in Zig, or take a Zig or C library from the forge as AGENTS.md says. A Rust rival that zui is measured against lives under bench/, or under .audit/probes/<lane>/ for a probe, and only a benchmark step builds it." >&2
fi
exit "$status"
