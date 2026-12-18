#!/bin/sh
# usage: probe-builds.sh [script...]
#
# Fails when a shell script under `.audit/probes/` or
# `.claude/skills/verify-zui/` builds zui by hand, with a `-Mzui=` that
# makes `src/root.zig` a module of the compiler's command line. Such a
# command names none of the libraries zui imports, so it stops compiling
# whenever the core takes one: on 2026-12-08 `src/css/classes.zig` began to
# import svg2tvg, and six probes, which four recipes ran, failed with `no
# module named 'svg2tvg' available within module 'zui'` until 2026-12-18.
# `.audit/probes/probe-builds/build.sh` builds a probe's root file against
# zui as zui's own build gives it its imports.
#
# A probe that builds one file of zui that imports no module, as `-Mcss=`
# builds `src/css/syntax.zig`, is left alone.
#
# With no arguments it reads every shell script git tracks there. Run from
# the repository root.
set -u

if [ $# -gt 0 ]; then
    scripts=$*
else
    scripts=$(git ls-files -- '.audit/probes/*.sh' '.claude/skills/verify-zui/*.sh')
fi

status=0
for script in $scripts; do
    # A comment may tell the story of such a command.
    hits=$(grep -n -E -e '^[[:space:]]*[^#[:space:]].*-Mzui=' "$script" | cut -c1-160)
    [ -n "$hits" ] || continue
    echo "$script builds zui by hand:" >&2
    printf '%s\n' "$hits" | sed 's/^/  /' >&2
    status=1
done
if [ "$status" -ne 0 ]; then
    echo "A command that makes src/root.zig a module by hand names none of the libraries zui imports, and stops compiling when the core takes one. Build the probe with .audit/probes/probe-builds/build.sh <root.zig> <mode> <program>, or build.sh --object <root.zig> for a file that must not compile." >&2
fi
exit "$status"
