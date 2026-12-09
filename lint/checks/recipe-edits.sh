#!/bin/sh
# usage: recipe-edits.sh [file...]
#
# Fails when a step of a recipe in the verification map edits the source in
# a way that no longer changes it, or applies a patch that no longer
# applies. Such a step is a break: it edits the source, runs a test that
# must fail, and puts the file back. A test that still passes after an edit
# that matched nothing proves nothing, and the step goes stale that way
# whenever a lane moves the code it breaks without running the recipe. The
# damage recipe's scroll break edited a line of src/Window.zig after it had
# moved into compose in src/scene.zig, and two breaks of the timers recipe
# edited calls in src/app.zig after they had gained a `backend.` in front.
#
# The check runs each sed and perl edit as the step writes it, also inside
# `sh -c`, on copies of the files it names, in a directory of its own, and
# fails when a copy comes out the same or a file is gone. It runs `git apply --check` on each patch.
# An edit of a file under $RUN, which the run itself makes, is left alone.
#
# With no file named, it reads every recipe under the map. Run from the
# repository root.
set -u

if [ $# -eq 0 ]; then
    set -- .claude/skills/verify-zui/features/*.md
fi

exec python3 -I - "$@" <<'EOF'
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

SEPARATORS = {"&&", "||", ";", "|"}


def commands_of(span):
    """The argv of each command in a code span: the span itself, and each
    command of a `sh -c` script that the span runs."""
    try:
        words = shlex.split(span)
    except ValueError:
        return []
    commands = [words]
    for i, word in enumerate(words[:-2]):
        if word == "sh" and words[i + 1] == "-c":
            lexer = shlex.shlex(words[i + 2], posix=True, punctuation_chars=True)
            lexer.whitespace_split = True
            command = []
            for token in lexer:
                if token in SEPARATORS:
                    if command:
                        commands.append(command)
                    command = []
                else:
                    command.append(token)
            if command:
                commands.append(command)
    return commands


def is_edit(command):
    if command[:1] == ["sed"]:
        return "-i" in command[1:3]
    if command[:1] == ["perl"]:
        return any(re.fullmatch(r"-0?(777)?pi", word) for word in command[1:3])
    return command[:2] == ["git", "apply"]


def problem(command):
    """What is wrong with one edit, or None when it still edits its file."""
    if command[:2] == ["git", "apply"]:
        patch = command[-1]
        check = subprocess.run(["git", "apply", "--check", patch], capture_output=True, text=True)
        if check.returncode != 0:
            return f"its patch {patch} no longer applies: {check.stderr.strip().splitlines()[0] if check.stderr.strip() else 'git apply --check failed'}"
        return None
    target = command[-1]
    if "$" in target:
        return None
    if not os.path.isfile(target):
        return f"it edits {target}, which does not exist"
    # Every file the edit names is copied, under its own path, into a
    # directory that the edit then runs in, so that no file of the
    # repository is touched however many the edit names. A run that swapped
    # only the last word for a copy edited src/view.zig itself on
    # 2026-12-09, when a break named src/view.zig and src/element_state.zig.
    files = [word for word in command[1:] if os.path.isfile(word)]
    absolute = [name for name in files if os.path.isabs(name)]
    if absolute:
        return f"it edits {absolute[0]}, an absolute path, which a recipe cannot name"
    with tempfile.TemporaryDirectory() as work:
        for name in files:
            copy = os.path.join(work, name)
            os.makedirs(os.path.dirname(copy), exist_ok=True)
            shutil.copyfile(name, copy)
        run = subprocess.run(command, cwd=work, capture_output=True, text=True)
        if run.returncode != 0:
            return f"its edit of {' and '.join(files)} fails: {run.stderr.strip()[:120]}"
        for name in files:
            with open(name, "rb") as before, open(os.path.join(work, name), "rb") as after:
                if before.read() == after.read():
                    return f"its edit of {name} changes nothing, so the code it breaks has moved"
    return None


failures = 0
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
            step = line[4:line.index("**", 4)] if "**" in line[4:] else line[2:40]
            spans = line.split("`")[1::2]
            for span in spans:
                for command in commands_of(span):
                    if not is_edit(command):
                        continue
                    found = problem(command)
                    if found:
                        failures += 1
                        print(f"{path}:{number}: the step \"{step}\" proves nothing: {found}. Make the step edit the code as it is now.")
sys.exit(1 if failures else 0)
EOF
