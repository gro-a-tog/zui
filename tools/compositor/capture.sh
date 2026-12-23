#!/bin/sh
# usage: capture.sh <run-dir> <name> -- <command...>
#
# Runs the command and saves the proof of it under <run-dir>:
#   <name>.cmd   the command line
#   <name>.out   stdout and stderr, in order
#   <name>.exit  the exit code
# Prints the last 40 lines of the output and exits with the command's code.
set -u

if [ $# -lt 4 ] || [ "$3" != "--" ]; then
    echo "usage: capture.sh <run-dir> <name> -- <command...>" >&2
    exit 2
fi
run=$1
name=$2
shift 3

# A window opens only inside a session of compositor.sh, whose runtime
# directory is a zui-verify one. Anywhere else the command gets a Wayland
# display no compositor serves, so a program that opens a window by mistake
# fails to connect instead of opening on the user's desktop. The variable is
# set and not unset, because libwayland falls back to `wayland-0` when it is
# unset, and that can be the desktop's own socket. DISPLAY goes too, so that
# no X client reaches the desktop either. Every native program asks the
# session bus whether a screen reader listens, and a client of D-Bus finds
# the desktop's bus through DBUS_SESSION_BUS_ADDRESS or, when it is unset,
# through $XDG_RUNTIME_DIR/bus. An address that no bus serves stops both. The
# screen reader's recipe starts a bus of its own and names it.
case ${XDG_RUNTIME_DIR:-} in
    */zui-verify.*) ;;
    *)
        export WAYLAND_DISPLAY=zui-verify-no-display
        unset DISPLAY
        export DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/zui-verify-no-bus
        unset AT_SPI_BUS_ADDRESS
        ;;
esac

mkdir -p "$run"
printf '%s\n' "$*" >"$run/$name.cmd"
# The output goes through a pipe. A program that reopens its stderr, as a
# nested `zig build` does, would overwrite the start of a plain file.
{
    "$@" 2>&1
    echo $? >"$run/$name.exit"
} | cat >"$run/$name.out"
code=$(cat "$run/$name.exit")

tail -n 40 "$run/$name.out"
echo "[capture] exit $code, full output in $run/$name.out"
exit "$code"
