#!/bin/sh
# usage: recipe-steps.sh [file...]
#
# Fails when a step of a recipe in the verification map gives a command that
# cannot run as written. A reader who runs one step alone, or a script that
# runs each step's commands, then skips the work or runs the wrong thing.
# Three shapes have done it:
#
# - A step that points at another step, as in "the same way" or "the three
#   commands of the step above". The keys of the counter recipe and the
#   break of the Wayland recipe were each skipped that way.
# - A command with a placeholder, as in `type '<line>'`,
#   `bench-<variant>` or `<other.png>`, whose value only the prose gives. A
#   run of every recipe typed the text `<line>` into the todo field, and a
#   later one could not run the images recipe's comparison, whose
#   placeholder held a dot that the pattern here did not allow.
# - A loop or a copy in prose, as in "for each of `explicit` and
#   `inherited`, run" or "copy `a` to `b`", which a script cannot see. The
#   paragraph comparison of the classes recipe and the corpus of the CSS
#   recipe could not be run that way.
# - A program under zig-out/bin that no step of the recipe builds, which
#   runs only when another recipe built it first. The text frame's
#   benchmark found no zui-bench in a fresh worktree, and the keyboard's
#   window got its demo from whichever recipe happened to build it.
# - A step that edits the source more times than it runs a test and puts
#   the file back, as "two more breaks, each undone with git checkout"
#   followed by two bare edits. A run of every recipe applied both and left
#   src/app.zig broken for the next recipe.
# - A path joined as `$PWD/$RUN`. SKILL.md sets RUN to an absolute path,
#   and on 2026-12-01 two runners given one found that the join doubled it:
#   a window's wait never ended, and a program ran from a directory that
#   did not exist.
#
# With no file named, it reads every recipe under the map. Run from the
# repository root.
set -u

if [ $# -eq 0 ]; then
    set -- .claude/skills/verify-zui/features/*.md
fi

hits=$(awk '
    FNR == 1 { driving = 0 }
    /^## Driving/ { driving = 1; next }
    /^## / { driving = 0 }
    driving && /^- \*\*/ {
        line = tolower($0)
        if (line ~ /the same way|of the step above|the commands above|the step before|as above|as before|likewise/)
            printf "%s:%d: points at another step: %s\n", FILENAME, FNR, substr($0, 1, 100)
        if (line ~ /for each of (`[^`]*`(, | and |, and )?)+(run `|`\$v\/)|for each line of|copy `[^`]*` to `/)
            printf "%s:%d: a loop or a copy in prose: %s\n", FILENAME, FNR, substr($0, 1, 100)
        # A placeholder counts only in a span that starts a command, since
        # a usage message that a program prints may show one.
        n = split($0, parts, "`")
        for (i = 2; i <= n; i += 2)
            if (parts[i] ~ /^(\$V\/|zig |sh |env |bench\/|git |sed |magick |python3 |for |cd |\.\/)/ && parts[i] ~ /<[a-z][a-z0-9|._-]*>/)
                printf "%s:%d: a placeholder in a command: %s\n", FILENAME, FNR, substr(parts[i], 1, 100)
        if ($0 ~ /\$PWD\/\$RUN/)
            printf "%s:%d: RUN is absolute, as SKILL.md of verify-zui sets it, so write $RUN for $PWD/$RUN: %s\n", FILENAME, FNR, substr($0, 1, 80)
        # Each edit of the source needs a test run and a restore of its own.
        edits = 0; restores = 0; captures = 0
        for (i = 2; i <= n; i += 2) {
            if (parts[i] ~ /^(sed -i|perl -0?pi|git apply)/) edits++
            if (parts[i] ~ /^git checkout/) restores++
            if (parts[i] ~ /^\$V\/capture\.sh/ || parts[i] ~ /^\$V\/compositor\.sh start .*capture\.sh/) captures++
        }
        if (edits > restores || edits > captures)
            printf "%s:%d: %d edits of the source against %d test runs and %d restores: %s\n", FILENAME, FNR, edits, captures, restores, substr($0, 1, 80)
        # Programs the steps run, and the steps they build, to compare at
        # the end of the file. zui-bench is what the step bench builds.
        rest = $0
        while (match(rest, /(^|[ `])zig-out\/bin\/[a-z0-9-]+/)) {
            program = substr(rest, RSTART, RLENGTH); sub(/^[ `]?zig-out\/bin\//, "", program)
            if (!(program in used)) { used[program] = FNR; order[++count] = program }
            rest = substr(rest, RSTART + RLENGTH)
        }
        rest = $0
        while (match(rest, /zig build [a-z0-9 -]+/)) {
            n_steps = split(substr(rest, RSTART + 10, RLENGTH - 10), names, " ")
            for (j = 1; j <= n_steps; j++) built[names[j]] = 1
            rest = substr(rest, RSTART + RLENGTH)
        }
    }
    function report(   k, program, step) {
        for (k = 1; k <= count; k++) {
            program = order[k]; step = program == "zui-bench" ? "bench" : program
            if (!(step in built)) printf "%s:%d: runs zig-out/bin/%s, which no step of this recipe builds\n", file, used[program], program
        }
        split("", used); split("", built); split("", order); count = 0
    }
    FNR == 1 && NR != 1 { report() }
    FNR == 1 { file = FILENAME }
    END { report() }' "$@")
if [ -n "$hits" ]; then
    echo "These steps give a command that cannot run as written:" >&2
    printf '%s\n' "$hits" | sed 's/^/  /' >&2
    echo "Write each command out in the step with its values, as a shell loop where it repeats, so that it runs alone. A list of inputs goes in a script under .audit/probes/. .claude/skills/verify-zui/features/README.md has the rule." >&2
    exit 1
fi
