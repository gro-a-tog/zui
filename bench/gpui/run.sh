#!/bin/sh
# usage: run.sh [rounds] [binary...]
# Every round runs each configuration once per binary, so drift hits all of them alike.
set -eu
rounds=${1:-5}
[ $# -gt 0 ] && shift
[ $# -gt 0 ] || set -- "$(dirname "$0")/target/release/gpui-bench"

round=0
while [ "$round" -lt "$rounds" ]; do
    for size in small large; do
        case $size in
            small) frames=300 warmup=30 ;;
            large) frames=100 warmup=10 ;;
        esac
        for variant in rebuild one-cell text; do
            [ "$size $variant" = "large text" ] && continue
            for style in styled plain; do
                for binary in "$@"; do
                    "$binary" "$size" "$variant" "$frames" "$warmup" "$style"
                done
            done
        done
    done
    round=$((round + 1))
done
