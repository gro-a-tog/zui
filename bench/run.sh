#!/bin/sh
# usage: run.sh [rounds]
#
# Runs every configuration of scenes.md once per round with each benchmark
# binary that exists, and prints one JSON object per run on stdout. Pipe it
# into summarize.py, or save it and summarize the file.
#
# GPUI_BENCH and ZUI_BENCH name the two binaries. They default to
# bench/gpui/target/release/gpui-bench and zig-out/bin/zui-bench.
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

# The configurations a binary said it does not implement, as lib/size/variant/style.
skipped=

run_one() {
    lib=$1
    key="$lib/$size/$variant/$style"
    # gpui's side has no scroll scene yet, and it answers a variant it does
    # not know with a usage error. Take this out when it gains one.
    if [ "$lib $variant" = "gpui scroll" ]; then
        case " $skipped " in
            *" $key "*) ;;
            *)
                skipped="$skipped $key"
                echo "run.sh: gpui has no scroll scene yet, skipping $size scroll $style" >&2
                ;;
        esac
        return 0
    fi
    case " $skipped " in
        *" $key "*) return 0 ;;
    esac
    eval "binary=\$$lib"
    code=0
    line=$("$binary" "$size" "$variant" "$frames" "$warmup" "$style") || code=$?
    case $code in
        0) printf '%s\n' "$line" ;;
        3)
            skipped="$skipped $key"
            echo "run.sh: $lib does not implement $size $variant $style, skipping it" >&2
            ;;
        *)
            echo "run.sh: $lib failed on $size $variant $style with exit code $code" >&2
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
                    run_one "$lib"
                done
            done
        done
    done
    round=$((round + 1))
done
uptime >&2
