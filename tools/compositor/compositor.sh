#!/bin/sh
# usage: compositor.sh start  <state-dir> -- <command...>
#        compositor.sh settle <state-dir> <out.png> [seconds]
#        compositor.sh shot   <state-dir> <out.png>
#        compositor.sh stop   <state-dir>
#
# An isolated Wayland session for one window.
#
# start  runs <command> as the only client of a headless cage compositor
#        that this script starts on a socket of its own. Nothing appears on
#        the desktop and the user's session is never used. The output is
#        1280 by 720 at scale 1, and cage makes the client's window fill it.
#        The compositor renders on the GPU, so a Vulkan client can present.
#        It answers a window that asks who draws its decorations that the
#        compositor does, as cage's -d says, and draws none, so a window
#        shows only what it draws. A window that makes no decoration
#        object draws its own.
#        The seat gets a pointer and a keyboard, held by inject.py for as
#        long as the session runs, and start returns once they are there.
#        Prints the socket path.
# settle saves what the compositor shows once the window has drawn and the
#        picture has stopped changing: three shots in a row, 0.1 seconds
#        apart, that are equal and not all black. The compositor shows
#        black until a window draws, so a window of one other color counts
#        as drawn. Use it after start and after every action. Exits 3 with
#        the last shot saved if that takes longer than [seconds], 5 by
#        default, and says whether the picture was black or still changing.
#        After an input that inject.py sent since the last settle, it
#        first waits for the picture to differ from the one that settle
#        saved, since inject.py returns before the window has reacted and a
#        loaded machine can take longer than three shots to redraw. If the
#        picture never changes within [seconds], it says so and saves it.
#        On 2026-12-03 a click's settle in one proof saved the
#        picture from before the click, and its report said the click
#        worked from a picture that showed it had not yet.
# shot   saves what the compositor shows right now.
# stop   ends the compositor and the client. It keeps <state-dir>/cage.log,
#        which also holds what the client printed.
#
# Set ZUI_VERIFY_RENDERER to gles2, vulkan or pixman to pick the
# compositor's renderer. Unset, wlroots chooses.
set -eu

if [ $# -lt 2 ]; then
    sed -n '2,5p' "$0" >&2
    exit 2
fi
cmd=$1
mkdir -p "$2"
state=$(cd "$2" && pwd)
shift 2

case $cmd in
start)
    [ "${1:-}" = "--" ] && shift
    if [ $# -eq 0 ]; then
        echo "start needs a command to run in the session" >&2
        exit 2
    fi
    if [ -f "$state/cage.pid" ] && kill -0 "$(cat "$state/cage.pid")" 2>/dev/null; then
        echo "a session is already running in $state; stop it first" >&2
        exit 2
    fi
    # A Unix socket path holds at most 107 bytes, so the socket goes in a
    # short directory of its own under the user's runtime directory.
    runtime=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/zui-verify.XXXXXX")
    echo "$runtime" >"$state/runtime"
    # The session takes nothing of the user's desktop with it: not its
    # display, and not its D-Bus session, through which a client could open
    # a portal's dialog or post a notification there. A client that needs a
    # bus starts one of its own. GSettings stays in memory, so that a
    # toolkit cannot write the user's settings either.
    env -u WAYLAND_DISPLAY -u DISPLAY -u XAUTHORITY \
        -u DBUS_SESSION_BUS_ADDRESS -u AT_SPI_BUS_ADDRESS \
        GSETTINGS_BACKEND=memory \
        XDG_RUNTIME_DIR="$runtime" \
        WLR_BACKENDS=headless \
        WLR_LIBINPUT_NO_DEVICES=1 \
        ${ZUI_VERIFY_RENDERER:+WLR_RENDERER=$ZUI_VERIFY_RENDERER} \
        setsid cage -d -- "$@" >"$state/cage.log" 2>&1 &
    echo $! >"$state/cage.pid"
    # It waits 60 seconds, as tests/reftest/reference.sh does. On 2026-12-08,
    # with a load average of 43 on 32 threads, cage took 24 seconds to make
    # its socket, and a wait of 5 gave up, removed the runtime directory and
    # left cage running, which then failed to open its socket while the
    # recipe step that waited for the session's command never ended. A start
    # that gives up now stops the cage it started.
    tries=0
    until [ -S "$runtime/wayland-0" ]; do
        tries=$((tries + 1))
        if [ $tries -gt 1200 ] || ! kill -0 "$(cat "$state/cage.pid")" 2>/dev/null; then
            echo "the compositor did not come up; see $state/cage.log" >&2
            pid=$(cat "$state/cage.pid")
            kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true
            rm -rf "$runtime"
            rm -f "$state/cage.pid" "$state/runtime"
            exit 1
        fi
        sleep 0.05
    done
    # A headless seat has no devices, and cage takes the pointer away from
    # the window when the last one goes. This process stays and does what
    # every inject.py command asks, so the window binds one pointer and one
    # keyboard, keeps the hover a command left, and keeps a held key held.
    if command -v python3 >/dev/null 2>&1; then
        setsid python3 "$(dirname "$0")/inject.py" "$state" seat >"$state/seat.log" 2>&1 &
        seat=$!
        tries=0
        until [ -S "$runtime/seat" ]; do
            tries=$((tries + 1))
            if [ $tries -gt 1200 ] || ! kill -0 "$seat" 2>/dev/null; then
                echo "the seat has no pointer or keyboard, so inject.py will fail; see $state/seat.log" >&2
                break
            fi
            sleep 0.05
        done
    else
        echo "python3 is missing, so the seat has no pointer or keyboard and inject.py cannot run" >&2
    fi
    echo "$runtime/wayland-0"
    ;;
shot)
    if [ $# -ne 1 ]; then
        echo "shot needs the path of the PNG to write" >&2
        exit 2
    fi
    XDG_RUNTIME_DIR=$(cat "$state/runtime") WAYLAND_DISPLAY=wayland-0 grim "$1"
    ;;
settle)
    if [ $# -lt 1 ]; then
        echo "settle needs the path of the PNG to write" >&2
        exit 2
    fi
    out=$1
    limit=$((${2:-5} * 10))
    runtime=$(cat "$state/runtime")
    last=""
    equal=0
    reason="still changing"
    tries=0
    # The inputs inject.py has sent, and how many there were when settle
    # last saved a picture, whose checksum it kept.
    inputs=$(cat "$state/inputs" 2>/dev/null || echo 0)
    before=""
    if [ -f "$state/settled" ] && [ "$inputs" != "$(sed -n 1p "$state/settled")" ]; then
        before=$(sed -n '2,$p' "$state/settled")
    fi
    while [ -n "$before" ] && [ $tries -lt $limit ]; do
        XDG_RUNTIME_DIR=$runtime WAYLAND_DISPLAY=wayland-0 grim "$out"
        [ "$(cksum <"$out")" != "$before" ] && break
        tries=$((tries + 1))
        sleep 0.1
    done
    if [ -n "$before" ] && [ $tries -ge $limit ]; then
        printf '%s\n%s\n' "$inputs" "$before" >"$state/settled"
        echo "after ${2:-5} seconds the picture had not changed since the input; the shot is in $out" >&2
        exit 0
    fi
    while [ $tries -lt $limit ]; do
        XDG_RUNTIME_DIR=$runtime WAYLAND_DISPLAY=wayland-0 grim "$out"
        sum=$(cksum <"$out")
        if [ "$sum" = "$last" ]; then
            equal=$((equal + 1))
        else
            equal=0
        fi
        last=$sum
        # The brightest channel of any pixel, which is 0 only when every
        # pixel is black. Black is what the compositor shows before a
        # window has drawn, so a window of any other flat color is drawn.
        if [ $equal -ge 2 ]; then
            if [ "$(magick "$out" -alpha off -format '%[fx:maxima]' info:)" != 0 ]; then
                printf '%s\n%s\n' "$inputs" "$sum" >"$state/settled"
                exit 0
            fi
            reason="all black, which is what the compositor shows before a window draws"
        else
            reason="still changing"
        fi
        tries=$((tries + 1))
        sleep 0.1
    done
    echo "after ${2:-5} seconds the picture was $reason; the last shot is in $out" >&2
    exit 3
    ;;
stop)
    if [ ! -f "$state/cage.pid" ]; then
        echo "no session was started in $state" >&2
        exit 2
    fi
    pid=$(cat "$state/cage.pid")
    kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
    tries=0
    while kill -0 "$pid" 2>/dev/null; do
        tries=$((tries + 1))
        if [ $tries -gt 60 ]; then
            kill -KILL -- "-$pid" 2>/dev/null || true
            break
        fi
        sleep 0.05
    done
    rm -rf "$(cat "$state/runtime")"
    rm -f "$state/cage.pid" "$state/runtime"
    ;;
*)
    sed -n '2,5p' "$0" >&2
    exit 2
    ;;
esac
