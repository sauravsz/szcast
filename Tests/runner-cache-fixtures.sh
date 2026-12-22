#!/bin/bash
# Synthetic mutation suite for Scripts/run-tests.sh content-keyed compile cache (Wave 15 / 9.3).
# Runs completely isolated with a stub swiftc (zero shipped sources compiled, <3s wall time).

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RUNNER_SRC="$REPO_ROOT/Scripts/run-tests.sh"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/szcast-cache-fixtures.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0

check() {
    local label=$1 cond=$2
    if eval "$cond"; then
        printf 'ok    %s\n' "$label"
        PASS=$((PASS + 1))
    else
        printf 'FAIL  %s\n' "$label" >&2
        FAIL=$((FAIL + 1))
    fi
}

mkdir -p "$WORK/repo/Scripts" "$WORK/repo/Tests" "$WORK/repo/Src" "$WORK/bin" "$WORK/cache" "$WORK/tmp"
cp "$RUNNER_SRC" "$WORK/repo/Scripts/run-tests.sh"
chmod +x "$WORK/repo/Scripts/run-tests.sh"
printf 'print("a")\n' > "$WORK/repo/Src/A.swift"
printf 'print("b")\n' > "$WORK/repo/Src/B.swift"
printf 'print("test")\n' > "$WORK/repo/Tests/sample-test.swift"
printf 'print("ranking")\n' > "$WORK/repo/Tests/ranking-test.swift"
printf 'print("ext")\n' > "$WORK/repo/Tests/ext-test.swift"

# Stub swiftc: logs compile calls, emits an executable that logs runtime executions and honors STUB_EXIT_CODE/STUB_SIGNAL.
cat > "$WORK/bin/swiftc" <<'EOF'
#!/bin/bash
if [ "${1:-}" = "--version" ]; then
    echo "Apple Swift version ${STUB_SWIFT_VER:-6.4.4}"
    exit 0
fi
printf 'compile %s\n' "$*" >> "$STUB_COMPILE_LOG"
if [ "${STUB_FAIL_COMPILE:-0}" = "1" ]; then
    echo "synthetic compile error" >&2
    exit 1
fi
out=""
prev=""
for a in "$@"; do
    if [ "$prev" = "-o" ]; then out=$a; fi
    prev=$a
done
cat > "$out" <<'INNER'
#!/bin/bash
printf 'exec %s\n' "$0" >> "$STUB_EXEC_LOG"
if [ -n "${STUB_SIGNAL:-}" ]; then kill "-$STUB_SIGNAL" $$; fi
exit "${STUB_EXIT_CODE:-0}"
INNER
chmod 755 "$out"
EOF
chmod +x "$WORK/bin/swiftc"

export PATH="$WORK/bin:$PATH"
export TMPDIR="$WORK/tmp/"
export SZCAST_HARNESS_CACHE_DIR="$WORK/cache"
export SZCAST_HARNESS_CACHE=on
export SZCAST_TEST_TIMEOUT=30
export STUB_COMPILE_LOG="$WORK/compiles.log"
export STUB_EXEC_LOG="$WORK/execs.log"
: > "$STUB_COMPILE_LOG"
: > "$STUB_EXEC_LOG"

line_count() { wc -l < "$1" | tr -d ' '; }

export SZCAST_TEST_CACHE_TOOLCHAIN=$(bash -c 'echo fake-toolchain-1')
run_exec() {
    local dir=$1
    shift
    (cd "$dir" && bash "$dir/Scripts/run-tests.sh" --exec "$@")
}

# 1. Cold compile -> warm hit; both execute freshly.
out1=$(run_exec "$WORK/repo" sample-test -Onone Src/A.swift Src/B.swift)
c1=$(line_count "$STUB_COMPILE_LOG"); e1=$(line_count "$STUB_EXEC_LOG")
out2=$(run_exec "$WORK/repo" sample-test -Onone Src/A.swift Src/B.swift)
c2=$(line_count "$STUB_COMPILE_LOG"); e2=$(line_count "$STUB_EXEC_LOG")
check "cold compiles and runs once" "[ '$c1' -eq 1 ] && [ '$e1' -eq 1 ]"
check "warm hits cache and still executes" "[ '$c2' -eq 1 ] && [ '$e2' -eq 2 ] && printf '%s' '$out2' | grep -q '(cached)'"

# 2. Source content change (same byte size and mtime) invalidates key.
touch -r "$WORK/repo/Src/A.swift" "$WORK/ref"
printf 'print("z")\n' > "$WORK/repo/Src/A.swift"
touch -r "$WORK/ref" "$WORK/repo/Src/A.swift"
run_exec "$WORK/repo" sample-test -Onone Src/A.swift Src/B.swift >/dev/null
check "same-size same-mtime source edit misses" "[ '$(line_count "$STUB_COMPILE_LOG")' -eq 2 ]"

# 3. Opt flag, source order, -parse-as-library, and ranking-test -D flag invalidate key.
run_exec "$WORK/repo" sample-test -O Src/A.swift Src/B.swift >/dev/null
check "-O vs -Onone misses" "[ '$(line_count "$STUB_COMPILE_LOG")' -eq 3 ]"
run_exec "$WORK/repo" sample-test -Onone Src/B.swift Src/A.swift >/dev/null
check "source order change misses" "[ '$(line_count "$STUB_COMPILE_LOG")' -eq 4 ]"
run_exec "$WORK/repo" ext-test -Onone -parse-as-library Src/A.swift >/dev/null
check "-parse-as-library compiles and caches" "[ '$(line_count "$STUB_COMPILE_LOG")' -eq 5 ]"
run_exec "$WORK/repo" ranking-test -Onone Src/A.swift >/dev/null
check "ranking-test (-D SZCAST_ORDER_CHECKS) compiles and caches" "[ '$(line_count "$STUB_COMPILE_LOG")' -eq 6 ]"

# 4. Working directory change invalidates key (#filePath safety).
cp -R "$WORK/repo" "$WORK/repo2"
run_exec "$WORK/repo2" sample-test -Onone Src/A.swift Src/B.swift >/dev/null
check "different PWD misses (#filePath guard)" "[ '$(line_count "$STUB_COMPILE_LOG")' -eq 7 ]"

# 5. Toolchain digest change invalidates key.
SZCAST_TEST_CACHE_TOOLCHAIN="fake-toolchain-2" run_exec "$WORK/repo" sample-test -Onone Src/A.swift Src/B.swift >/dev/null
check "toolchain digest change misses" "[ '$(line_count "$STUB_COMPILE_LOG")' -eq 8 ]"

# 6. Bypass cases: cache=off, unknown flag, unsafe env, unset toolchain, symlink source.
before_bypass=$(line_count "$STUB_COMPILE_LOG")
SZCAST_HARNESS_CACHE=off run_exec "$WORK/repo" sample-test -Onone Src/A.swift Src/B.swift >/dev/null
run_exec "$WORK/repo" sample-test -Onone -I /tmp Src/A.swift >/dev/null
SOURCE_DATE_EPOCH=12345 run_exec "$WORK/repo" sample-test -Onone Src/A.swift Src/B.swift >/dev/null
OTHER_SWIFT_FLAGS="-D X" run_exec "$WORK/repo" sample-test -Onone Src/A.swift Src/B.swift >/dev/null
env -u SZCAST_TEST_CACHE_TOOLCHAIN bash -c "cd '$WORK/repo' && ./Scripts/run-tests.sh --exec sample-test -Onone Src/A.swift Src/B.swift" >/dev/null
ln -sf "$WORK/repo/Src/A.swift" "$WORK/repo/Src/Link.swift"
run_exec "$WORK/repo" sample-test -Onone Src/Link.swift >/dev/null
check "all 6 bypass cases compile directly" "[ '$(line_count "$STUB_COMPILE_LOG")' -eq $((before_bypass + 6)) ]"

# 7. Corruption recovery: bit-flipped/truncated bin, symlink bin & corrupt meta trigger clean recompile.
bin_cache="$WORK/bin-corr-cache"
mkdir -p "$bin_cache"
printf 'print("corr")\n' > "$WORK/repo/Src/Corr.swift"
SZCAST_HARNESS_CACHE_DIR="$bin_cache" run_exec "$WORK/repo" sample-test -Onone Src/Corr.swift >/dev/null
corr_entry=$(find "$bin_cache/entries" -mindepth 1 -maxdepth 1 -type d | head -n 1)
printf 'corrupt' >> "$corr_entry/bin"
before_bin=$(line_count "$STUB_COMPILE_LOG")
out_bin=$(SZCAST_HARNESS_CACHE_DIR="$bin_cache" run_exec "$WORK/repo" sample-test -Onone Src/Corr.swift)
check "bit-flipped/modified bin rejects entry and recompiles" "[ '$(line_count "$STUB_COMPILE_LOG")' -eq $((before_bin + 1)) ] && printf '%s' '$out_bin' | grep -q '(compile'"
for d in "$bin_cache/entries"/*; do : > "$d/bin"; done
before_trunc=$(line_count "$STUB_COMPILE_LOG")
out_trunc=$(SZCAST_HARNESS_CACHE_DIR="$bin_cache" run_exec "$WORK/repo" sample-test -Onone Src/Corr.swift)
check "truncated bin rejects entry and recompiles" "[ '$(line_count "$STUB_COMPILE_LOG")' -eq $((before_trunc + 1)) ] && printf '%s' '$out_trunc' | grep -q '(compile'"
for d in "$bin_cache/entries"/*; do rm -f "$d/bin"; ln -s "$WORK/repo/Src/Corr.swift" "$d/bin"; done
before_symbin=$(line_count "$STUB_COMPILE_LOG")
out_symbin=$(SZCAST_HARNESS_CACHE_DIR="$bin_cache" run_exec "$WORK/repo" sample-test -Onone Src/Corr.swift)
check "symlink bin rejects entry and recompiles" "[ '$(line_count "$STUB_COMPILE_LOG")' -eq $((before_symbin + 1)) ] && printf '%s' '$out_symbin' | grep -q '(compile'"
for d in "$WORK/cache/entries"/*; do printf 'bad=1\n' > "$d/meta"; done
before_meta=$(line_count "$STUB_COMPILE_LOG")
out_rec=$(run_exec "$WORK/repo" sample-test -Onone Src/A.swift Src/B.swift)
check "corrupt meta rejects entry and recompiles" "[ '$(line_count "$STUB_COMPILE_LOG")' -eq $((before_meta + 1)) ] && printf '%s' '$out_rec' | grep -q '(compile'"

# 8. Compile failure never publishes to cache.
before_fail_entries=$(find "$WORK/cache/entries" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')
printf 'print("fail")\n' > "$WORK/repo/Src/Fail.swift"
fail_out=$(STUB_FAIL_COMPILE=1 run_exec "$WORK/repo" sample-test -Onone Src/Fail.swift)
after_fail_entries=$(find "$WORK/cache/entries" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')
check "compile failure emits FAIL and publishes nothing" "printf '%s' '$fail_out' | grep -q 'did not compile' && [ '$before_fail_entries' -eq '$after_fail_entries' ]"

# 9. Runtime failure & SIGTRAP emit exactly 1 stdout line (time file bug regression).
sig_out=$(STUB_SIGNAL=5 run_exec "$WORK/repo" sample-test -Onone Src/A.swift Src/B.swift)
sig_lines=$(printf '%s\n' "$sig_out" | wc -l | tr -d ' ')
check "SIGTRAP emits single FAIL line (no multi-line time leak)" "[ '$sig_lines' -eq 1 ] && printf '%s' '$sig_out' | grep -q 'crashed (signal 5)'"
nz_out=$(STUB_EXIT_CODE=1 run_exec "$WORK/repo" sample-test -Onone Src/A.swift Src/B.swift)
check "non-zero exit on warm hit still fails cleanly" "printf '%s' '$nz_out' | grep -q 'assertion failed'"

# 10. Size cap eviction keeps newest entry and drops older ones.
evict_cache="$WORK/evict-cache"
mkdir -p "$evict_cache"
for i in 1 2 3 4; do
    printf 'print("%s")\n' "$i" > "$WORK/repo/Src/E$i.swift"
    SZCAST_HARNESS_CACHE_DIR="$evict_cache" SZCAST_HARNESS_CACHE_MAX_BYTES=250 run_exec "$WORK/repo" sample-test -Onone "Src/E$i.swift" >/dev/null
    sleep 1
done
evict_count=$(find "$evict_cache/entries" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')
check "size-cap eviction trims older entries" "[ '$evict_count' -le 2 ] && [ '$evict_count' -ge 1 ]"

# 11. Parallel publish race leaves valid entry and zero .tmp.* dirs.
race_cache="$WORK/race-cache"
mkdir -p "$race_cache"
printf 'print("race")\n' > "$WORK/repo/Src/Race.swift"
SZCAST_HARNESS_CACHE_DIR="$race_cache" run_exec "$WORK/repo" sample-test -Onone Src/Race.swift >/dev/null &
p1=$!
SZCAST_HARNESS_CACHE_DIR="$race_cache" run_exec "$WORK/repo" sample-test -Onone Src/Race.swift >/dev/null &
p2=$!
SZCAST_HARNESS_CACHE_DIR="$race_cache" run_exec "$WORK/repo" sample-test -Onone Src/Race.swift >/dev/null &
p3=$!
wait "$p1" "$p2" "$p3"
tmp_left=$(find "$race_cache" -maxdepth 1 -name '.tmp.*' | wc -l | tr -d ' ')
race_entries=$(find "$race_cache/entries" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')
check "parallel publish race leaves 1 valid entry and 0 .tmp.*" "[ '$race_entries' -eq 1 ] && [ '$tmp_left' -eq 0 ]"

# 12. --index isolation executes --index on a throwaway copy without creating cache dir or lock.
idx_cache="$WORK/idx-cache"
idx_repo="$WORK/idx-repo"
mkdir -p "$idx_repo/Scripts" "$WORK/idx-tmp"
cp "$RUNNER_SRC" "$idx_repo/Scripts/run-tests.sh"
echo '[]' > "$idx_repo/.compile"
(cd "$idx_repo" && TMPDIR="$WORK/idx-tmp/" SZCAST_HARNESS_CACHE=on SZCAST_HARNESS_CACHE_DIR="$idx_cache" bash Scripts/run-tests.sh --index >/dev/null 2>&1 || true)
check "--index does not touch cache dir" "[ ! -e '$idx_cache' ]"

printf '\nSUMMARY: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
