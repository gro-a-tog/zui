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
# It also fails when the edits of a break leave a Zig file that `zig
# ast-check` refuses, as one with a parameter or a constant that nothing
# reads any more. Such a break stops the build, so its command exits 1 as
# the step says while no test has run, and the step proves nothing. Five
# repairs between 2026-12-08 and 2026-12-11 fixed ten breaks that this check
# refuses at the commit before each: three each in the recipes
# motion-departures (10723a0a) and inline-layout (33140005), two in
# text-limits (18a68541), and one each in text-wrap (831d097d) and
# font-shorthand (f456a651). The edits of one command line count together, up to the
# `git checkout` that puts their files back, so an edit that needs the one
# before it is judged with it.
#
# With no file named, it reads every recipe under the map. Run from the
# repository root.
set -u

if [ $# -eq 0 ]; then
    set -- .claude/skills/verify-zui/features/*.md
fi

exec python3 -I - "$@" <<'EOF'
import concurrent.futures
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
            script = words[i + 2]
            # Inside double quotes bash takes the backslash off a dollar
            # sign and a backquote, and shlex leaves it. With it left, the
            # `\$1` of a perl edit put a backslash into the copy.
            if 'sh -c "' in span:
                script = re.sub(r"\\([$`])", r"\1", script)
            lexer = shlex.shlex(script, posix=True, punctuation_chars=True)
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


def refused(name, copy):
    """What `zig ast-check` says of the copy of the Zig file `name`, or None
    when it takes it."""
    check = subprocess.run(["zig", "ast-check", copy], capture_output=True, text=True)
    if check.returncode == 0:
        return None
    lines = check.stderr.strip().splitlines()
    said = lines[0].replace(copy, name) if lines else "zig ast-check failed"
    return f"its edit of {name} leaves code that stops the build before a test runs: {said[:200]}. Keep what the edited code read, and change one condition or value"


class Copies:
    """The files that the edits of one code span have changed, as copies
    under their own paths in a directory that the edits run in, so that no
    file of the repository is touched however many an edit names. A run
    that swapped only the last word for a copy edited src/view.zig itself
    on 2026-12-09, when a break named src/view.zig and
    src/element_state.zig."""

    def __init__(self, work):
        self.work = work
        self.names = []

    def path(self, name):
        return os.path.join(self.work, name)

    def take(self, name):
        if name in self.names:
            return
        os.makedirs(os.path.dirname(self.path(name)), exist_ok=True)
        shutil.copyfile(name, self.path(name))
        self.names.append(name)

    def read(self, name):
        with open(self.path(name), "rb") as copy:
            return copy.read()

    def put_back(self, names):
        """What the compiler refuses in `names` as they stand, which the
        step now puts back, or in every file when `names` is None."""
        found = None
        for name in list(self.names):
            if names is not None and name not in names:
                continue
            if found is None and name.endswith(".zig"):
                found = refused(name, self.path(name))
            self.names.remove(name)
            os.remove(self.path(name))
        return found

    def edit(self, command):
        """What is wrong with one edit, or None when it still edits its
        file."""
        if command[:2] == ["git", "apply"]:
            return self.apply(command)
        target = command[-1]
        if "$" in target:
            return None
        if not os.path.isfile(target):
            return f"it edits {target}, which does not exist"
        files = [word for word in command[1:] if os.path.isfile(word)]
        absolute = [name for name in files if os.path.isabs(name)]
        if absolute:
            return f"it edits {absolute[0]}, an absolute path, which a recipe cannot name"
        for name in files:
            self.take(name)
        before = {name: self.read(name) for name in files}
        run = subprocess.run(command, cwd=self.work, capture_output=True, text=True)
        if run.returncode != 0:
            return f"its edit of {' and '.join(files)} fails: {run.stderr.strip()[:120]}"
        for name in files:
            if before[name] == self.read(name):
                return f"its edit of {name} changes nothing, so the code it breaks has moved"
        return None

    def apply(self, command):
        patch = command[-1]
        if "-R" in command or "--reverse" in command:
            return self.put_back(None)
        check = subprocess.run(["git", "apply", "--check", patch], capture_output=True, text=True)
        if check.returncode != 0:
            return f"its patch {patch} no longer applies: {check.stderr.strip().splitlines()[0] if check.stderr.strip() else 'git apply --check failed'}"
        with open(patch) as text:
            names = re.findall(r"^\+\+\+ b/(\S+)", text.read(), re.M)
        if self.names or not all(os.path.isfile(name) for name in names):
            # A patch over files that an edit before it changed, or one
            # that adds a file, is checked no further.
            return None
        for name in names:
            self.take(name)
        subprocess.run(["git", "apply", os.path.abspath(patch)], cwd=self.work, capture_output=True, text=True)
        return None


def problems(span):
    """What is wrong with the edits of one code span, in the order the span
    runs them."""
    found = []
    with tempfile.TemporaryDirectory() as work:
        copies = Copies(work)
        for command in commands_of(span):
            if command[:2] == ["git", "checkout"]:
                found.append(copies.put_back([word for word in command[2:] if word != "--"]))
            elif is_edit(command):
                found.append(copies.edit(command))
        found.append(copies.put_back(None))
    return [problem for problem in found if problem]


def step_problems(line):
    return [found for span in line.split("`")[1::2] for found in problems(span)]


steps = []
for path in sys.argv[1:]:
    driving = False
    with open(path) as recipe:
        for number, line in enumerate(recipe, 1):
            if line.startswith("## Driving"):
                driving = True
                continue
            if line.startswith("## "):
                driving = False
            if driving and line.startswith("- **"):
                steps.append((path, number, line))
# Each step's edits run in a directory of their own, so the steps run side
# by side: the compiler's look at each edited file is most of the time.
failures = 0
with concurrent.futures.ThreadPoolExecutor(max_workers=os.cpu_count()) as pool:
    for (path, number, line), found in zip(steps, pool.map(step_problems, [line for _, _, line in steps])):
        step = line[4:line.index("**", 4)] if "**" in line[4:] else line[2:40]
        for problem in found:
            failures += 1
            print(f"{path}:{number}: the step \"{step}\" proves nothing: {problem}. Make the step edit the code as it is now.")
sys.exit(1 if failures else 0)
EOF
