#!/bin/sh
# usage: run.sh [rounds]
#
# Runs every configuration of scenes.md once per round with each benchmark
# binary that exists, and prints one JSON object per run on stdout. Pipe it
# into summarize.py, or save it and summarize the file.
#
# GPUI_BENCH and ZUI_BENCH name the two binaries. They default to
# bench/gpui/target/release/gpui-bench and zig-out/bin/zui-bench.
#
# Each run starts with an environment of one variable and with address space
# randomization off, so that where its memory lies, and with it its count of
# instructions, does not depend on who runs the script or from where.
# zui-bench starts itself again that way too (bench/zui/steady.zig), so it
# counts the same when run by hand.
#
# A binary older than its source measures code that is gone, and twice such
# a run went unnoticed until a scene was missing. So with the default
# binaries, the script builds zui's first, and refuses gpui's when a file of
# its source is newer, since gpui needs a Rust toolchain this script cannot
# assume. A binary named by the variable is taken as it is.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
rounds=${1:-5}
gpui=${GPUI_BENCH:-$root/bench/gpui/target/release/gpui-bench}
zui=${ZUI_BENCH:-$root/zig-out/bin/zui-bench}

case $rounds in
    '' | *[!0-9]* | 0)
        echo "usage: run.sh [rounds]" >&2
        exit 2
        ;;
esac

if [ -z "${ZUI_BENCH:-}" ]; then
    echo "run.sh: building zui-bench from the source as it is" >&2
    (cd "$root" && zig build bench) >&2
fi
if [ -z "${GPUI_BENCH:-}" ] && [ -x "$gpui" ]; then
    newer=$(find "$root/bench/gpui/src" "$root/bench/gpui/Cargo.toml" "$root/bench/gpui/Cargo.lock" -newer "$gpui" -type f 2>/dev/null | head -n 1)
    if [ -n "$newer" ]; then
        echo "run.sh: $gpui is older than ${newer#"$root"/}, so it measures code that is gone." >&2
        echo "Build it again with: cd bench/gpui && cargo build --release, as bench/README.md says." >&2
        exit 1
    fi
fi

present=
for lib in gpui zui; do
    eval "binary=\$$lib"
    if [ -x "$binary" ]; then
        present="$present $lib"
    else
        echo "run.sh: no $lib binary at $binary, running without it" >&2
    fi
done
if [ -z "$present" ]; then
    echo "run.sh: no benchmark binary to run" >&2
    exit 1
fi

# The configurations a binary said it does not implement, as lib/arguments
# with the arguments joined by slashes.
skipped=

# run_one <lib> <argument>...
# Runs one configuration with the binary of <lib> and prints its JSON line.
run_one() {
    lib=$1
    shift
    name="$*"
    key="$lib/$(printf '%s' "$name" | tr ' ' /)"
    case " $skipped " in
        *" $key "*) return 0 ;;
    esac
    eval "binary=\$$lib"
    code=0
    line=$(env -i ZUI_BENCH=steady setarch "$(uname -m)" -R "$binary" "$@") || code=$?
    case $code in
        0) printf '%s\n' "$line" ;;
        3)
            skipped="$skipped $key"
            echo "run.sh: $lib does not implement $name, skipping it" >&2
            ;;
        *)
            echo "run.sh: $lib failed on $name with exit code $code" >&2
            exit 1
            ;;
    esac
}

uptime >&2
round=0
while [ "$round" -lt "$rounds" ]; do
    # Each round runs the libraries in the opposite order to the one before,
    # so neither always runs on the caches the other left behind.
    order=$present
    if [ $((round % 2)) -eq 1 ]; then
        order=
        for lib in $present; do
            order="$lib $order"
        done
    fi
    for size in small large; do
        case $size in
            small) frames=300 warmup=30 ;;
            large) frames=100 warmup=10 ;;
        esac
        for variant in rebuild one-cell text scroll; do
            # scenes.md defines text for the small size only.
            [ "$size $variant" = "large text" ] && continue
            for style in styled plain; do
                for lib in $order; do
                    run_one "$lib" "$size" "$variant" "$frames" "$warmup" "$style"
                done
            done
        done
    done
    # The table scene, whose frames scroll a list of 100,000 rows.
    for lib in $order; do
        run_one "$lib" table 300 30
    done
    # The paragraph scene, cold, warm and unchanged.
    for variant in cold warm unchanged; do
        for lib in $order; do
            run_one "$lib" paragraph "$variant" 100 10
        done
    done
    # The gradients scene, whose radius moves at every frame.
    for lib in $order; do
        run_one "$lib" gradients 300 30
    done
    # The light scene, whose card follows the pointer.
    for lib in $order; do
        run_one "$lib" light 300 30
    done
    # The pictures scene, whose animated pictures each move on a frame.
    for lib in $order; do
        run_one "$lib" pictures 300 30
    done
    # The seek scene, whose player's bar glides, steps, scales or rests at
    # the bottom of one view and of six.
    for depth in 1 6; do
        for variant in glide step transform paused; do
            for lib in $order; do
                run_one "$lib" seek "$variant" "$depth" 300 30
            done
        done
    done
    # The blocks scene, whose thousand blocks are laid out again as the
    # width changes at every frame.
    for lib in $order; do
        run_one "$lib" blocks 300 30
    done
    round=$((round + 1))
done
uptime >&2
