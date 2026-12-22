#!/bin/bash
# Caps swiftc `-j<N>` / `-num-threads <N>` parallelism on memory-constrained Macs (<= 8 GiB RAM)
# so 8 concurrent Swift frontend jobs don't thrash swap on an 8 GiB Apple Silicon machine.
# Override explicitly with SZCAST_SWIFT_JOBS=<N>, or set SZCAST_SWIFT_JOBS=auto (default).
# Bypass completely with SZCAST_SWIFT_JOBS=off.

set -euo pipefail

# Guard against accidental recursion if PATH or DEVELOPER_DIR resolves back to this script.
SELF="$(CDPATH="" cd "$(dirname "$0")" >/dev/null && pwd)/$(basename "$0")"
REAL_SWIFTC="${SZCAST_REAL_SWIFTC:-}"
if [ -z "$REAL_SWIFTC" ]; then
    if command -v xcrun >/dev/null 2>&1; then
        REAL_SWIFTC="$(xcrun --toolchain default -f swiftc 2>/dev/null || xcrun -f swiftc 2>/dev/null || true)"
    fi
    if [ -z "$REAL_SWIFTC" ]; then
        REAL_SWIFTC="/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
    fi
fi
if [ ! -x "$REAL_SWIFTC" ] || [ "$REAL_SWIFTC" -ef "$SELF" ]; then
    echo "swiftc-jobs: cannot resolve real swiftc binary ($REAL_SWIFTC)" >&2
    exit 127
fi

cap="${SZCAST_SWIFT_JOBS:-auto}"
if [ "$cap" = "off" ]; then
    exec "$REAL_SWIFTC" "$@"
fi
if [ "$cap" = "auto" ]; then
    mem_bytes="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
    case "$mem_bytes" in *[!0-9]*|"") mem_bytes=0 ;; esac
    # Cap only on <= 8 GiB machines; leave 16 GiB+ Macs and CI runners untouched.
    if [ "$mem_bytes" -gt 0 ] && [ "$mem_bytes" -le 8589934592 ]; then
        cap=4
    else
        exec "$REAL_SWIFTC" "$@"
    fi
fi

case "$cap" in
    *[!0-9]*|""|0|00*)
        echo "swiftc-jobs: ignoring invalid SZCAST_SWIFT_JOBS='$cap'" >&2
        exec "$REAL_SWIFTC" "$@"
        ;;
esac

# Rewrite existing -j<N> / -j <N> / -num-threads <N> downward to $cap (never raise above requested).
args=()
expect_j=0
expect_nt=0
for arg in "$@"; do
    if [ "$expect_j" -eq 1 ]; then
        expect_j=0
        case "$arg" in
            *[!0-9]*|"") args+=("$arg") ;;
            *)
                if [ "$arg" -gt "$cap" ]; then args+=("$cap"); else args+=("$arg"); fi
                ;;
        esac
        continue
    fi
    if [ "$expect_nt" -eq 1 ]; then
        expect_nt=0
        case "$arg" in
            *[!0-9]*|"") args+=("$arg") ;;
            *)
                if [ "$arg" -gt "$cap" ]; then args+=("$cap"); else args+=("$arg"); fi
                ;;
        esac
        continue
    fi
    case "$arg" in
        -j)
            expect_j=1
            args+=("-j")
            ;;
        -j[0-9]*)
            val="${arg#-j}"
            case "$val" in
                *[!0-9]*|"") args+=("$arg") ;;
                *)
                    if [ "$val" -gt "$cap" ]; then args+=("-j$cap"); else args+=("$arg"); fi
                    ;;
            esac
            ;;
        -num-threads)
            expect_nt=1
            args+=("-num-threads")
            ;;
        -num-threads=*)
            val="${arg#-num-threads=}"
            case "$val" in
                *[!0-9]*|"") args+=("$arg") ;;
                *)
                    if [ "$val" -gt "$cap" ]; then args+=("-num-threads=$cap"); else args+=("$arg"); fi
                    ;;
            esac
            ;;
        *)
            args+=("$arg")
            ;;
    esac
done

exec "$REAL_SWIFTC" ${args[@]+"${args[@]}"}
