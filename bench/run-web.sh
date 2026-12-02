#!/bin/sh
# usage: run-web.sh [rounds] [frames|startup|idle|all] [scenes|app|both]
#
# Runs the scenes of scenes.md on zui, in Electron and in Tauri, and for
# start-up and idle in gpui's windows too, and the notes app on all four,
# and prints one JSON object per run on stdout. Pipe it into
# web/summarize.py, or save it and summarize the file.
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
# The third word picks what the rounds run: the scenes, the notes app, or
# both, which is the default. The app is examples/notes.zig on zui,
# `gpui-bench notes` on gpui and pages/notes.html on the web, and runs in a
# window on every side. Its frames are a keystroke in the search field, a
# selection of a note and an edit of its text, each timed in the app from
# the change of state to the end of the frame that shows it, on zui, gpui,
# Electron, Tauri and Tauri with its notes in Rust. Its start-up opens the
# app as `notes`, and again as `notes-edited`, which makes a hundred edits
# after its first frame, so that its memory is the memory after them. Its
# idle round opens `notes`.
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
which=${3:-both}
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
notes=$root/zig-out/bin/example-notes
usage="usage: run-web.sh [rounds] [frames|startup|idle|all] [scenes|app|both]"

case $rounds in
    '' | *[!0-9]* | 0)
        echo "$usage" >&2
        exit 2
        ;;
esac
case $what in
    frames | startup | idle | all) ;;
    *)
        echo "$usage" >&2
        exit 2
        ;;
esac
case $which in
    scenes | app | both) ;;
    *)
        echo "$usage" >&2
        exit 2
        ;;
esac
# Whether the rounds run the scenes, and whether they run the app.
has_scenes=true
has_app=true
[ "$which" = app ] && has_scenes=false
[ "$which" = scenes ] && has_app=false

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
if $has_scenes; then
    (cd "$root" && zig build bench) >&2
fi
steps=
if $has_scenes && [ "$what" != frames ]; then
    for scene in $scenes; do
        steps="$steps bench-window-$scene"
    done
fi
if $has_app; then
    steps="$steps example-notes"
fi
if [ -n "$steps" ]; then
    # One word to a step, split on purpose.
    (cd "$root" && zig build $steps -Doptimize=fast) >&2
fi
if $has_app || [ "$what" != frames ]; then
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
    # The command is several words, split on purpose.
    run_window "$lib" "$page?$query" "$name" $(web_command "$lib") "$page" "$query"
}

# Runs <command...> in a window until it ends, and prints its line, which
# says it is done. <what> names the run in a message.
run_window() {
    lib=$1 what_ran=$2 name=$3
    shift 3
    state=$state_root/$name
    "$V/compositor.sh" start "$state" -- "$root/bench/web/session.sh" "$state" "$@" >/dev/null
    tries=0
    until grep -q '^client exit' "$state/cage.log" 2>/dev/null; do
        tries=$((tries + 1))
        if [ $tries -gt 1200 ]; then
            stop "$state"
            echo "run-web.sh: $lib did not finish $what_ran in 10 minutes; see $state/cage.log" >&2
            exit 1
        fi
        sleep 0.5
    done
    stop "$state"
    if ! grep -q '^client exit 0' "$state/cage.log" || ! grep -q '"done":true' "$state/out.jsonl"; then
        echo "run-web.sh: $lib failed on $what_ran:" >&2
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
    $has_scenes && scene_frames_round "$round"
    $has_app && app_frames_round "$round"
    return 0
}

# The app's frames: a keystroke, a selection and an edit, 300 of each after
# 30 more, on every side, each in a window.
app_frames_round() {
    round=$1
    for action in search select edit; do
        for lib in $(order "$round"); do
            name=r$round-$lib-notes-$action
            case $lib in
                zui) run_window zui "notes $action" "$name" "$notes" --bench "$action" 300 30 ;;
                gpui) run_window gpui "notes $action" "$name" "$gpui" notes "$action" 300 30 ;;
                tauri-ipc) run_web "$lib" notes.html "mode=frames&action=$action&frames=300&warmup=30&state=rust" "$name" ;;
                *) run_web "$lib" notes.html "mode=frames&action=$action&frames=300&warmup=30" "$name" ;;
            esac
        done
    done
}

scene_frames_round() {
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
    # The app's edits run after its first frame, and it says when they are
    # done.
    if [ "$app" = notes-edited ]; then
        tries=0
        until grep -q '"edits"' "$state/out.jsonl" 2>/dev/null; do
            tries=$((tries + 1))
            if [ $tries -gt 600 ] || grep -q '^client exit' "$state/cage.log"; then
                stop "$state"
                echo "run-web.sh: $app on $lib did not finish its edits; see $state/cage.log" >&2
                exit 1
            fi
            sleep 0.1
        done
    fi
    "$V/compositor.sh" settle "$state" "$state/scene.png" 10 >/dev/null || true
}

# Calls <function> <lib> <app> <command...> for every app of round <n>:
# zui's and gpui's window of each scene, the startup page of each scene on
# each web side, and the notes app on every side as each <app> of the
# words after <n>, `notes` or `notes-edited`.
each_app() {
    function=$1 round=$2
    shift 2
    if $has_scenes; then
        each_scene "$function" "$round"
    fi
    if $has_app; then
        for app in "$@"; do
            case $app in
                notes) mode=startup ;;
                notes-edited) mode=edits ;;
            esac
            for lib in $(order "$round"); do
                case $lib in
                    zui) "$function" zui "$app" "$notes" --bench "$mode" ;;
                    gpui) "$function" gpui "$app" "$gpui" notes "$mode" ;;
                    tauri-ipc) "$function" "$lib" "$app" "$tauri" notes.html "mode=$mode&state=rust" ;;
                    *)
                        # The command is several words, split on purpose.
                        "$function" "$lib" "$app" $(web_command "$lib") notes.html "mode=$mode"
                        ;;
                esac
            done
        done
    fi
}

each_scene() {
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
            # The scenes have no page that keeps its state in Rust at
            # start-up.
            tauri-ipc) ;;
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
    each_app idle_open "$round" notes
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
        each_app startup_one "$round" notes notes-edited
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
