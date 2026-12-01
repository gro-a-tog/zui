#!/bin/sh
# usage: recipe-names.sh [file...]
#
# Fails when two recipes of the verification map give one name to something
# under $RUN: the files of a capture, the state directory of a compositor's
# session, or a file that a command writes. A run of several recipes in one
# evidence directory then keeps only the last recipe's files of that name.
# Two runners of the whole map hit it on 2026-12-01: fourteen recipes
# started their window in `$RUN/win`, whose cage.log the next session wrote
# over, and three wrote the capture `hover-off`.
#
# A name is the first part of a path under $RUN, without the `.cmd`, `.out`
# or `.exit` that capture.sh adds to it. A name in a shell loop counts once
# for each word that the loop runs over, as `bench-$v` in
# `for v in still one-cell; do` names `bench-still` and `bench-one-cell`.
#
# With no file named, it reads every recipe under the map. Run from the
# repository root.
set -u

if [ $# -eq 0 ]; then
    set -- .claude/skills/verify-zui/features/*.md
fi

exec python3 -I - "$@" <<'EOF'
import re
import sys

CAPTURE = re.compile(r"capture\.sh\s+\$RUN\s+([^\s`\"']+)")
UNDER_RUN = re.compile(r"\$\{?RUN\}?/((?:\\?\$\{?\w+\}?|[\w.-])+)")
LOOP = re.compile(r"for\s+(\w+)\s+in\s+([^;`]*?);\s*do\b")
CAPTURE_SUFFIX = re.compile(r"\.(cmd|out|exit)$")


def expand(name, loops):
    """The names that one name stands for: itself, or one for each word of
    each loop whose variable it holds."""
    names = [name]
    for variable, words in loops.items():
        pattern = re.compile(r"\$\{?" + variable + r"\}?(?!\w)")
        if pattern.search(name):
            names = [pattern.sub(lambda _, word=word: word, n) for n in names for word in words]
    return names


def names_in(span):
    """The names that one code span of a step gives under $RUN."""
    loops = {}
    for variable, words in LOOP.findall(span):
        # A loop over a command's output, such as `$(seq 96)`, names no file.
        if "$" not in words:
            loops[variable] = words.split()
    found = [match.group(1) for match in CAPTURE.finditer(span)]
    found += [match.group(1) for match in UNDER_RUN.finditer(span)]
    names = set()
    for name in found:
        for each in expand(name.replace("\\$", "$"), loops):
            names.add(CAPTURE_SUFFIX.sub("", each))
    return names


uses = {}
for path in sys.argv[1:]:
    driving = False
    with open(path) as recipe:
        for number, line in enumerate(recipe, 1):
            if line.startswith("## Driving"):
                driving = True
                continue
            if line.startswith("## "):
                driving = False
            if not (driving and line.startswith("- **")):
                continue
            for span in line.split("`")[1::2]:
                for name in names_in(span):
                    uses.setdefault(name, {}).setdefault(path, number)

shared = {name: recipes for name, recipes in uses.items() if len(recipes) > 1}
if shared:
    print("These names under $RUN belong to more than one recipe, so a run of those recipes in one evidence directory keeps only the last one's files:", file=sys.stderr)
    for name in sorted(shared):
        where = ", ".join(f"{path}:{number}" for path, number in shared[name].items())
        print(f"  {name}: {where}", file=sys.stderr)
    print("Give each recipe names of its own, such as `css-win` for the window of css.md, and change every step that reads the name. .claude/skills/verify-zui/features/README.md has the rule.", file=sys.stderr)
    sys.exit(1)
EOF
