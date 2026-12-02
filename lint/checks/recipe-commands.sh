#!/bin/sh
# usage: recipe-commands.sh [file...]
#
# Fails when a step of a recipe in the verification map holds a command that
# .claude/skills/verify-zui/scripts/step.py cannot give as written: a span
# that reads as a command where no "run" or "then" puts one, a command that
# bash cannot parse, or a line of output that stands where a command does.
# step.py gives a runner the commands of a step, or runs them, so that
# nobody types one out again, and that holds only while it finds every
# command and nothing else. Typed out, a break's `until.\*` lost its
# backslash on 2026-12-02, and on 2026-12-01 a runner that guessed which
# spans were commands opened four windows on the owner's desktop.
#
# With no file named, it reads every recipe under the map. Run from the
# repository root.
set -u

exec python3 -I .claude/skills/verify-zui/scripts/step.py --check "$@"
