#!/bin/sh
# usage: run-web.sh [rounds] [frames|startup|idle|all]
#
# Runs the scenes of scenes.md on zui, in Electron and in Tauri, and for
# start-up and idle in gpui's windows too, and prints one JSON object per
# run on stdout. Pipe it into web/summarize.py, or save it and summarize the
# file.
#
# frames  runs every configuration of the grid and the table once per round
#         on each side, as run.sh does for zui and gpui: zui-bench on the
#         testing backend, and each web page in a window. The grid also runs
#         as `tauri-ipc`, with its state in Tauri's Rust side.
# startup opens the small grid, the large grid and the table once per round
#         on each side, in zui's and gpui's windows of those scenes and in
#         each web page, and measures the time from the launch to the first
#         frame on screen and the memory of the app's processes once the
#         scene is up. gpui's frames are run.sh's, so frames has no gpui.
# idle    opens the same apps, each in a compositor of its own and all of a
#         round at once, and counts the wakeups and the CPU time of their
#         threads over one minute in which nothing changes.
# all     does the three, in that order. It is the default, with 5 rounds.
#
# Every window opens inside the isolated compositor of the verify-zui
# skill, one compositor to a run, and never on the desktop. What each
# session leaves, its log, what the app printed and a screenshot of each
# scene the startup runs bring up, is under WEB_BENCH_STATE, which defaults
# to .verify/web-bench/<time>.
#
# The script builds zui's side and the Tauri app from the source as it is
# before the rounds, and gpui's benchmark before start-up and idle, so it
# never times an old binary. Tauri needs Rust 1.92 or newer, and gpui the
# Rust 1.100.0 that bench/gpui/rust-toolchain.toml names. RUST_BIN names the
# bin directory of a toolchain to put first on PATH, and defaults to
# ~/opt/rust-1.100.0/toolchain/bin, where the owner's machine keeps Rust
# 1.100.0. Electron needs `npm ci` in bench/web/electron, as bench/README.md
# says. A side that is missing stops the run.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
rounds=${1:-5}
what=${2:-all}
V=$root/.claude/skills/verify-zui/scripts
state_root=${WEB_BENCH_STATE:-$root/.verify/web-bench/$(date -u +%Y%m%dT%H%M%SZ)}
zui=$root/zig-out/bin/zui-bench
electron=$root/bench/web/electron/node_modules/electron/dist/electron
tauri=$root/bench/web/tauri/target/release/web-bench-tauri
gpui=$root/bench/gpui/target/release/gpui-bench
# The scenes that start-up and idle open on every side. zui's window of
# each is zig-out/bin/bench-window-<scene>, and gpui's is `gpui-bench window
# <scene>`.
scenes="grid-small grid-large table"

case $rounds in
    '' | *[!0-9]* | 0)
        echo "usage: run-web.sh [rounds] [frames|startup|idle|all]" >&2
        exit 2
        ;;
esac
case $what in
    frames | startup | idle | all) ;;
    *)
        echo "usage: run-web.sh [rounds] [frames|startup|idle|all]" >&2
        exit 2
        ;;
esac

rust_bin=${RUST_BIN:-$HOME/opt/rust-1.100.0/toolchain/bin}
if [ -d "$rust_bin" ]; then
    PATH=$rust_bin:$PATH
fi
if [ ! -x "$electron" ]; then
    echo "run-web.sh: no Electron at $electron." >&2
    echo "Install it with: cd bench/web/electron && npm ci && node node_modules/electron/install.js" >&2
    exit 1
fi
if ! command -v cargo >/dev/null 2>&1; then
    echo "run-web.sh: no cargo in $rust_bin or on PATH, which the Tauri app needs. bench/README.md says which Rust." >&2
    exit 1
fi
echo "run-web.sh: building zui's side and the Tauri app from the source as it is" >&2
(cd "$root" && zig build bench) >&2
if [ "$what" != frames ]; then
    steps=
    for scene in $scenes; do
        steps="$steps bench-window-$scene"
    done
    # One word to a step, split on purpose.
    (cd "$root" && zig build $steps -Doptimize=fast) >&2
    cargo build --release --quiet --manifest-path "$root/bench/gpui/Cargo.toml" >&2
fi
# The Tauri app holds the pages in its binary, so a page that changed
# builds it again.
cargo build --release --quiet --manifest-path "$root/bench/web/tauri/Cargo.toml" >&2
mkdir -p "$state_root"
echo "run-web.sh: sessions under $state_root" >&2

# The command that opens <page> on the web side <lib>.
web_command() {
    case $1 in
        electron) echo "$electron --ozone-platform=wayland $root/bench/web/electron" ;;
        tauri | tauri-ipc) echo "$tauri" ;;
    esac
}

stop() {
    "$V/compositor.sh" stop "$1" >/dev/null 2>&1 || true
}

# Runs <page>?<query> in a window on <lib> and prints the page's line.
run_web() {
    lib=$1 page=$2 query=$3 name=$4
    state=$state_root/$name
    # The command is several words, split on purpose.
    "$V/compositor.sh" start "$state" -- "$root/bench/web/session.sh" "$state" $(web_command "$lib") "$page" "$query" >/dev/null
    tries=0
    until grep -q '^client exit' "$state/cage.log" 2>/dev/null; do
        tries=$((tries + 1))
        if [ $tries -gt 1200 ]; then
            stop "$state"
            echo "run-web.sh: $lib did not finish $page?$query in 10 minutes; see $state/cage.log" >&2
            exit 1
        fi
        sleep 0.5
    done
    stop "$state"
    if ! grep -q '^client exit 0' "$state/cage.log" || ! grep -q '"done":true' "$state/out.jsonl"; then
        echo "run-web.sh: $lib failed on $page?$query:" >&2
        grep -a -E 'web-bench|client exit' "$state/cage.log" >&2 || true
        exit 1
    fi
    grep '"done":true' "$state/out.jsonl"
}

run_zui() {
    code=0
    line=$("$zui" "$@") || code=$?
    if [ $code -ne 0 ]; then
        echo "run-web.sh: zui-bench failed on $* with exit code $code" >&2
        exit 1
    fi
    printf '%s\n' "$line"
}

# The libraries of round <n>, in the opposite order to the round before,
# so that neither always runs on the caches the other left behind.
order() {
    if [ $(($1 % 2)) -eq 0 ]; then echo "zui gpui electron tauri tauri-ipc"; else echo "tauri-ipc tauri electron gpui zui"; fi
}

frames_round() {
    round=$1
    for size in small large; do
        case $size in
            small) frames=300 warmup=30 ;;
            large) frames=100 warmup=10 ;;
        esac
        for variant in rebuild one-cell text scroll; do
            # scenes.md defines text for the small size only.
            [ "$size $variant" = "large text" ] && continue
            for style in styled plain; do
                for lib in $(order "$round"); do
                    case $lib in
                        # gpui's frames are run.sh's.
                        gpui) ;;
                        zui) run_zui "$size" "$variant" "$frames" "$warmup" "$style" ;;
                        tauri-ipc) run_web "$lib" grid.html "size=$size&variant=$variant&style=$style&frames=$frames&warmup=$warmup&state=rust" "r$round-$lib-$size-$variant-$style" ;;
                        *) run_web "$lib" grid.html "size=$size&variant=$variant&style=$style&frames=$frames&warmup=$warmup" "r$round-$lib-$size-$variant-$style" ;;
                    esac
                done
            done
        done
    done
    for lib in $(order "$round"); do
        case $lib in
            gpui) ;;
            zui) run_zui table 300 30 ;;
            # The table's state is the browser's scroll offset, so it has no
            # Rust side.
            tauri-ipc) ;;
            *) run_web "$lib" table.html "frames=300&warmup=30" "r$round-$lib-table" ;;
        esac
    done
}

# Opens <command> in a compositor with libwayland's log on, and waits for
# the scene's first frame and for the picture to settle.
open_scene() {
    lib=$1 app=$2 state=$3
    shift 3
    "$V/compositor.sh" start "$state" -- env WAYLAND_DEBUG=1 "$root/bench/web/session.sh" "$state" "$@" >/dev/null
    tries=0
    until [ -n "$("$root/bench/web/measure.py" first-frame "$state")" ]; do
        tries=$((tries + 1))
        if [ $tries -gt 300 ] || grep -q '^client exit' "$state/cage.log"; then
            stop "$state"
            echo "run-web.sh: $app on $lib showed no frame of its scene; see $state/cage.log" >&2
            exit 1
        fi
        sleep 0.1
    done
    "$V/compositor.sh" settle "$state" "$state/scene.png" 10 >/dev/null || true
}

# Calls <function> <lib> <app> <command...> for every app of round <n>:
# zui's and gpui's window of each scene, and the startup page of each scene
# on each web side.
each_app() {
    function=$1 round=$2
    for lib in $(order "$round"); do
        case $lib in
            zui)
                for scene in $scenes; do
                    "$function" zui "$scene" "$root/zig-out/bin/bench-window-$scene"
                done
                ;;
            gpui)
                for scene in $scenes; do
                    "$function" gpui "$scene" "$gpui" window "$scene"
                done
                ;;
            electron | tauri)
                for scene in $scenes; do
                    case $scene in
                        grid-small) page=grid.html query="size=small&variant=rebuild&style=styled&mode=startup" ;;
                        grid-large) page=grid.html query="size=large&variant=rebuild&style=styled&mode=startup" ;;
                        table) page=table.html query="mode=startup" ;;
                    esac
                    # The command is several words, split on purpose.
                    "$function" "$lib" "$scene" $(web_command "$lib") "$page" "$query"
                done
                ;;
        esac
    done
}

startup_one() {
    lib=$1 app=$2
    shift 2
    state=$state_root/s$round-$lib-$app
    open_scene "$lib" "$app" "$state" "$@"
    "$root/bench/web/measure.py" startup "$state" "$lib" "$app" || {
        stop "$state"
        exit 1
    }
    stop "$state"
}

# The sessions of an idle round, as lib:app:state words.
idle_sessions=

idle_open() {
    lib=$1 app=$2
    shift 2
    state=$state_root/i$round-$lib-$app
    open_scene "$lib" "$app" "$state" "$@" &
    idle_sessions="$idle_sessions $lib:$app:$state"
}

idle_round() {
    idle_sessions=
    each_app idle_open "$round"
    # A session that failed to come up ended its own subshell, and shows as
    # a session whose counters cannot be read.
    wait
    for session in $idle_sessions; do
        state=${session##*:}
        "$root/bench/web/measure.py" counters "$state" "$state/counters.json" || {
            idle_stop
            exit 1
        }
    done
    sleep 60
    for session in $idle_sessions; do
        lib=${session%%:*} rest=${session#*:}
        app=${rest%%:*} state=${rest#*:}
        "$root/bench/web/measure.py" idle "$state" "$lib" "$app" "$state/counters.json" 60
    done
    idle_stop
}

idle_stop() {
    for session in $idle_sessions; do
        stop "${session##*:}"
    done
}

uptime >&2
round=0
if [ "$what" = frames ] || [ "$what" = all ]; then
    while [ "$round" -lt "$rounds" ]; do
        frames_round "$round"
        round=$((round + 1))
    done
fi
round=0
if [ "$what" = startup ] || [ "$what" = all ]; then
    while [ "$round" -lt "$rounds" ]; do
        each_app startup_one "$round"
        round=$((round + 1))
    done
fi
round=0
if [ "$what" = idle ] || [ "$what" = all ]; then
    while [ "$round" -lt "$rounds" ]; do
        idle_round
        round=$((round + 1))
    done
fi
uptime >&2
