#!/bin/bash
# The test suite: each harness compiles the shipped sources it guards. See docs/testing.md.

set -uo pipefail

# Absolute: the workers re-enter this script after the cd, where a relative $0 would not resolve.
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
cd "$(dirname "$0")/.." || exit 1

BIN="${TMPDIR:-/tmp}/szcast-harness"
mkdir -p "$BIN"

# Content-keyed compile cache (binary reuse only; every execution still runs fresh).
# Default off until reviewed; set SZCAST_HARNESS_CACHE=on to enable.
CACHE_MODE="${SZCAST_HARNESS_CACHE:-off}"
CACHE_DIR="${SZCAST_HARNESS_CACHE_DIR:-${TMPDIR:-/tmp}/szcast-harness-cache}"
CACHE_MAX_BYTES="${SZCAST_HARNESS_CACHE_MAX_BYTES:-1073741824}"
CACHE_MAX_AGE_DAYS="${SZCAST_HARNESS_CACHE_MAX_AGE_DAYS:-14}"
CACHE_SCHEMA="szcast-harness-cache-v1"

cache_enabled() {
    [ "$CACHE_MODE" = "on" ] || return 1
    [ -n "$CACHE_DIR" ] || return 1
    [ ! -L "$CACHE_DIR" ] || return 1
    [ -n "${SZCAST_TEST_CACHE_TOOLCHAIN:-}" ] || return 1
    # Bypass if any implicit compiler/loader environment override is set.
    if [ -n "${SOURCE_DATE_EPOCH:-}${CPATH:-}${C_INCLUDE_PATH:-}${CPLUS_INCLUDE_PATH:-}${OBJC_INCLUDE_PATH:-}${LIBRARY_PATH:-}${DYLD_FRAMEWORK_PATH:-}${DYLD_LIBRARY_PATH:-}${DYLD_INSERT_LIBRARIES:-}${OTHER_SWIFT_FLAGS:-}" ]; then
        return 1
    fi
    return 0
}

compute_toolchain_digest() {
    local swiftc_bin ver sdk_path sdk_build arch
    swiftc_bin=$(command -v swiftc 2>/dev/null) || return 1
    ver=$(swiftc --version 2>&1) || return 1
    sdk_path=$(xcrun --show-sdk-path --sdk macosx 2>/dev/null) || return 1
    sdk_build=""
    if [ -f "$sdk_path/System/Library/CoreServices/SystemVersion.plist" ]; then
        sdk_build=$(/usr/libexec/PlistBuddy -c 'Print :ProductBuildVersion' \
            "$sdk_path/System/Library/CoreServices/SystemVersion.plist" 2>/dev/null || true)
    fi
    if [ -z "$sdk_build" ]; then
        sdk_build=$(xcrun --show-sdk-build-version --sdk macosx 2>/dev/null || true)
    fi
    if [ -z "$sdk_build" ] && [ -f "$sdk_path/SDKSettings.plist" ]; then
        sdk_build=$(/usr/libexec/PlistBuddy -c 'Print :Version' \
            "$sdk_path/SDKSettings.plist" 2>/dev/null || true)
    fi
    [ -n "$sdk_build" ] || return 1
    arch=$(uname -m 2>/dev/null) || return 1
    {
        printf 'swiftc_bin\0%s\n' "$swiftc_bin"
        printf 'ver\0%s\n' "$ver"
        printf 'sdk_path\0%s\n' "$sdk_path"
        printf 'sdk_build\0%s\n' "$sdk_build"
        printf 'arch\0%s\n' "$arch"
        printf 'DEVELOPER_DIR\0%s\n' "${DEVELOPER_DIR:-}"
        printf 'SDKROOT\0%s\n' "${SDKROOT:-}"
        printf 'TOOLCHAINS\0%s\n' "${TOOLCHAINS:-}"
        printf 'SWIFT_EXEC\0%s\n' "${SWIFT_EXEC:-}"
        printf 'MACOSX_DEPLOYMENT_TARGET\0%s\n' "${MACOSX_DEPLOYMENT_TARGET:-}"
    } | /usr/bin/shasum -a 256 | awk '{print $1}'
}

ensure_cache_dir() {
    [ ! -L "$CACHE_DIR" ] || return 1
    if [ ! -e "$CACHE_DIR" ]; then
        (umask 077 && mkdir -p "$CACHE_DIR/entries") || return 1
    fi
    [ -d "$CACHE_DIR" ] && [ ! -L "$CACHE_DIR" ] || return 1
    [ ! -L "$CACHE_DIR/entries" ] || return 1
    if [ ! -d "$CACHE_DIR/entries" ]; then
        (umask 077 && mkdir -p "$CACHE_DIR/entries") || return 1
    fi
    local owner entries_owner uid
    owner=$(/usr/bin/stat -f '%u' "$CACHE_DIR" 2>/dev/null) || return 1
    entries_owner=$(/usr/bin/stat -f '%u' "$CACHE_DIR/entries" 2>/dev/null) || return 1
    uid=$(id -u)
    [ "$owner" = "$uid" ] && [ "$entries_owner" = "$uid" ] || return 1
    [ ! -L "$CACHE_DIR/.lock" ] || return 1
    chmod 700 "$CACHE_DIR" "$CACHE_DIR/entries" 2>/dev/null || return 1
    return 0
}

# Echoes SHA-256 key to stdout, or returns 1 to bypass caching.
cache_key() {
    local name=$1 opt=$2
    shift 2
    cache_enabled || return 1
    case "$name" in
        *[!a-z0-9-]*|"") return 1;;
    esac
    case "$opt" in
        -Onone|-O) ;;
        *) return 1;;
    esac

    local self_sha tok expecting_d=0 sources=() argv_tokens=()
    while [ "$#" -gt 0 ]; do
        tok=$1
        shift
        argv_tokens+=("$tok")
        if [ "$expecting_d" -eq 1 ]; then
            if [ "$tok" = "SZCAST_ORDER_CHECKS" ] && [ "$name" = "ranking-test" ]; then
                expecting_d=0
                continue
            fi
            return 1
        fi
        case "$tok" in
            -parse-as-library)
                ;;
            -D)
                expecting_d=1
                ;;
            -*)
                return 1
                ;;
            *)
                sources+=("$tok")
                ;;
        esac
    done
    [ "$expecting_d" -eq 0 ] || return 1
    [ "${#sources[@]}" -gt 0 ] || return 1
    [ -f "$SELF" ] && [ ! -L "$SELF" ] || return 1
    self_sha=$(/usr/bin/shasum -a 256 < "$SELF" | awk '{print $1}') || return 1

    local f fsize fsha
    for f in "${sources[@]}"; do
        [ -f "$f" ] && [ ! -L "$f" ] || return 1
    done
    {
        printf 'schema\0%s\n' "$CACHE_SCHEMA"
        printf 'runner\0%s\n' "$self_sha"
        printf 'toolchain\0%s\n' "$SZCAST_TEST_CACHE_TOOLCHAIN"
        printf 'pwd\0%s\n' "$PWD"
        printf 'name\0%s\n' "$name"
        printf 'swift\0-swift-version\06\0%s\n' "$opt"
        for tok in "${argv_tokens[@]}"; do
            printf 'arg\0%s\n' "$tok"
        done
        for f in "${sources[@]}"; do
            fsize=$(/usr/bin/stat -f '%z' "$f" 2>/dev/null) || exit 1
            fsha=$(/usr/bin/shasum -a 256 < "$f" | awk '{print $1}') || exit 1
            printf 'file\0%s\0%s\0%s\n' "$f" "$fsize" "$fsha"
        done
    } | /usr/bin/shasum -a 256 | awk '{print $1}'
}

restore_verified() {
    local key=$1 dest=$2 name=$3
    ensure_cache_dir || return 1
    local entry="$CACHE_DIR/entries/$key"
    [ -d "$entry" ] && [ ! -L "$entry" ] || return 1
    [ -f "$entry/bin" ] && [ ! -L "$entry/bin" ] && [ -s "$entry/bin" ] && [ -x "$entry/bin" ] || {
        rm -rf "$entry" 2>/dev/null || true
        return 1
    }
    [ -f "$entry/meta" ] && [ ! -L "$entry/meta" ] || {
        rm -rf "$entry" 2>/dev/null || true
        return 1
    }
    local uid bin_owner meta_owner
    uid=$(id -u)
    bin_owner=$(/usr/bin/stat -f '%u' "$entry/bin" 2>/dev/null) || return 1
    meta_owner=$(/usr/bin/stat -f '%u' "$entry/meta" 2>/dev/null) || return 1
    if [ "$bin_owner" != "$uid" ] || [ "$meta_owner" != "$uid" ]; then
        return 1
    fi

    local m_ver="" m_key="" m_sha="" m_size="" m_name="" k v
    while IFS='=' read -r k v; do
        case "$k" in
            version)    m_ver=$v;;
            key)        m_key=$v;;
            bin_sha256) m_sha=$v;;
            bin_size)   m_size=$v;;
            name)       m_name=$v;;
            *)          rm -rf "$entry" 2>/dev/null || true; return 1;;
        esac
    done < "$entry/meta"

    if [ "$m_ver" != "1" ] || [ "$m_key" != "$key" ] || [ "$m_name" != "$name" ]; then
        rm -rf "$entry" 2>/dev/null || true
        return 1
    fi
    case "$m_size" in *[!0-9]*|"") rm -rf "$entry" 2>/dev/null || true; return 1;; esac
    case "$m_sha" in *[!0-9a-f]*|"") rm -rf "$entry" 2>/dev/null || true; return 1;; esac
    [ "${#m_sha}" -eq 64 ] || { rm -rf "$entry" 2>/dev/null || true; return 1; }

    local actual_size actual_sha
    actual_size=$(/usr/bin/stat -f '%z' "$entry/bin" 2>/dev/null) || return 1
    if [ "$actual_size" != "$m_size" ]; then
        rm -rf "$entry" 2>/dev/null || true
        return 1
    fi
    actual_sha=$(/usr/bin/shasum -a 256 < "$entry/bin" | awk '{print $1}') || return 1
    if [ "$actual_sha" != "$m_sha" ]; then
        rm -rf "$entry" 2>/dev/null || true
        return 1
    fi

    local tmp
    tmp=$(mktemp "$BIN/.restore.XXXXXX") || return 1
    if ! cp -p "$entry/bin" "$tmp" 2>/dev/null || ! chmod 755 "$tmp" 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null || true
        return 1
    fi
    mv -f "$tmp" "$dest" || { rm -f "$tmp" 2>/dev/null || true; return 1; }
    touch "$entry/meta" 2>/dev/null || true
    return 0
}

evict_cache_if_needed() {
    case "$CACHE_MAX_BYTES" in *[!0-9]*|"") CACHE_MAX_BYTES=1073741824;; esac
    case "$CACHE_MAX_AGE_DAYS" in *[!0-9]*|"") CACHE_MAX_AGE_DAYS=14;; esac
    local keep_key=$1 now age_cutoff mtime sz path total=0 target=0
    now=$(date +%s)
    age_cutoff=$((now - CACHE_MAX_AGE_DAYS * 86400))
    # Remove stale staging directories older than 60 minutes.
    find "$CACHE_DIR" -maxdepth 1 -name '.tmp.*' -type d -mmin +60 -exec rm -rf {} + 2>/dev/null || true

    local entries_file
    entries_file=$(mktemp "$CACHE_DIR/.evict.XXXXXX") || return 0
    for path in "$CACHE_DIR/entries"/*; do
        [ -d "$path" ] && [ ! -L "$path" ] || continue
        local ek
        ek=$(basename "$path")
        if [ ! -f "$path/bin" ] || [ ! -f "$path/meta" ]; then
            [ "$ek" = "$keep_key" ] || rm -rf "$path" 2>/dev/null || true
            continue
        fi
        mtime=$(/usr/bin/stat -f '%m' "$path/meta" 2>/dev/null) || continue
        sz=$(/usr/bin/stat -f '%z' "$path/bin" 2>/dev/null) || continue
        if [ "$ek" != "$keep_key" ] && [ "$mtime" -lt "$age_cutoff" ]; then
            rm -rf "$path" 2>/dev/null || true
            continue
        fi
        total=$((total + sz))
        printf '%s %s %s\n' "$mtime" "$sz" "$ek" >> "$entries_file"
    done

    if [ "$total" -gt "$CACHE_MAX_BYTES" ]; then
        target=$((CACHE_MAX_BYTES * 80 / 100))
        sort -n -k1,1 "$entries_file" | while read -r _ sz ek; do
            [ "$total" -le "$target" ] && break
            [ "$ek" = "$keep_key" ] && continue
            rm -rf "$CACHE_DIR/entries/$ek" 2>/dev/null || true
            total=$((total - sz))
        done
    fi
    rm -f "$entries_file" 2>/dev/null || true
}

publish_complete() {
    local key=$1 src=$2 name=$3
    ensure_cache_dir || return 0
    [ -f "$src" ] && [ ! -L "$src" ] && [ -s "$src" ] && [ -x "$src" ] || return 0
    local stage sz sha dest="$CACHE_DIR/entries/$key"
    stage=$(mktemp -d "$CACHE_DIR/.tmp.XXXXXX") || return 0
    if ! cp -p "$src" "$stage/bin" 2>/dev/null || ! chmod 755 "$stage/bin" 2>/dev/null; then
        rm -rf "$stage" 2>/dev/null || true
        return 0
    fi
    sz=$(/usr/bin/stat -f '%z' "$stage/bin" 2>/dev/null) || { rm -rf "$stage"; return 0; }
    sha=$(/usr/bin/shasum -a 256 < "$stage/bin" | awk '{print $1}') || { rm -rf "$stage"; return 0; }
    {
        printf 'version=1\n'
        printf 'key=%s\n' "$key"
        printf 'bin_sha256=%s\n' "$sha"
        printf 'bin_size=%s\n' "$sz"
        printf 'name=%s\n' "$name"
    } > "$stage/meta" || { rm -rf "$stage"; return 0; }
    chmod 600 "$stage/meta" 2>/dev/null || true

    lockf -k "$CACHE_DIR/.lock" /bin/bash -c '
        dest=$1; stage=$2; key=$3
        if [ -d "$dest" ] && [ ! -L "$dest" ] && [ -f "$dest/bin" ] && [ -f "$dest/meta" ]; then
            rm -rf "$stage" 2>/dev/null || true
            exit 0
        fi
        rm -rf "$dest" 2>/dev/null || true
        mv "$stage" "$dest" 2>/dev/null || rm -rf "$stage" 2>/dev/null || true
    ' _ "$dest" "$stage" "$key" 2>/dev/null || rm -rf "$stage" 2>/dev/null || true

    lockf -k "$CACHE_DIR/.lock" env \
        SZCAST_HARNESS_CACHE_DIR="$CACHE_DIR" \
        SZCAST_HARNESS_CACHE_MAX_BYTES="$CACHE_MAX_BYTES" \
        SZCAST_HARNESS_CACHE_MAX_AGE_DAYS="$CACHE_MAX_AGE_DAYS" \
        "$SELF" --evict "$key" >/dev/null 2>&1 || true
    return 0
}

if [ "${1:-}" = "--evict" ]; then
    ensure_cache_dir || exit 0
    evict_cache_if_needed "${2:-}"
    exit 0
fi

# `--exec` is the worker half: xargs re-enters here once per queued harness.
if [ "${1:-}" = "--exec" ]; then
    shift
    name=$1 opt=$2
    shift 2
    : > "$BIN/$name.running"
    trap 'rm -f "$BIN/$name.running" "$BIN/$name.time"' EXIT
    fail() {
        printf '\033[31mFAIL\033[0m  %-25s %s\n' "$name" "$1"
        : > "$BIN/$name.failed"
        exit 0
    }
    TIMEFORMAT=%1R
    if [ "$name" = ranking-test ]; then set -- -D SZCAST_ORDER_CHECKS "$@"; fi
    cache_hit=0
    ckey=""
    if ckey=$(cache_key "$name" "$opt" "$@" "Tests/$name.swift" 2>/dev/null) && [ -n "$ckey" ]; then
        if restore_verified "$ckey" "$BIN/$name" "$name" 2>/dev/null; then
            cache_hit=1
        fi
    else
        ckey=""
    fi
    if [ "$cache_hit" -eq 0 ]; then
        if ! compiled=$( { time swiftc -swift-version 6 "$opt" "$@" "Tests/$name.swift" -o "$BIN/$name" > "$BIN/$name.log" 2>&1; } 2>&1 ); then
            fail "did not compile"
        fi
        if [ -n "$ckey" ]; then
            ckey_after=$(cache_key "$name" "$opt" "$@" "Tests/$name.swift" 2>/dev/null || true)
            if [ "$ckey_after" = "$ckey" ]; then
                publish_complete "$ckey" "$BIN/$name" "$name" 2>/dev/null || true
            fi
        fi
    fi
    { time "$BIN/$name" > "$BIN/$name.log" 2>&1; } 2> "$BIN/$name.time" &
    pid=$!
    # macOS ships no `timeout`, so the worker polls; a wedged harness must fail, not stall.
    ticks=0
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$ticks" -ge $((SZCAST_TEST_TIMEOUT * 5)) ]; then
            { pkill -KILL -P "$pid"; kill -KILL "$pid"; wait "$pid"; } 2>/dev/null
            printf '\n[run-tests] killed after %ss without finishing\n' "$SZCAST_TEST_TIMEOUT" >> "$BIN/$name.log"
            fail "timed out after ${SZCAST_TEST_TIMEOUT}s"
        fi
        ticks=$((ticks + 1))
        sleep 0.2
    done
    wait "$pid"
    status=$?
    # Bash 3.2 mixes signal notices ("Trace/BPT trap: 5") into the redirected timing file.
    took=$(awk '/^[0-9]+(\.[0-9]+)?$/ { v = $0 } END { print (v == "" ? "?" : v) }' "$BIN/$name.time" 2>/dev/null)
    if [ "$status" -gt 128 ]; then fail "crashed (signal $((status - 128))) after ${took}s"; fi
    if [ "$status" -ne 0 ]; then fail "assertion failed after ${took}s"; fi
    if [ "$cache_hit" -eq 1 ]; then
        printf '\033[32mok\033[0m    %-25s %5ss  \033[2m(cached)\033[0m\n' "$name" "$took"
    else
        printf '\033[32mok\033[0m    %-25s %5ss  \033[2m(compile %ss)\033[0m\n' "$name" "$took" "$compiled"
    fi
    exit 0
fi

failed=()
ran=0
only="${1:-}"

# `--index` feeds harness compile commands to .compile, as xcodebuild never compiles Tests/.
emit_db=0
DB="${TMPDIR:-/tmp}/szcast-compile-db.json"
if [ "$only" = "--index" ]; then
    emit_db=1
    only=""
    printf '[' > "$DB"
fi

QUEUE="$BIN/queue"
# `--index` queues nothing, so it must never reset the state of a suite already running.
if [ "$emit_db" -eq 0 ]; then
    # Queue, logs and verdicts are shared by path, so a second suite in this $TMPDIR waits its turn.
    if [ -z "${SZCAST_SUITE_LOCKED:-}" ]; then
        export SZCAST_SUITE_LOCKED=1
        lockf -k -t 0 "$BIN/suite.lock" true 2>/dev/null || echo "Waiting for the suite already running…" >&2
        exec lockf -k "$BIN/suite.lock" "$SELF" "$@"
    fi
    : > "$QUEUE"
    rm -f "$BIN"/*.failed "$BIN"/*.running
fi

# `slow` dispatches in the first wave; `index` only claims editor flags for a hand-run harness.
run() {
    local opt=-Onone pri=1 index_only=0
    while :; do
        case "$1" in
            slow)  pri=0; shift;;
            -O)    opt=-O; shift;;
            index) index_only=1; shift;;
            *)     break;;
        esac
    done
    local name=$1
    shift
    if [ -n "$only" ] && [ "$name" != "$only" ]; then return 0; fi
    if [ "$index_only" -eq 1 ] && [ "$emit_db" -eq 0 ]; then return 0; fi
    ran=$((ran + 1))

    # Absolute paths: sourcekit-lsp ignores `directory` for relative arguments and indexes nothing.
    if [ "$emit_db" -eq 1 ]; then
        local sources=()
        for source in "$@" "Tests/$name.swift"; do sources+=("$PWD/$source"); done
        [ "$ran" -gt 1 ] && printf ',' >> "$DB"
        printf '{"directory":"%s","command":"swiftc -swift-version 6 -sdk %s' \
            "$PWD" "$(xcrun --show-sdk-path --sdk macosx)" >> "$DB"
        printf ' %s' "${sources[@]}" >> "$DB"
        # Only `Tests/` files: `.compile` is last-wins, so a shipped source keeps the app's command.
        local claimed=""
        for source in "${sources[@]}"; do
            case "$source" in *"/Tests/"*) claimed="$claimed${claimed:+,}\"$source\"";; esac
        done
        printf '","files":[%s]}' "$claimed" >> "$DB"
        return 0
    fi

    # xargs splits the queue on whitespace, so no harness source path may contain a space.
    printf '%s %s %s %s\n' "$pri" "$name" "$opt" "$*" >> "$QUEUE"
}

L=Szcast/Features/Launcher/Model
LEARNING="Szcast/Features/Learning/Model/*.swift Szcast/Features/Learning/Service/BehaviorLearningStore.swift Szcast/Platform/AppPaths.swift"
run slow -O fuzz-test      $L/SearchRelevance.swift $L/ScriptRomanization.swift \
                           $L/LauncherMatch.swift $L/EntryNaming.swift $L/LauncherOrder.swift \
                           $L/LauncherRankingStore.swift $L/LauncherSuggestions.swift \
                           Tests/LauncherOrderReference.swift
FS=Szcast/Features/FileSearch
FILE_INDEX="$FS/Service/FileIndex.swift $FS/Service/FileIndexSnapshot.swift $FS/Service/FileIndexCrawler.swift $LEARNING"
run file-search-test       $FS/Model/*.swift
run file-index-test        $FS/Model/*.swift $FILE_INDEX
run file-search-session-test $FS/Model/*.swift $FS/Service/FileSearchSession.swift $FILE_INDEX
run quicklook-test         Szcast/Palette/PaletteShortcut.swift Szcast/Features/FileSearch/Service/QuickLookCoordinator.swift
run menu-search-test       $L/SearchRelevance.swift \
                           Szcast/Features/MenuSearch/Model/*.swift \
                           Szcast/Features/MenuSearch/Service/*.swift \
                           $LEARNING
run window-switch-test     $L/SearchRelevance.swift \
                           Szcast/Features/WindowSwitcher/Model/*.swift
run index file-search-performance $FS/Model/*.swift $FILE_INDEX
if [ "$emit_db" -eq 1 ]; then
    run index -O latency-performance Tests/LauncherOrderReference.swift $(bash Scripts/benchmark-latency.sh --sources)
    run index -O dictation-correction-performance Tests/DictationAccuracyCases.swift $(bash Scripts/benchmark-correction.sh --sources)
    run index -O dictation-context-performance $(bash Scripts/benchmark-context.sh --sources)
fi
run learning-test          $FS/Model/*.swift $FILE_INDEX $L/SearchRelevance.swift
run ranking-test           $L/SearchRelevance.swift $L/ScriptRomanization.swift \
                           $L/LauncherMatch.swift $L/EntryNaming.swift $L/LauncherOrder.swift \
                           $L/LauncherRankingStore.swift Tests/LauncherOrderReference.swift
run scopes-test            $L/SearchScopes.swift
run app-name-test          Szcast/Platform/AppDisplayName.swift \
                           Szcast/Platform/BundleLocalization.swift \
                           $L/SearchRelevance.swift
run ext-install-policy-test Szcast/Features/Extensions/Model/ExtensionInstallPolicy.swift
run favorites-test         $L/FavoriteSlots.swift
run favorite-slot-target-test  $L/FavoriteSlots.swift
run app-installation-test  $L/SearchRelevance.swift $L/ScriptRomanization.swift \
                           $L/LauncherMatch.swift $L/EntryNaming.swift $L/LauncherOrder.swift \
                           $L/LauncherSuggestions.swift $L/SearchScopes.swift \
                           $L/LauncherRankingStore.swift \
                           $LEARNING \
                           Szcast/Features/Launcher/Service/AppIndex.swift \
                           Szcast/Features/Launcher/Service/AppLauncher.swift \
                           Szcast/Features/Launcher/Service/RunningAppsMonitor.swift \
                           Szcast/Features/Launcher/Service/FavoritesStore.swift \
                           $FS/Model/FileSearchResult.swift \
                           Szcast/Features/Launcher/Service/AliasStore.swift \
                           Szcast/Features/Launcher/Service/VisibilityStore.swift \
                           Szcast/Features/Launcher/Service/BundleNameCache.swift \
                           Szcast/Platform/AppDisplayName.swift Szcast/Platform/BundleLocalization.swift \
                           Szcast/Platform/SystemLanguages.swift \
                           Szcast/Platform/Images/FileIconStamp.swift Szcast/Platform/Memo.swift \
                           Szcast/Platform/Signposts.swift Szcast/Platform/NotificationToken.swift \
                           Szcast/Platform/LocalizedResource.swift
run launcher-refresh-test  $L/SearchRelevance.swift $L/ScriptRomanization.swift \
                           $L/LauncherMatch.swift $L/EntryNaming.swift $L/LauncherOrder.swift \
                           $L/LauncherSuggestions.swift $L/SearchScopes.swift \
                           $L/LauncherRankingStore.swift \
                           $LEARNING \
                           Szcast/Features/Launcher/Service/AppIndex.swift \
                           Szcast/Features/Launcher/Service/AppLauncher.swift \
                           Szcast/Features/Launcher/Service/RunningAppsMonitor.swift \
                           Szcast/Features/Launcher/Service/FavoritesStore.swift \
                           $FS/Model/FileSearchResult.swift \
                           Szcast/Features/Launcher/Service/AliasStore.swift \
                           Szcast/Features/Launcher/Service/VisibilityStore.swift \
                           Szcast/Features/Launcher/Service/BundleNameCache.swift \
                           Szcast/Platform/AppDisplayName.swift Szcast/Platform/BundleLocalization.swift \
                           Szcast/Platform/SystemLanguages.swift \
                           Szcast/Platform/Images/FileIconStamp.swift Szcast/Platform/Memo.swift \
                           Szcast/Platform/Signposts.swift Szcast/Platform/NotificationToken.swift \
                           Szcast/Platform/LocalizedResource.swift
run launcher-file-test     $L/LauncherFileFormat.swift \
                           Szcast/Features/Settings/Model/SettingsFileJSON.swift
run launcher-settings-file-test \
                           $L/LauncherFileFormat.swift $L/CommandID.swift $L/CommandCatalog.swift \
                           Szcast/Features/Launcher/Service/LauncherSettingsFile.swift \
                           Szcast/Features/Launcher/Service/AliasStore.swift \
                           Szcast/Features/Launcher/Service/VisibilityStore.swift \
                           Szcast/Features/Settings/SettingsTab.swift \
                           Szcast/Features/Settings/Model/*.swift \
                           Szcast/Features/HotKeys/Service/HotKeySettingsFile.swift \
                           Szcast/Features/HotKeys/Service/KeyShortcut.swift \
                           Szcast/Features/HotKeys/Model/HotKeyAction.swift \
                           Szcast/Features/WindowManagement/Model/WindowCommand.swift \
                           Szcast/Features/HotKeys/Model/HotKeyBinding.swift \
                           Szcast/Features/HotKeys/Model/HotKeySpelling.swift \
                           Szcast/Features/HotKeys/Model/DoubleTapModifier.swift \
                           Szcast/Features/HotKeys/Model/ModifierKey.swift \
                           Szcast/Features/HotKeys/Model/HyperKey.swift \
                           Szcast/Features/HotKeys/Model/HIDKeyMapping.swift \
                           Szcast/Platform/ASCIIKeyboardLayout.swift \
                           Szcast/Features/QuickActions/Model/BuiltInQuickAction.swift \
                           Szcast/Features/Quicklinks/Model/Quicklink.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift \
                           Szcast/Features/SystemActions/Model/SystemAction.swift \
                           Szcast/Features/Snippets/Model/Snippet.swift \
                           Szcast/Platform/LocalizedResource.swift
run apple-shortcut-test    Szcast/Features/AppleShortcuts/Model/*.swift
run url-sanitizer-test     Packages/SzcastURLCore/Sources/SzcastURLCore/URLSanitizer.swift
run calc-test              Packages/SzcastCalcCore/Sources/SzcastCalcCore/*.swift Packages/SzcastURLCore/Sources/SzcastURLCore/URLSanitizer.swift Szcast/Platform/EphemeralHTTP.swift \
                           Szcast/Features/Calculator/Service/CalculatorHistoryStore.swift \
                           Szcast/Platform/AppPaths.swift Szcast/Platform/Memo.swift
run weather-test           Szcast/Features/Weather/Model/*.swift Szcast/Features/Weather/Service/*.swift
run travel-test            Szcast/Features/Travel/Model/*.swift Szcast/Features/Travel/Service/*.swift
run flight-test            Szcast/Features/Flights/Model/*.swift Szcast/Features/Flights/Service/*.swift
run hardware-test          Szcast/Features/Hardware/Model/*.swift Szcast/Features/Hardware/Service/*.swift Szcast/Features/SystemActions/Model/*.swift Szcast/Platform/LocalizedResource.swift
run display-tweaks-test    Szcast/Features/DisplayTweaks/Model/*.swift Szcast/Features/DisplayTweaks/Service/*.swift
run -O totp-test           Szcast/Features/TOTP/Model/*.swift Szcast/Features/TOTP/Service/*.swift Szcast/Features/KeeSZ/Model/KdbxArgon2.swift Szcast/Features/KeeSZ/Model/KdbxBlake2b.swift Szcast/Features/KeeSZ/Model/KdbxChaCha20.swift Szcast/Features/Backup/Service/Scrypt.swift Szcast/Platform/Compression/Zlib.swift Szcast/Platform/KeychainSecretStore.swift Szcast/Platform/NotificationToken.swift Szcast/Platform/ProcessExit.swift
run duckduckgo-email-test  Szcast/Features/DuckDuckGoEmail/Service/*.swift Szcast/Platform/KeychainSecretStore.swift
run systems-reader-test    Szcast/Features/SystemsReader/Model/*.swift Szcast/Features/SystemsReader/Service/*.swift Szcast/Platform/AccessibilityText.swift Szcast/Platform/FrontmostApp.swift Szcast/Platform/KeychainSecretStore.swift Szcast/Features/Settings/AppSettingsKey.swift
run clean-keyboard-test    Szcast/Features/CleanKeyboard/Service/*.swift
run -O keesz-test          Szcast/Features/KeeSZ/Model/*.swift Szcast/Features/KeeSZ/Service/*.swift Szcast/Features/Autofill/Model/*.swift Szcast/Features/TOTP/Model/TOTPAccount.swift Szcast/Features/TOTP/Model/TOTPEngine.swift Szcast/Platform/Compression/Zlib.swift Szcast/Platform/KeychainSecretStore.swift Szcast/Platform/NotificationToken.swift Szcast/Platform/VaultSessionController.swift Szcast/Platform/ProcessExit.swift
run -O bitwarden-test      Szcast/Features/Autofill/Model/*.swift Szcast/Features/Bitwarden/Model/*.swift Szcast/Features/Bitwarden/Service/*.swift Szcast/Features/KeeSZ/Model/*.swift Szcast/Features/TOTP/Model/TOTPCrypto.swift Szcast/Features/TOTP/Model/TOTPEngine.swift Szcast/Features/TOTP/Model/TOTPAccount.swift Szcast/Features/Backup/Service/Scrypt.swift Szcast/Features/Learning/Model/LearningModels.swift Szcast/Features/Learning/Model/SuffixQueryMatcher.swift Szcast/Features/Launcher/Model/SearchRelevance.swift Szcast/Features/AI/Model/AgentWorkspaceContext.swift Szcast/Features/AI/Model/ChatPrompt.swift Szcast/Platform/Compression/Zlib.swift Szcast/Platform/AppPaths.swift Szcast/Platform/KeychainSecretStore.swift Szcast/Platform/NotificationToken.swift Szcast/Platform/VaultSessionController.swift Szcast/Platform/ProcessExit.swift Szcast/Platform/URLSanitizer.swift
run bitwarden-auth-test    Szcast/Features/Bitwarden/Model/BitwardenModels.swift Szcast/Features/Bitwarden/Service/BitwardenAPIClient.swift
run stats-feature-test     Szcast/Features/Stats/Model/*.swift Szcast/Features/Stats/Service/*.swift \
                           Szcast/Features/Stats/UI/StatsMenuBarRenderer.swift Szcast/Platform/ProcessExit.swift \
                           Szcast/Features/Dictation/Model/DictationHistoryItem.swift \
                           $L/LauncherRankingStore.swift $L/LauncherMatch.swift $L/SearchRelevance.swift \
                           $L/ScriptRomanization.swift
run screen-capture-test    Szcast/Features/ScreenCapture/Model/*.swift Szcast/Features/ScreenCapture/Service/*.swift Szcast/Platform/ProcessExit.swift Szcast/Features/Launcher/Model/CommandID.swift Szcast/Features/HotKeys/Model/HotKeyAction.swift Szcast/Features/SystemActions/Model/SystemAction.swift Szcast/Features/WindowManagement/Model/WindowCommand.swift Szcast/Features/Snippets/Model/Snippet.swift Szcast/Features/QuickActions/Model/BuiltInQuickAction.swift Szcast/Features/Quicklinks/Model/Quicklink.swift Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift Szcast/Platform/LocalizedResource.swift
run index calc-performance Packages/SzcastCalcCore/Sources/SzcastCalcCore/*.swift Packages/SzcastURLCore/Sources/SzcastURLCore/URLSanitizer.swift
run calendar-test          Szcast/Features/Calendar/Model/*.swift \
                           Szcast/Features/Calendar/UI/EventEditorSession.swift
run clipboard-test         Szcast/Features/Clipboard/Model/ClipboardStore.swift \
                           Szcast/Platform/QuickLookPolicy.swift \
                           Szcast/Platform/Images/ImageDerivative.swift \
                           Szcast/Features/Clipboard/Model/ClipboardFilter.swift \
                           Szcast/Features/Clipboard/Model/ClipboardFileKind.swift \
                           Szcast/Features/Clipboard/Model/ColorValue.swift \
                           Szcast/Features/Clipboard/Model/ColorFormat.swift \
                           Szcast/Features/Clipboard/Model/ColorSpaces.swift
run clipboard-coordinator-test Szcast/Features/Clipboard/UI/ClipboardCoordinator.swift \
                           $LEARNING \
                           Packages/SzcastURLCore/Sources/SzcastURLCore/URLSanitizer.swift \
                           Szcast/Features/Clipboard/Model/*.swift \
                           Szcast/Platform/QuickLookPolicy.swift \
                           Szcast/Features/FileSearch/Service/QuickLookCoordinator.swift \
                           Szcast/Platform/Images/ImageDerivative.swift \
                           Szcast/Palette/PaletteState.swift Szcast/Palette/PaletteMode.swift \
                           Szcast/Palette/HoverArming.swift \
                           Szcast/Features/Emoji/Model/EmojiCatalog.swift \
                           Szcast/Features/FileSearch/Model/FileSearchFilter.swift \
                           Szcast/Features/Quicklinks/Model/Quicklink.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift \
                           Szcast/Features/CustomCommands/Model/CustomCommand.swift
run clipboard-thumbnail-test Szcast/Features/Clipboard/Model/ClipboardStore.swift \
                           Szcast/Platform/QuickLookPolicy.swift \
                           Szcast/Platform/Images/ImageDerivative.swift \
                           Szcast/Features/Clipboard/Model/ClipboardFilter.swift \
                           Szcast/Features/Clipboard/Model/ClipboardFileKind.swift \
                           Szcast/Features/Clipboard/Model/ColorValue.swift \
                           Szcast/Features/Clipboard/Model/ColorFormat.swift \
                           Szcast/Features/Clipboard/Model/ColorSpaces.swift \
                           Szcast/Platform/ProcessExit.swift \
                           Szcast/Platform/Images/ImageThumbnail.swift \
                           Szcast/Platform/Images/ThumbnailCache.swift
# `Q` is the URL detector a drag payload builds its link with, rather than a second one.
Q=Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift
run clipboard-search-test  Szcast/Features/Clipboard/Model/*.swift Szcast/Platform/QuickLookPolicy.swift Szcast/Platform/Images/ImageDerivative.swift $Q
run paste-sequence-test    Szcast/Features/Clipboard/Model/*.swift Szcast/Platform/QuickLookPolicy.swift Szcast/Platform/Images/ImageDerivative.swift $Q
run clipboard-text-test    Szcast/Features/Clipboard/Model/*.swift Szcast/Platform/QuickLookPolicy.swift Szcast/Platform/Images/ImageDerivative.swift $Q \
                           Szcast/Features/Clipboard/Service/ClipboardTextExtractor.swift \
                           Szcast/Features/Clipboard/Service/ClipboardTextIndexer.swift \
                           Szcast/Features/Clipboard/Service/ClipboardTextWorker.swift \
                           Szcast/Platform/ProcessExit.swift
run pasteboard-test        Szcast/Platform/PasteboardFiles.swift \
                           Szcast/Platform/QuickLookPolicy.swift \
                           Szcast/Platform/AccessibilityText.swift \
                           Szcast/Features/Dictation/Model/RemoteDesktopPasteMode.swift \
                           Szcast/Features/Clipboard/Model/ClipboardStore.swift \
                           Szcast/Platform/Images/ImageDerivative.swift \
                           Szcast/Features/Clipboard/Model/ClipboardFilter.swift \
                           Szcast/Features/Clipboard/Model/ClipboardFileKind.swift \
                           Szcast/Features/Clipboard/Model/ColorValue.swift \
                           Szcast/Features/Clipboard/Model/ColorFormat.swift \
                           Szcast/Features/Clipboard/Model/ColorSpaces.swift \
                           Szcast/Features/Clipboard/Service/ClipboardManager.swift \
                           Szcast/Features/Clipboard/Service/Paster.swift
run index clipboard-file-performance \
                           Szcast/Platform/PasteboardFiles.swift \
                           Szcast/Platform/QuickLookPolicy.swift \
                           Szcast/Features/Clipboard/Model/ClipboardStore.swift \
                           Szcast/Platform/Images/ImageDerivative.swift \
                           Szcast/Features/Clipboard/Model/ClipboardFilter.swift \
                           Szcast/Features/Clipboard/Model/ClipboardFileKind.swift \
                           Szcast/Features/Clipboard/Model/ColorValue.swift \
                           Szcast/Features/Clipboard/Model/ColorFormat.swift \
                           Szcast/Features/Clipboard/Model/ColorSpaces.swift \
                           Szcast/Features/Clipboard/Service/ClipboardManager.swift
run index clipboard-thumbnail-performance \
                           Szcast/Platform/ProcessExit.swift \
                           Szcast/Platform/Images/ImageThumbnail.swift \
                           Szcast/Platform/Images/ImageDerivative.swift \
                           Szcast/Platform/Images/ThumbnailCache.swift
run emoji-test             Szcast/Features/Emoji/Model/EmojiCatalog.swift \
                           Szcast/Features/Emoji/Model/EmojiGridGeometry.swift \
                           Szcast/Features/Emoji/Model/EmojiData.generated.swift
run emoji-raycast-features-test \
                           Szcast/Features/Emoji/Model/EmojiCatalog.swift \
                           Szcast/Features/Emoji/Model/EmojiData.generated.swift \
                           Szcast/Features/Emoji/Model/EmojiPrimaryAction.swift \
                           Szcast/Features/Emoji/Service/EmojiIndex.swift \
                           Szcast/Features/Emoji/Service/CustomEmojiKeywordStore.swift \
                           Szcast/Features/Emoji/Service/EmojiSemanticSearchEngine.swift \
                           Szcast/Features/Emoji/Service/InlineEmojiCompletionService.swift \
                           Szcast/Features/Emoji/Service/FrequentEmojiStore.swift \
                           Szcast/Features/Emoji/Service/PinnedEmojiStore.swift \
                           Szcast/Features/Launcher/Model/SearchRelevance.swift \
                           Szcast/Platform/AppPaths.swift Szcast/Platform/Memo.swift
run emoji-ai-search-test \
                           Szcast/Features/Emoji/Model/EmojiCatalog.swift \
                           Szcast/Features/Emoji/Model/EmojiData.generated.swift \
                           Szcast/Features/Emoji/Service/EmojiIndex.swift \
                           Szcast/Features/Emoji/Service/CustomEmojiKeywordStore.swift \
                           Szcast/Features/Emoji/Service/EmojiSemanticSearchEngine.swift \
                           Szcast/Features/Emoji/Service/EmojiAISearchService.swift \
                           Szcast/Features/Emoji/Service/FrequentEmojiStore.swift \
                           Szcast/Features/Launcher/Model/SearchRelevance.swift \
                           Szcast/Platform/AppPaths.swift Szcast/Platform/Memo.swift
run emoji-search-test      Szcast/Features/Emoji/Model/EmojiCatalog.swift \
                           Szcast/Features/Emoji/Model/EmojiData.generated.swift \
                           Szcast/Features/Emoji/Service/EmojiIndex.swift \
                           Szcast/Features/Emoji/Service/CustomEmojiKeywordStore.swift \
                           Szcast/Features/Emoji/Service/EmojiSemanticSearchEngine.swift \
                           Szcast/Features/Emoji/Service/FrequentEmojiStore.swift \
                           Szcast/Features/Emoji/Service/PinnedEmojiStore.swift \
                           Szcast/Features/Launcher/Model/SearchRelevance.swift \
                           Szcast/Platform/AppPaths.swift Szcast/Platform/Memo.swift
run index emoji-search-performance \
                           Szcast/Features/Emoji/Model/EmojiCatalog.swift \
                           Szcast/Features/Emoji/Model/EmojiData.generated.swift \
                           Szcast/Features/Emoji/Service/EmojiIndex.swift \
                           Szcast/Features/Emoji/Service/CustomEmojiKeywordStore.swift \
                           Szcast/Features/Emoji/Service/EmojiSemanticSearchEngine.swift \
                           Szcast/Features/Emoji/Service/FrequentEmojiStore.swift \
                           Szcast/Features/Launcher/Model/SearchRelevance.swift \
                           Szcast/Platform/AppPaths.swift Szcast/Platform/Memo.swift
run palette-selection-test Szcast/Features/PaletteRowIndex.swift \
                           Szcast/Features/Emoji/Model/EmojiGridGeometry.swift
run appearance-test        Szcast/Platform/Appearance.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift Szcast/DesignSystem/Theme.swift \
                           Szcast/DesignSystem/InterfaceMetrics.swift \
                           Szcast/Features/Settings/AppAppearance.swift
run palette-theme-preset-test Szcast/Platform/Appearance.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift \
                           Szcast/DesignSystem/Theme.swift
run language-test          Szcast/Features/Settings/AppLanguage.swift
run localized-resource-test Szcast/Platform/LocalizedResource.swift
run relaunch-test          Szcast/App/AppDelegate.swift Szcast/Platform/RelaunchRunner.swift
run interface-size-test    Szcast/Platform/Appearance.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift Szcast/DesignSystem/Theme.swift \
                           Szcast/DesignSystem/InterfaceMetrics.swift \
                           Szcast/Features/Settings/InterfaceSize.swift \
                           Szcast/Features/Extensions/Model/ExtensionFormMetrics.swift
run palette-placement-test Szcast/Platform/Appearance.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift Szcast/DesignSystem/Theme.swift \
                           Szcast/DesignSystem/InterfaceMetrics.swift \
                           Szcast/Features/Settings/InterfaceSize.swift \
                           Szcast/Palette/PalettePlacement.swift
run palette-menu-click-test Szcast/Platform/Appearance.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift Szcast/DesignSystem/Theme.swift \
                           Szcast/Platform/WindowLevel.swift \
                           Szcast/Platform/NotificationToken.swift \
                           Szcast/DesignSystem/Interaction/KeyboardFocus.swift \
                           Szcast/DesignSystem/Interaction/Motion.swift \
                           Szcast/DesignSystem/Interaction/AnimatedPanel.swift \
                           Szcast/Palette/PalettePanel.swift
run form-input-test        Szcast/Platform/Appearance.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift Szcast/DesignSystem/Theme.swift \
                           Szcast/DesignSystem/InterfaceMetrics.swift \
                           Szcast/DesignSystem/FormTextInput.swift \
                           Szcast/DesignSystem/FormTextArea.swift
run scroll-reveal-test     Szcast/DesignSystem/Scrolling/SelectionReveal.swift
run redaction-test         Szcast/DesignSystem/RedactedPlaceholder.swift
run keyboard-focus-test    Szcast/DesignSystem/Interaction/KeyboardFocus.swift
run command-escape-tap-test Szcast/Palette/CommandEscapeTap.swift
run palette-escape-test    Szcast/Palette/PaletteMode.swift \
                           Szcast/Palette/PaletteEscapeAction.swift \
                           Szcast/Palette/CommandEscapeTap.swift \
                           Szcast/Features/Settings/EscapeKeyBehavior.swift \
                           Szcast/Features/Quicklinks/Model/Quicklink.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift \
                           Szcast/Features/CustomCommands/Model/CustomCommand.swift
run palette-navigation-test Szcast/Palette/PaletteState.swift \
                           Szcast/Palette/PaletteMode.swift \
                           Szcast/Palette/ActionMenuSearchQuery.swift \
                           Szcast/Features/Launcher/Model/SearchRelevance.swift \
                           Szcast/Palette/HoverArming.swift \
                           Szcast/Features/Emoji/Model/EmojiCatalog.swift \
                           Szcast/Features/Clipboard/Model/ClipboardStore.swift \
                           Szcast/Platform/QuickLookPolicy.swift \
                           Szcast/Platform/Images/ImageDerivative.swift \
                           Szcast/Features/Clipboard/Model/ClipboardFilter.swift \
                           Szcast/Features/Clipboard/Model/ClipboardFileKind.swift \
                           Szcast/Features/FileSearch/Model/FileSearchFilter.swift \
                           Szcast/Features/Clipboard/Model/ColorValue.swift \
                           Szcast/Features/Clipboard/Model/ColorFormat.swift \
                           Szcast/Features/Clipboard/Model/ColorSpaces.swift \
                           Szcast/Features/Quicklinks/Model/Quicklink.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift \
                           Szcast/Features/CustomCommands/Model/CustomCommand.swift
run palette-filter-test    Szcast/Palette/PaletteMode.swift \
                           Szcast/Palette/PaletteFilterAction.swift \
                           Szcast/Features/Quicklinks/Model/Quicklink.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift \
                           Szcast/Features/CustomCommands/Model/CustomCommand.swift
run action-menu-search-test Szcast/Palette/ActionMenuSearchQuery.swift \
                            Szcast/Features/Launcher/Model/SearchRelevance.swift
run launcher-query-remainder-test Szcast/Features/Launcher/Model/SearchRelevance.swift \
                            Szcast/Features/Launcher/Model/ScriptRomanization.swift \
                            Szcast/Features/Launcher/Model/LauncherMatch.swift \
                            Szcast/Features/Launcher/Model/EntryNaming.swift
run palette-shortcut-test  Szcast/Palette/PaletteShortcut.swift \
                           Szcast/Palette/PaletteShortcutRouter.swift
run ascii-layout-test      Szcast/Platform/ASCIIKeyboardLayout.swift
run palette-tab-test       Szcast/Palette/PaletteMode.swift \
                           Szcast/Palette/PaletteTabAction.swift \
                           Szcast/Features/Quicklinks/Model/Quicklink.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift \
                           Szcast/Features/CustomCommands/Model/CustomCommand.swift
run compact-bar-test       Szcast/Features/Launcher/Model/CompactBarSelection.swift \
                           Szcast/Features/Settings/AppSettingsKey.swift \
                           Szcast/Features/Settings/Model/*.swift \
                           Szcast/Features/Launcher/Model/CommandID.swift \
                           Szcast/Features/HotKeys/Model/HotKeyAction.swift \
                           Szcast/Features/QuickActions/Model/QuickAction.swift \
                           Szcast/Features/QuickActions/Model/BuiltInQuickAction.swift \
                           Szcast/Features/QuickActions/Model/CustomQuickAction.swift \
                           Szcast/Features/Quicklinks/Model/Quicklink.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift \
                           Szcast/Features/SystemActions/Model/SystemAction.swift \
                           Szcast/Features/WindowManagement/Model/WindowCommand.swift \
                           Szcast/Features/Snippets/Model/Snippet.swift \
                           Szcast/Platform/LocalizedResource.swift
run fallback-test          Szcast/Features/Launcher/Model/Fallback.swift \
                           Szcast/Features/Launcher/Model/CommandID.swift \
                           Szcast/Features/Launcher/Model/DefaultFallbacks.swift \
                           Szcast/Features/HotKeys/Model/HotKeyAction.swift \
                           Szcast/Features/QuickActions/Model/QuickAction.swift \
                           Szcast/Features/QuickActions/Model/BuiltInQuickAction.swift \
                           Szcast/Features/QuickActions/Model/CustomQuickAction.swift \
                           Szcast/Features/Quicklinks/Model/Quicklink.swift \
                           Szcast/Features/Quicklinks/Model/DefaultQuicklinks.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift \
                           Szcast/Features/SystemActions/Model/SystemAction.swift \
                           Szcast/Features/WindowManagement/Model/WindowCommand.swift \
                           Szcast/Features/Snippets/Model/Snippet.swift \
                           Szcast/Platform/LocalizedResource.swift
run dictionary-test        Szcast/Features/Dictionary/Model/DictionaryEntry.swift \
                           Szcast/Features/Dictionary/Model/DictionaryMarkup.swift
run dictation-context-lifecycle-test \
                           Szcast/Features/Dictation/Model/DictationVocabularyExtractor.swift \
                           Szcast/Features/Dictation/Model/DictationSourcePolicy.swift \
                           Szcast/Features/Dictation/Model/DictationContextRanking.swift \
                           Szcast/Features/Dictation/Model/DictationContextGate.swift \
                           Szcast/Features/Dictation/Service/DictationContextIndex.swift \
                           Szcast/Features/Dictation/Service/DictationContextLookup.swift
run dictation-context-ranking-test \
                           Szcast/Features/Dictation/Model/DictationVocabularyExtractor.swift \
                           Szcast/Features/Dictation/Model/DictationSourcePolicy.swift \
                           Szcast/Features/Dictation/Model/DictationContextRanking.swift \
                           Szcast/Features/Dictation/Service/DictationContextIndex.swift
run dictation-context-index-test \
                           Szcast/Features/Dictation/Model/DictationContextRanking.swift \
                           Szcast/Features/Dictation/Model/DictationVocabularyExtractor.swift \
                           Szcast/Features/Dictation/Model/DictationSourcePolicy.swift \
                           Szcast/Features/Dictation/Service/DictationContextIndex.swift
run dictation-source-policy-test \
                           Szcast/Features/Dictation/Model/DictationVocabularyExtractor.swift \
                           Szcast/Features/Dictation/Model/DictationSourcePolicy.swift
run dictation-source-scanner-test \
                           Szcast/Features/Dictation/Model/DictationContextRanking.swift \
                           Szcast/Features/Dictation/Model/DictationVocabularyExtractor.swift \
                           Szcast/Features/Dictation/Model/DictationSourcePolicy.swift \
                           Szcast/Features/Dictation/Service/DictationContextIndex.swift \
                           Szcast/Features/Dictation/Service/DictationSourceScanner.swift
run dictation-test         Tests/DictationAccuracyCases.swift Szcast/Platform/ASCIIKeyboardLayout.swift Szcast/Features/HotKeys/Model/HIDKeyMapping.swift Szcast/Features/HotKeys/Model/HyperKey.swift Szcast/Features/HotKeys/Model/DoubleTapModifier.swift Szcast/Features/HotKeys/Model/ModifierKey.swift Szcast/Features/HotKeys/Model/HotKeyBinding.swift Szcast/Features/HotKeys/Service/KeyShortcut.swift Szcast/Features/Dictation/Model/DictationHotkeyPreset.swift Szcast/Features/Dictation/Model/DictationProvider.swift Szcast/Features/Dictation/Model/DictationModel.swift Szcast/Features/Dictation/Model/DictationTextModel.swift Szcast/Features/Dictation/Model/DictationSupportModel.swift Szcast/Features/Dictation/Model/DictationIdleRelease.swift Szcast/Features/Dictation/Model/RemoteDesktopPasteMode.swift Szcast/Features/Dictation/Model/DictationLanguage.swift Szcast/Features/Dictation/Model/DictationTextFormatter.swift Szcast/Features/Dictation/Model/DictationTextFormatter+Punctuation.swift Szcast/Features/Dictation/Model/DictationTextFormatter+SelfRepair.swift Szcast/Features/Dictation/Model/DictationS1Settings.swift Szcast/Features/Dictation/Model/AppStyleRouter.swift Szcast/Features/Dictation/Model/DictationTransform.swift Szcast/Features/Dictation/Model/DictationHistoryItem.swift Szcast/Features/Dictation/Model/MeetingNote.swift Szcast/Features/Dictation/Model/TimedTranscript.swift Szcast/Features/Dictation/Model/TranscriptExporter.swift Szcast/Features/Dictation/Model/TranscriptStore.swift Szcast/Features/Dictation/Service/DictationHistoryStore.swift Szcast/Features/Dictation/Model/CustomWord.swift Szcast/Features/Dictation/Model/CustomWordsCSV.swift Szcast/Features/Dictation/Model/DictationSnippet.swift Szcast/Features/Dictation/Model/VocabularyPack.swift Szcast/Features/Dictation/Model/DictationVocabularyExtractor.swift Szcast/Features/Dictation/Model/DictationSourcePolicy.swift Szcast/Features/Dictation/Service/DictationDictionaryStore.swift Szcast/Features/Dictation/Service/DictationDictionaryStore+Rules.swift Szcast/Features/Dictation/Service/DictationDictionaryStore+Phonetic.swift Szcast/Features/Dictation/Service/DictationDictionaryStore+Persistence.swift Szcast/Features/Dictation/Service/DictationWordRepository.swift Szcast/Features/Dictation/Model/DictationUserPatterns.swift Szcast/Features/Dictation/Service/DictationPatternStore.swift Szcast/Features/Dictation/Model/DictationVoiceProfile.swift Szcast/Features/Dictation/Model/DictationVoiceAnalyzer.swift Szcast/Features/Dictation/Service/DictationVoiceNarrator.swift Szcast/Features/Dictation/Service/DictationS1Polisher.swift Szcast/Features/Dictation/Service/DictationS1Downloader.swift Szcast/Features/Dictation/Service/DictationLlamaServerManager.swift Szcast/Features/Dictation/Service/DictationServerIdentity.swift Szcast/Features/Dictation/Model/OffMainModelTeardown.swift Szcast/Platform/AppPaths.swift Szcast/Platform/Compression/Zlib.swift
run dictation-bench-test   Szcast/Features/Dictation/Model/DictationProvider.swift Szcast/Features/Dictation/Model/DictationModel.swift Szcast/Features/Dictation/Model/DictationSupportModel.swift Szcast/Features/Dictation/Model/DictationLanguage.swift Szcast/Features/Dictation/Model/DictationAudioChunks.swift Szcast/Features/Dictation/Model/DictationTextFormatter.swift Szcast/Features/Dictation/Model/DictationTextFormatter+Punctuation.swift Szcast/Features/Dictation/Model/DictationTextFormatter+SelfRepair.swift Szcast/Features/Dictation/Model/DictationS1Settings.swift Szcast/Features/Dictation/Model/DictationIdleRelease.swift
run dictation-cue-test     Szcast/Features/Dictation/Service/DictationCueRunner.swift
run dictation-capture-test Szcast/Features/Dictation/Model/DictationModel.swift \
                           Szcast/Features/Dictation/Model/DictationSupportModel.swift \
                           Szcast/Features/Dictation/Model/DictationIdleRelease.swift \
                           Szcast/Features/Dictation/Model/DictationAudioChunks.swift \
                           Szcast/Features/Dictation/Model/TimedTranscript.swift \
                           Szcast/Features/Dictation/Service/DictationWire.swift \
                           Szcast/Features/Dictation/Service/DictationSpectrum.swift \
                           Szcast/Features/Dictation/Service/DictationCapture.swift \
                           Szcast/Features/Dictation/Service/SystemAudioTapCapture.swift
run dictation-server-identity-test Szcast/Features/Dictation/Service/DictationServerIdentity.swift
run llama-server-orphan-test \
                           Szcast/Features/Dictation/Service/DictationServerIdentity.swift \
                           Szcast/Features/Dictation/Service/DictationLlamaServerManager.swift \
                           Szcast/Features/Dictation/Service/DictationS1Downloader.swift \
                           Szcast/Features/Dictation/Service/DictationS1Polisher.swift \
                           Szcast/Features/Dictation/Model/DictationTextModel.swift \
                           Szcast/Features/Dictation/Model/DictationIdleRelease.swift \
                           Szcast/Features/Dictation/Model/DictationS1Settings.swift \
                           Szcast/Features/Dictation/Model/OffMainModelTeardown.swift \
                           Szcast/Platform/AppPaths.swift
run dictation-field-test   Szcast/Features/Dictation/Model/DictationModel.swift \
                           Szcast/Features/Dictation/Model/DictationTextModel.swift \
                           Szcast/Features/Dictation/Model/DictationSupportModel.swift \
                           Szcast/Features/Dictation/Model/RemoteDesktopPasteMode.swift \
                           Szcast/Features/Dictation/Model/DictationLanguage.swift \
                           Szcast/Features/Dictation/Model/DictationAudioChunks.swift \
                           Szcast/Features/Dictation/Model/DictationMode.swift \
                           Szcast/Features/Dictation/Model/DictationDestination.swift \
                           Szcast/Features/Dictation/Model/DictationTextFormatter.swift \
                           Szcast/Features/Dictation/Model/DictationTextFormatter+Punctuation.swift \
                           Szcast/Features/Dictation/Model/DictationTextFormatter+SelfRepair.swift \
                           Szcast/Features/Dictation/Model/DictationOtherAudioMode.swift \
                           Szcast/Features/Dictation/Model/DictationS1Settings.swift \
                           Szcast/Features/Dictation/Model/AppStyleRouter.swift \
                           Szcast/Features/Dictation/Model/DictationTransform.swift \
                           Szcast/Features/Dictation/Model/DictationIdleRelease.swift \
                           Szcast/Features/Dictation/Model/CustomWord.swift \
                           Szcast/Features/Dictation/Model/CustomWordsCSV.swift \
                           Szcast/Features/Dictation/Model/VocabularyPack.swift \
                           Szcast/Features/Dictation/Model/DictationSnippet.swift \
                           Szcast/Features/Dictation/Model/DictationHistoryItem.swift \
                           Szcast/Features/Dictation/Model/MeetingNote.swift \
                           Szcast/Features/Dictation/Model/TimedTranscript.swift \
                           Szcast/Features/Dictation/Model/TranscriptExporter.swift \
                           Szcast/Features/Dictation/Model/TranscriptStore.swift \
                           Szcast/Features/Dictation/Model/DictationProvider.swift \
                           Szcast/Features/Dictation/Service/DictationFileTranscriber.swift \
                           Szcast/Features/Dictation/Service/DictationLivePreviewRecognizer.swift \
                           Szcast/Features/Dictation/Service/DictationWire.swift \
                           Szcast/Features/Dictation/Service/DictationCoordinator.swift \
                           Szcast/Features/Dictation/Service/DictationCoordinator+Session.swift \
                           Szcast/Features/Dictation/Service/DictationCoordinator+Accept.swift \
                           Szcast/Features/Dictation/Service/DictationCoordinator+Context.swift \
                           Szcast/Features/Dictation/Service/DictationCoordinator+Actions.swift \
                           Szcast/Features/Dictation/Service/DictationCoordinator+PostPaste.swift \
                           Szcast/Features/Dictation/Service/DictationCoordinator+Processing.swift \
                           Szcast/Features/Dictation/Service/DictationCoordinator+Transcription.swift \
                           Szcast/Features/Dictation/Model/DictationVoiceProfile.swift \
                           Szcast/Features/Dictation/Model/DictationVoiceAnalyzer.swift \
                           Szcast/Features/Dictation/Service/DictationVoiceNarrator.swift \
                           Szcast/Features/Dictation/Service/DictationInsertionContext.swift \
                           Szcast/Features/Dictation/Model/DictationVocabularyExtractor.swift \
                           Szcast/Features/Dictation/Model/DictationSourcePolicy.swift \
                           Szcast/Features/Dictation/Model/DictationContextRanking.swift \
                           Szcast/Features/Dictation/Model/DictationContextGate.swift \
                           Szcast/Features/Dictation/Service/DictationContextIndex.swift \
                           Szcast/Features/Dictation/Service/DictationContextLookup.swift \
                           Szcast/Features/Dictation/Service/DictationScreenContextService.swift \
                           Szcast/Features/Dictation/Service/DictationWordRepository.swift \
                           Szcast/Features/Dictation/Model/DictationUserPatterns.swift \
                           Szcast/Features/Dictation/Service/DictationPatternStore.swift \
                           Szcast/Features/Dictation/Service/DictationDictionaryStore.swift \
                           Szcast/Features/Dictation/Service/DictationDictionaryStore+Rules.swift \
                           Szcast/Features/Dictation/Service/DictationDictionaryStore+Phonetic.swift \
                           Szcast/Features/Dictation/Service/DictationDictionaryStore+Persistence.swift \
                           Szcast/Features/Dictation/Service/DictationHistoryStore.swift \
                           Szcast/Features/Dictation/Service/TranscriptSummaryParser.swift \
                           Szcast/Features/Dictation/Service/TranscriptAIService.swift \
                           Szcast/Features/Dictation/Service/DictationS1Polisher.swift \
                           Szcast/Features/Dictation/Service/DictationLlamaServerManager.swift \
                           Szcast/Features/Dictation/Service/DictationServerIdentity.swift \
                           Szcast/Features/Dictation/Model/OffMainModelTeardown.swift \
                           Szcast/Features/Dictation/Service/GroqAudioService.swift \
                           Szcast/Features/Dictation/Service/DeepgramAudioService.swift \
                           Szcast/Features/Dictation/Service/GroqPolishService.swift \
                           Szcast/Features/AI/Model/AIConnection.swift \
                           Szcast/Features/AI/Model/AppleIntelligence.swift \
                           Szcast/Platform/KeychainSecretStore.swift \
                           Szcast/DesignSystem/ChatTypography.swift \
                           Szcast/Features/AI/UI/ChatComposerTextView.swift \
                           $L/SearchRelevance.swift \
                           Szcast/Features/TextInjection/Model/*.swift \
                           Szcast/Features/TextInjection/Service/*.swift \
                           Szcast/Features/Snippets/Model/*.swift \
                           Szcast/Platform/AccessibilityText.swift \
                           Szcast/Platform/PasteboardFiles.swift \
                           Szcast/Platform/AppPaths.swift \
                           Szcast/Platform/Compression/Zlib.swift \
                           Szcast/Platform/ProcessExit.swift \
                           Szcast/Platform/Appearance.swift Szcast/DesignSystem/PaletteThemePreset.swift Szcast/DesignSystem/Theme.swift
run dictation-volume-test  Szcast/Features/Dictation/Model/DictationVolumeSnapshot.swift \
                           Szcast/Features/Dictation/Model/DictationOtherAudioMode.swift \
                           Szcast/Features/Dictation/Service/DictationAudioDucker.swift \
                           Szcast/Platform/AppPaths.swift
run index -O dictation-performance Szcast/Platform/ProcessExit.swift \
                           Szcast/Features/Dictation/Model/DictationModel.swift \
                           Szcast/Features/Dictation/Model/TimedTranscript.swift \
                           Szcast/Features/Dictation/Service/DictationWire.swift
run dictation-inference-test Szcast/Features/Dictation/Model/DictationModel.swift \
    Szcast/Features/Dictation/Model/DictationAudioChunks.swift \
    Szcast/Features/Dictation/Model/DictationLanguage.swift \
    Szcast/Features/Dictation/Model/TimedTranscript.swift \
    Szcast/Features/Dictation/Model/SpeakerClustering.swift \
    Szcast/Features/Dictation/Service/DictationSpectrum.swift \
    Szcast/Features/Dictation/Service/DictationWire.swift \
    Szcast/Features/Dictation/Helper/DictationTensor.swift Szcast/Features/Dictation/Helper/DictationTokenizer.swift \
    Szcast/Features/Dictation/Helper/DictationMel.swift \
    Szcast/Features/Dictation/Helper/ParakeetCTCRecognizer.swift
run dictation-worker-test  Szcast/Features/Dictation/Model/DictationModel.swift \
                           Szcast/Features/Dictation/Model/DictationSupportModel.swift \
                           Szcast/Features/Dictation/Model/DictationIdleRelease.swift \
                           Szcast/Features/Dictation/Model/DictationAudioChunks.swift \
                           Szcast/Features/Dictation/Model/TimedTranscript.swift \
                           Szcast/Features/Dictation/Service/DictationWire.swift \
                           Szcast/Features/Dictation/Service/DictationWorker.swift \
                           Szcast/Features/Dictation/Service/DictationModelStore.swift \
                           Szcast/Features/Dictation/Service/DictationModelDownloader.swift \
                           Szcast/Features/Settings/Model/StoredDefaults.swift \
                           Szcast/Platform/ProcessExit.swift Szcast/Platform/AppPaths.swift
run transcript-store-test  Szcast/Features/Dictation/Model/DictationHistoryItem.swift \
                           Szcast/Features/Dictation/Model/MeetingNote.swift \
                           Szcast/Features/Dictation/Model/TimedTranscript.swift \
                           Szcast/Features/Dictation/Model/DictationVoiceProfile.swift \
                           Szcast/Features/Dictation/Model/TranscriptStore.swift \
                           Szcast/Features/Dictation/Service/DictationHistoryStore.swift \
                           Szcast/Platform/AppPaths.swift
run transcript-migration-test Szcast/Features/Dictation/Model/DictationHistoryItem.swift \
                           Szcast/Features/Dictation/Model/MeetingNote.swift \
                           Szcast/Features/Dictation/Model/TimedTranscript.swift \
                           Szcast/Features/Dictation/Model/DictationVoiceProfile.swift \
                           Szcast/Features/Dictation/Model/TranscriptStore.swift \
                           Szcast/Platform/AppPaths.swift
run transcript-export-test Szcast/Features/Dictation/Model/TimedTranscript.swift \
                           Szcast/Features/Dictation/Model/TranscriptExporter.swift \
                           Szcast/Features/Dictation/Service/TranscriptPDFExporter.swift \
                           Szcast/Platform/Compression/Zlib.swift
run notetaker-test         Szcast/Features/Dictation/Model/MeetingNote.swift \
                           Szcast/Features/Dictation/Model/MeetingNoteTemplate.swift \
                           Szcast/Features/Dictation/Model/TimedTranscript.swift \
                           Szcast/Features/Dictation/Model/TranscriptExporter.swift \
                           Szcast/Features/Dictation/Model/DictationVoiceProfile.swift \
                           Szcast/Features/Dictation/Model/TranscriptStore.swift \
                           Szcast/Features/Dictation/Model/DictationHistoryItem.swift \
                           Szcast/Platform/AppPaths.swift \
                           Szcast/Platform/Compression/Zlib.swift
run dictation-vad-diarization-test \
                           Szcast/Features/Dictation/Model/DictationModel.swift \
                           Szcast/Features/Dictation/Model/DictationTextModel.swift \
                           Szcast/Features/Dictation/Model/DictationProvider.swift \
                           Szcast/Features/Dictation/Model/DictationSupportModel.swift \
                           Szcast/Features/Dictation/Model/DictationHistoryItem.swift \
                           Szcast/Features/Dictation/Model/MeetingNote.swift \
                           Szcast/Features/Dictation/Model/DictationS1Settings.swift \
                           Szcast/Features/Dictation/Model/DictationIdleRelease.swift \
                           Szcast/Features/Dictation/Model/TimedTranscript.swift \
                           Szcast/Features/Dictation/Model/TranscriptExporter.swift \
                           Szcast/Features/Dictation/Model/SpeakerClustering.swift \
                           Szcast/Features/Dictation/Service/TranscriptSummaryParser.swift \
                           Szcast/Features/Dictation/Service/TranscriptAIService.swift \
                           Szcast/Features/Dictation/Service/DictationS1Polisher.swift \
                           Szcast/Features/Dictation/Service/DictationS1Downloader.swift \
                           Szcast/Features/Dictation/Service/DictationLlamaServerManager.swift \
                           Szcast/Features/Dictation/Service/DictationServerIdentity.swift \
                           Szcast/Features/Dictation/Model/OffMainModelTeardown.swift \
                           Szcast/Features/Dictation/Service/GroqPolishService.swift \
                           Szcast/Features/AI/Model/AIConnection.swift \
                           Szcast/Features/AI/Model/AppleIntelligence.swift \
                           Szcast/Platform/AppPaths.swift \
                           Szcast/Platform/Compression/Zlib.swift
run media-ingest-test      Szcast/Features/Dictation/Model/TimedTranscript.swift \
                           Szcast/Features/Dictation/Model/DictationHistoryItem.swift \
                           Szcast/Features/Dictation/Model/MeetingNote.swift \
                           Szcast/Features/Dictation/Service/DictationFileTranscriber.swift \
                           Szcast/Features/Dictation/Service/MediaFetchService.swift \
                           Szcast/Platform/EphemeralHTTP.swift \
                           Szcast/Platform/ExecutableLocator.swift \
                           Szcast/Platform/ProcessExit.swift
run hotkey-test            Szcast/Features/HotKeys/Model/DoubleTapModifier.swift \
                           Szcast/Features/HotKeys/Model/ModifierKey.swift \
                           Szcast/Features/HotKeys/Model/ModifierKeyDetector.swift \
                           Szcast/Features/HotKeys/Model/DoubleTapDetector.swift \
                           Szcast/Features/HotKeys/Model/HotKeyBinding.swift \
                           Szcast/Features/HotKeys/Model/HotKeySpelling.swift \
                           Szcast/Features/HotKeys/Model/HyperKey.swift \
                           Szcast/Features/HotKeys/Model/HIDKeyMapping.swift \
                           Szcast/Platform/ASCIIKeyboardLayout.swift \
                           Szcast/Features/HotKeys/Service/KeyShortcut.swift \
                           Szcast/Features/HotKeys/Model/HotKeyAction.swift \
                           Szcast/Features/QuickActions/Model/QuickAction.swift \
                           Szcast/Features/QuickActions/Model/BuiltInQuickAction.swift \
                           Szcast/Features/QuickActions/Model/CustomQuickAction.swift \
                           Szcast/Features/Launcher/Model/CommandID.swift \
                           Szcast/Features/Quicklinks/Model/Quicklink.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift \
                           Szcast/Features/SystemActions/Model/SystemAction.swift \
                           Szcast/Features/WindowManagement/Model/WindowCommand.swift \
                           Szcast/Features/Snippets/Model/Snippet.swift \
                           Szcast/Platform/LocalizedResource.swift
run callout-test          Szcast/Platform/Appearance.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift Szcast/DesignSystem/Theme.swift \
                           Szcast/DesignSystem/InterfaceMetrics.swift \
                           Szcast/Features/HotKeys/UI/CalloutPlacement.swift
run icon-cache-test        Szcast/Platform/Appearance.swift \
                           Szcast/Platform/Images/SystemIconTheme.swift \
                           Szcast/Platform/Images/RaycastIconTheme.swift \
                           Szcast/Platform/Images/IconCache.swift
run entry-icon-test        Szcast/Platform/Appearance.swift \
                           Szcast/Platform/Images/SystemIconTheme.swift \
                           Szcast/Platform/Images/RaycastIconTheme.swift \
                           Szcast/Platform/Images/IconCache.swift \
                           Szcast/Platform/Images/FileIconStamp.swift
run ext-icon-test          Szcast/Platform/Appearance.swift \
                           Szcast/Platform/Images/SystemIconTheme.swift \
                           Szcast/Platform/AppDisplayName.swift \
                           Szcast/Platform/Images/RaycastIconTheme.swift \
                           Szcast/Platform/Images/IconCache.swift \
                           Szcast/Platform/Compression/Zlib.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift Szcast/DesignSystem/Theme.swift \
                           Szcast/DesignSystem/InterfaceMetrics.swift \
                           Szcast/Features/Extensions/Model/ExtensionBootConfig.swift \
                           Szcast/Features/Extensions/Model/ExtensionLaunchType.swift \
                           Szcast/Features/Extensions/Model/ExtensionManifest.swift \
                           Szcast/Features/Extensions/Model/ExtensionRefreshPolicy.swift \
                           Szcast/Features/Extensions/Model/ExtensionRefreshState.swift \
                           Szcast/Features/Extensions/Model/RenderNode.swift \
                           Szcast/Features/Extensions/Service/ExtensionCatalog.swift \
                           Szcast/Features/Extensions/Service/ExtensionFetcher.swift \
                           Szcast/Platform/ProcessExit.swift \
                           Szcast/Features/Extensions/Service/ExtensionNodeShims.swift \
                           Szcast/Features/Extensions/Service/ExtensionRuntime.swift \
                           Szcast/Features/Extensions/Service/ExtensionIconCache.swift \
                           Szcast/Features/Extensions/UI/ExtensionAnimatedImage.swift \
                           Szcast/Features/Extensions/UI/ExtensionImage.swift \
                           Szcast/Features/Clipboard/Model/ColorValue.swift \
                           Szcast/Features/Clipboard/Model/ColorSpaces.swift
run system-action-test     Szcast/Features/SystemActions/Model/SystemAction.swift \
                           Szcast/Platform/LocalizedResource.swift
run microphone-mute-test   Szcast/Features/SystemActions/Service/SystemActionFailure.swift \
                           Szcast/Features/SystemActions/Service/SystemActionRunner+Microphone.swift
run volume-test            Szcast/Features/SystemActions/Model/VolumeLevel.swift
run window-command-test    Szcast/Features/WindowManagement/Model/WindowCommand.swift \
                           Szcast/Features/WindowManagement/Model/WindowCycle.swift \
                           Szcast/Features/WindowManagement/Model/WindowPlacementEngine.swift \
                           Szcast/Features/WindowManagement/Model/WindowActionMemory.swift \
                           Szcast/Platform/LocalizedResource.swift
run window-preset-test     Szcast/Features/WindowManagement/Model/WindowCommand.swift \
                           Szcast/Features/WindowManagement/Model/WindowShortcutPreset.swift \
                           Szcast/Features/HotKeys/Model/DoubleTapModifier.swift \
                           Szcast/Features/HotKeys/Model/ModifierKey.swift \
                           Szcast/Features/HotKeys/Model/HotKeyBinding.swift \
                           Szcast/Features/HotKeys/Model/HyperKey.swift \
                           Szcast/Features/HotKeys/Model/HIDKeyMapping.swift \
                           Szcast/Platform/ASCIIKeyboardLayout.swift \
                           Szcast/Features/HotKeys/Service/KeyShortcut.swift \
                           Szcast/Platform/LocalizedResource.swift
run space-gesture-test     Szcast/Features/WindowManagement/Model/WindowCommand.swift \
                           Szcast/Features/WindowManagement/Model/SpaceGesture.swift \
                           Szcast/Platform/LocalizedResource.swift
run window-layout-test     Szcast/Features/WindowManagement/Model/WindowCommand.swift \
                           Szcast/Features/WindowManagement/Model/WindowCycle.swift \
                           Szcast/Features/WindowManagement/Model/WindowPlacementEngine.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutAnchor.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutDisplay.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayout.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutGeometry.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutPlan.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutStore.swift \
                           Szcast/Features/WindowManagement/Model/CustomWindowSize.swift \
                           Szcast/Features/WindowManagement/Model/CustomWindowSizeStore.swift \
                           Szcast/Platform/LocalizedResource.swift
run deeplink-test          Szcast/Features/DeepLinks/Model/DeepLink.swift \
                           Szcast/Features/DeepLinks/Model/DeepLinkInput.swift \
                           Szcast/Features/DeepLinks/Model/DeepLinkConsentPolicy.swift \
                           Szcast/Features/DeepLinks/Model/DeepLinkSource.swift \
                           Szcast/Features/DeepLinks/Model/CustomWindowSize+DeepLink.swift \
                           Szcast/Features/Settings/SettingsTab.swift \
                           Szcast/Features/Launcher/Model/CommandID.swift \
                           Szcast/Features/HotKeys/Model/HotKeyAction.swift \
                           Szcast/Features/HotKeys/Model/HotKeyAction+EntryID.swift \
                           Szcast/Features/QuickActions/Model/QuickAction.swift \
                           Szcast/Features/QuickActions/Model/BuiltInQuickAction.swift \
                           Szcast/Features/QuickActions/Model/CustomQuickAction.swift \
                           Szcast/Features/Quicklinks/Model/Quicklink.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift \
                           Szcast/Features/SystemActions/Model/SystemAction.swift \
                           Szcast/Features/CustomCommands/Model/CustomCommand.swift \
                           Szcast/Features/AppleShortcuts/Model/AppleShortcut.swift \
                           Szcast/Features/Snippets/Model/Snippet.swift \
                           Szcast/Features/WindowManagement/Model/WindowCommand.swift \
                           Szcast/Features/WindowManagement/Model/WindowCycle.swift \
                           Szcast/Features/WindowManagement/Model/WindowPlacementEngine.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutAnchor.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutDisplay.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayout.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutGeometry.swift \
                           Szcast/Features/WindowManagement/Model/RoomLayoutKind.swift \
                           Szcast/Features/WindowManagement/Model/RoomLayoutEngine.swift \
                           Szcast/Features/WindowManagement/Model/RoomGrid.swift \
                           Szcast/Features/WindowManagement/Model/RoomWindow.swift \
                           Szcast/Features/WindowManagement/Model/Room.swift \
                           Szcast/Features/WindowManagement/Model/CustomWindowSize.swift \
                           Szcast/Platform/LocalizedResource.swift
run window-room-test       Szcast/Features/WindowManagement/Model/WindowCommand.swift \
                           Szcast/Features/WindowManagement/Model/WindowCycle.swift \
                           Szcast/Features/WindowManagement/Model/WindowPlacementEngine.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutAnchor.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutDisplay.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayout.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutGeometry.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutPlan.swift \
                           Szcast/Features/WindowManagement/Model/RoomLayoutKind.swift \
                           Szcast/Features/WindowManagement/Model/RoomLayoutEngine.swift \
                           Szcast/Features/WindowManagement/Model/RoomGrid.swift \
                           Szcast/Features/WindowManagement/Model/RoomWindow.swift \
                           Szcast/Features/WindowManagement/Model/Room.swift \
                           Szcast/Features/WindowManagement/Model/RoomWindowMatcher.swift \
                           Szcast/Features/WindowManagement/Model/RoomParking.swift \
                           Szcast/Features/WindowManagement/Model/RoomPlan.swift \
                           Szcast/Features/WindowManagement/Model/RoomArrangement.swift \
                           Szcast/Features/WindowManagement/Model/RoomStore.swift \
                           Szcast/Features/WindowManagement/Model/RoomMinimumSizeStore.swift \
                           Szcast/Features/WindowManagement/Model/RoomParkingLedger.swift \
                           Szcast/Platform/LocalizedResource.swift
run window-file-test       Szcast/Features/WindowManagement/Model/WindowCommand.swift \
                           Szcast/Features/WindowManagement/Model/WindowCycle.swift \
                           Szcast/Features/WindowManagement/Model/WindowPlacementEngine.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutAnchor.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutDisplay.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayout.swift \
                           Szcast/Features/WindowManagement/Model/WindowLayoutGeometry.swift \
                           Szcast/Features/WindowManagement/Model/CustomWindowSize.swift \
                           Szcast/Features/WindowManagement/Model/Room.swift \
                           Szcast/Features/WindowManagement/Model/RoomWindow.swift \
                           Szcast/Features/WindowManagement/Model/RoomLayoutKind.swift \
                           Szcast/Features/WindowManagement/Model/RoomGrid.swift \
                           Szcast/Features/WindowManagement/Model/RoomLayoutEngine.swift \
                           Szcast/Features/WindowManagement/Model/WindowManagementFileFormat.swift \
                           Szcast/Features/Settings/Model/SettingsFileJSON.swift \
                           Szcast/Features/Settings/Model/SettingsFileIdentity.swift \
                           Szcast/Platform/LocalizedResource.swift
run command-workflow-test  Szcast/Features/CustomCommands/Model/CustomCommand.swift \
                           Szcast/Features/CustomCommands/Service/CommandWorkflow.swift
run custom-command-test    Szcast/Platform/PseudoTerminal.swift \
                           Szcast/Platform/ProcessExit.swift \
                           Szcast/Features/CustomCommands/Model/CustomCommand.swift \
                           Szcast/Features/CustomCommands/Model/RaycastScriptImport.swift \
                           Szcast/Features/CustomCommands/UI/CustomCommandEditorSession.swift \
                           Szcast/Features/CustomCommands/Service/ShellCommandRunner.swift
run custom-command-list-test Szcast/Features/CustomCommands/Model/CustomCommand.swift \
                             Szcast/Features/CustomCommands/UI/CustomCommandListScreen.swift
run uninstall-coordinator-test Szcast/Features/Uninstall/Model/*.swift \
                           Szcast/Features/Uninstall/UI/UninstallCoordinator.swift
run uninstall-test         Szcast/Features/Uninstall/Model/UninstallTarget.swift \
                           Szcast/Features/Uninstall/Model/UninstallSearchRoot.swift \
                           Szcast/Features/Uninstall/Model/UninstallRules.swift \
                           Szcast/Features/Uninstall/Model/UninstallProtection.swift \
                           Szcast/Features/Uninstall/Model/UninstallPlan.swift
run quicklink-test         Szcast/Platform/AppPaths.swift \
                           Szcast/Platform/Images/ChatGPTIconProvider.swift \
                           Szcast/Platform/FaviconDownloader.swift \
                           Szcast/Platform/EphemeralHTTP.swift \
                           Szcast/Features/Quicklinks/Service/QuicklinkFaviconService.swift \
                           Szcast/Features/Quicklinks/Model/Quicklink.swift \
                           Szcast/Features/Quicklinks/Model/DefaultQuicklinks.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkStore.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkArchive.swift \
                           Szcast/Features/Quicklinks/Model/RaycastQuicklinkImport.swift \
                           Szcast/Features/Quicklinks/UI/QuicklinkEditorSession.swift
run quicklink-coordinator-test Szcast/Platform/AppPaths.swift \
                           Szcast/Platform/Images/ChatGPTIconProvider.swift \
                           Szcast/Platform/FaviconDownloader.swift \
                           Szcast/Platform/EphemeralHTTP.swift \
                           Szcast/Features/Quicklinks/Service/QuicklinkFaviconService.swift \
                           Szcast/Features/Quicklinks/Model/Quicklink.swift \
                           Szcast/Features/Quicklinks/Model/DefaultQuicklinks.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkDestination.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkStore.swift \
                           Szcast/Features/Quicklinks/Model/QuicklinkArchive.swift \
                           Szcast/Features/Quicklinks/UI/QuicklinkCoordinator.swift \
                           Szcast/Features/Quicklinks/UI/QuicklinkEditorSession.swift \
                           Szcast/Features/Quicklinks/UI/QuicklinkArgumentsAccessory.swift \
                           Szcast/Features/Snippets/Model/Snippet.swift \
                           Szcast/Features/Snippets/Model/SnippetTemplateEngine.swift
run slow snippets-test     $L/SearchRelevance.swift \
                           Szcast/Platform/NotificationToken.swift \
                           Szcast/Platform/HealthTicker.swift \
                           Szcast/Platform/AccessibilityText.swift \
                           Szcast/Platform/PasteboardFiles.swift \
                           Szcast/Platform/AppPaths.swift \
                           Szcast/Platform/ProcessExit.swift \
                           Szcast/Platform/Appearance.swift \
                           Szcast/Platform/Images/SystemIconTheme.swift \
                           Szcast/Platform/Images/RaycastIconTheme.swift \
                           Szcast/Platform/Images/ChatGPTIconProvider.swift \
                           Szcast/Platform/Images/IconCache.swift \
                           Szcast/Features/Snippets/Model/*.swift \
                           Szcast/Features/Snippets/Service/*.swift \
                           Szcast/Features/Snippets/UI/SnippetEditorSession.swift \
                           Szcast/Features/Snippets/UI/SnippetArgumentsState.swift \
                           Szcast/Features/TextInjection/Model/*.swift \
                           Szcast/Platform/FaviconDownloader.swift \
                           Szcast/Platform/EphemeralHTTP.swift \
                           Szcast/Features/TextInjection/Service/*.swift
run notes-test             Szcast/Platform/Signposts.swift \
                           $L/SearchRelevance.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/*.swift \
                           Szcast/Features/Notes/Model/NoteSearch.swift \
                           Szcast/Features/Notes/Service/*.swift
run notes-editor-test      Szcast/Platform/Signposts.swift \
                           Szcast/Platform/Appearance.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift Szcast/DesignSystem/Theme.swift \
                           Szcast/DesignSystem/InterfaceMetrics.swift \
                           Szcast/DesignSystem/GlassEffectView.swift \
                           Szcast/DesignSystem/Interaction/Motion.swift \
                           Szcast/DesignSystem/Interaction/AnimatedPanel.swift \
                           Szcast/Platform/NotificationToken.swift \
                           Szcast/Features/TextInjection/Service/InjectableTextView.swift \
                           Szcast/Features/AI/Model/SyntaxGrammar.swift \
                           Szcast/Features/AI/Model/SyntaxStructuredLexers.swift \
                           Szcast/Features/AI/Model/SyntaxHighlighter.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteDocument.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteTitle.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteMarkdown.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteObsidianSyntax.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteMarkdownParser.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteInlineScanner.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteEditPlan.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteEditAction.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteFormatting.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteMarkdownEditing.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteRevealPolicy.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteMarkdownExport.swift \
                           Szcast/Features/Notes/UI/NoteMarkdownTypography.swift \
                           Szcast/Features/Notes/UI/NoteBlockDecoration.swift \
                           Szcast/Features/Notes/UI/NoteBlockDrawingHelpers.swift \
                           Szcast/Features/Notes/UI/NoteMarkdownStyler.swift \
                           Szcast/Features/Notes/UI/NoteMarkdownRenderer.swift \
                           Szcast/Features/Notes/UI/NoteCheckboxGeometry.swift \
                           Szcast/Features/Notes/UI/NoteBlockLayoutFragment.swift \
                           Szcast/Features/Notes/UI/NoteLayoutFragmentProvider.swift \
                           Szcast/Features/Notes/UI/NoteTextViewEditing.swift \
                           Szcast/Platform/InheritedKey.swift \
                           Szcast/Features/Notes/UI/NotesPanel.swift \
                           Szcast/Features/Notes/UI/NoteCompletionController.swift \
                           Szcast/Features/Notes/UI/NoteTextView.swift \
                           Szcast/Features/Notes/UI/NoteEditorView.swift
run dialog-panel-test      Szcast/Platform/Appearance.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift \
                           Szcast/DesignSystem/Theme.swift \
                           Szcast/Platform/WindowLevel.swift \
                           Szcast/Platform/InheritedKey.swift \
                           Szcast/DesignSystem/Interaction/Motion.swift \
                           Szcast/DesignSystem/Interaction/AnimatedPanel.swift \
                           Szcast/Windows/Dialog/DialogPanel.swift
run motion-test            Szcast/Platform/Appearance.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift \
                           Szcast/DesignSystem/Theme.swift \
                           Szcast/Platform/NotificationToken.swift \
                           Szcast/DesignSystem/Interaction/Motion.swift \
                           Szcast/DesignSystem/Interaction/PanelTransition.swift
run -O index notes-editor-performance \
                           Szcast/Platform/Signposts.swift \
                           Szcast/Platform/Appearance.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift Szcast/DesignSystem/Theme.swift \
                           Szcast/DesignSystem/InterfaceMetrics.swift \
                           Szcast/DesignSystem/GlassEffectView.swift \
                           Szcast/DesignSystem/Interaction/Motion.swift \
                           Szcast/DesignSystem/Interaction/AnimatedPanel.swift \
                           Szcast/Platform/NotificationToken.swift \
                           Szcast/Features/TextInjection/Service/InjectableTextView.swift \
                           Szcast/Features/AI/Model/SyntaxGrammar.swift \
                           Szcast/Features/AI/Model/SyntaxStructuredLexers.swift \
                           Szcast/Features/AI/Model/SyntaxHighlighter.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteDocument.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteTitle.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteMarkdown.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteObsidianSyntax.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteMarkdownParser.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteInlineScanner.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteEditPlan.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteEditAction.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteFormatting.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteMarkdownEditing.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteRevealPolicy.swift \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/NoteMarkdownExport.swift \
                           Szcast/Features/Notes/UI/NoteMarkdownTypography.swift \
                           Szcast/Features/Notes/UI/NoteBlockDecoration.swift \
                           Szcast/Features/Notes/UI/NoteBlockDrawingHelpers.swift \
                           Szcast/Features/Notes/UI/NoteMarkdownStyler.swift \
                           Szcast/Features/Notes/UI/NoteMarkdownRenderer.swift \
                           Szcast/Features/Notes/UI/NoteCheckboxGeometry.swift \
                           Szcast/Features/Notes/UI/NoteBlockLayoutFragment.swift \
                           Szcast/Features/Notes/UI/NoteLayoutFragmentProvider.swift \
                           Szcast/Features/Notes/UI/NoteTextViewEditing.swift \
                           Szcast/Platform/InheritedKey.swift \
                           Szcast/Features/Notes/UI/NotesPanel.swift \
                           Szcast/Features/Notes/UI/NoteCompletionController.swift \
                           Szcast/Features/Notes/UI/NoteTextView.swift \
                           Szcast/Features/Notes/UI/NoteEditorView.swift
run slow -O raycast-test   Szcast/Features/Backup/Model/RaycastImportError.swift \
                           Szcast/Features/Backup/Service/RaycastDecoder.swift \
                           Szcast/Features/Backup/Service/Scrypt.swift \
                           Szcast/Platform/Compression/Zlib.swift \
                           Szcast/Features/Clipboard/Model/RaycastClipboardImport.swift \
                           Szcast/Features/Clipboard/Model/ClipboardStore.swift \
                           Szcast/Platform/QuickLookPolicy.swift \
                           Szcast/Platform/Images/ImageDerivative.swift \
                           Szcast/Features/Clipboard/Model/ClipboardFilter.swift \
                           Szcast/Features/Clipboard/Model/ClipboardFileKind.swift \
                           Szcast/Features/Clipboard/Model/ColorValue.swift \
                           Szcast/Features/Clipboard/Model/ColorFormat.swift \
                           Szcast/Features/Clipboard/Model/ColorSpaces.swift
run settings-backup-test   Szcast/Features/Settings/AppSettingsKey.swift \
                           Szcast/Features/Backup/Model/SettingsBackupCoverage.swift
run hyper-key-engine-test  Szcast/Features/HotKeys/Model/HyperKeyEngine.swift \
                           Szcast/Features/HotKeys/Model/PhysicalHyperKeyPress.swift \
                           Szcast/Features/HotKeys/Model/HyperKey.swift \
                           Szcast/Features/HotKeys/Model/HIDKeyMapping.swift \
                           Szcast/Features/HotKeys/Model/ModifierKey.swift \
                           Szcast/Features/HotKeys/Model/DoubleTapModifier.swift \
                           Szcast/Features/HotKeys/Model/HotKeyBinding.swift \
                           Szcast/Features/HotKeys/Service/KeyShortcut.swift \
                           Szcast/Platform/ASCIIKeyboardLayout.swift
run hyper-key-test         Szcast/Features/HotKeys/Model/HIDKeyMapping.swift \
                           Szcast/Features/HotKeys/Model/HyperKeyConflictPolicy.swift \
                           Szcast/Features/HotKeys/Service/KeyboardRemapper.swift \
                           Szcast/Features/HotKeys/Service/RemapInstanceLock.swift \
                           Tests/hyper-key-fixtures.swift
run dictation-key-test     Szcast/Features/HotKeys/Model/HIDKeyMapping.swift \
                           Szcast/Features/HotKeys/Model/HyperKeyConflictPolicy.swift \
                           Szcast/Features/HotKeys/Service/KeyboardRemapper.swift \
                           Szcast/Features/HotKeys/Service/RemapInstanceLock.swift \
                           Szcast/Features/HotKeys/Service/DictationKeyManager.swift \
                           Szcast/Platform/HealthTicker.swift \
                           Szcast/Platform/NotificationToken.swift \
                           Tests/hyper-key-fixtures.swift \
                           Tests/dictation-key-fixtures.swift
run hotkey-dispatch-test   Szcast/Features/HotKeys/Model/DefaultHotKeys.swift \
                           Szcast/Features/HotKeys/Model/DoubleTapModifier.swift \
                           Szcast/Features/HotKeys/Model/ModifierKey.swift \
                           Szcast/Features/HotKeys/Model/HotKeyBinding.swift \
                           Szcast/Features/HotKeys/Model/HyperKey.swift \
                           Szcast/Features/HotKeys/Model/HIDKeyMapping.swift \
                           Szcast/Features/HotKeys/Model/HotKeyAction.swift \
                           Szcast/Features/HotKeys/Service/KeyShortcut.swift \
                           Szcast/Features/HotKeys/Service/HotKeyManager.swift \
                           Szcast/Platform/ASCIIKeyboardLayout.swift \
                           Tests/hotkey-dispatch-fixtures.swift
run app-paths-test         Szcast/Platform/AppPaths.swift
run settings-file-test     Szcast/Features/Settings/Model/*.swift \
                           Szcast/Features/Settings/Service/SettingsFileMonitor.swift \
                           Szcast/Features/Settings/Service/SettingsFileRepository.swift \
                           Szcast/Platform/AppPaths.swift
run encrypted-backup-test Szcast/Features/Backup/Model/EncryptedBackup.swift
run backup-scheduler-test  Szcast/Platform/AppPaths.swift \
                           Szcast/Features/Backup/Model/BackupCategory.swift \
                           Szcast/Features/Backup/Model/BackupManifest.swift \
                           Szcast/Features/Backup/Model/BackupClipboardItem.swift \
                           Szcast/Features/Backup/Model/BackupBundle.swift \
                           Szcast/Features/Backup/Model/EncryptedBackup.swift \
                           Szcast/Features/Backup/Service/BackupStaging.swift \
                           Szcast/Features/Backup/Service/BackupScheduler.swift \
                           Szcast/Features/Snippets/Model/Snippet.swift \
                           Szcast/Features/Snippets/Model/SnippetFolder.swift \
                           Szcast/Features/Snippets/Model/SnippetMarkdownSerializer.swift \
                           Szcast/Features/Snippets/Model/SnippetRepository.swift
run auto-type-test        Szcast/Features/TextInjection/Model/AutoTypePolicy.swift
run backup-archive-test   Szcast/Platform/AppPaths.swift \
                           Szcast/Features/Backup/Model/BackupArchive.swift \
                           Szcast/Features/Backup/Model/BackupBundle.swift \
                           Szcast/Features/Backup/Model/BackupCategory.swift \
                           Szcast/Features/Backup/Model/BackupClipboardItem.swift \
                           Szcast/Features/Backup/Model/BackupManifest.swift \
                           Szcast/Features/Backup/Service/BackupStaging.swift
E=Szcast/Features/Extensions
run symbols-test           $E/Service/SymbolCatalog.swift
run ext-cleanup-test       $E/Service/ExtensionCleanup.swift \
                           $E/Service/ExtensionCatalog.swift \
                           Szcast/Platform/AppDisplayName.swift \
                           $E/Model/ExtensionManifest.swift \
                           $E/Model/ExtensionLaunchType.swift \
                           $E/Model/ExtensionRefreshPolicy.swift \
                           $E/Model/ExtensionRefreshState.swift
run ext-refresh-test       $E/Model/ExtensionManifest.swift \
                           Szcast/Platform/AppDisplayName.swift \
                           $E/Model/ExtensionLaunchType.swift \
                           $E/Model/ExtensionRefreshPolicy.swift \
                           $E/Model/ExtensionRefreshState.swift
run ext-metadata-test      $E/Model/ExtensionCommandMetadata.swift \
                           $E/Model/ExtensionMenuBarSnapshot.swift \
                           $E/Service/ExtensionCommandMetadataStore.swift
run ext-version-test       $E/Model/ExtensionListing.swift \
                           $E/Service/ExtensionVersionStore.swift
run ext-store-test         $E/Model/ExtensionGitHubSource.swift \
                           $E/Model/ExtensionListing.swift \
                           $E/Model/ExtensionPackageManager.swift \
                           $E/Model/ExtensionStoreResponse.swift
run ext-form-test          $E/Model/ExtensionFormMetrics.swift \
                           $E/Model/ExtensionFormField.swift \
                           $E/UI/ExtensionFormKey.swift \
                           $E/Model/ExtensionDateExpression.swift \
                           $E/UI/ExtensionListKey.swift \
                           Tests/ext-list-key-test.swift
run ext-image-size-test   $E/Model/ExtensionImageSize.swift
run ext-sign-in-test       $E/Service/ExtensionSignInSession.swift
run ext-accessory-test     $E/Model/RenderNode.swift \
                           $E/Model/ExtensionPickerItem.swift \
                           $E/Model/ExtensionSearchAccessory.swift \
                           Szcast/Platform/KeychainSecretStore.swift \
                           $E/Service/ExtensionStorage.swift
run slow ext-test          -parse-as-library \
                           Tests/ext-menu-bar-test.swift \
                           Tests/ext-fetch-test.swift \
                           Tests/ext-session-test.swift \
                           $E/Model/ExtensionLaunchError.swift \
                           $E/Model/ExtensionMenuBarSnapshot.swift \
                           Szcast/Platform/KeychainSecretStore.swift \
                           $E/Service/ExtensionStorage.swift \
                           $E/Service/ExtensionMenuBarHost.swift \
                           $E/Service/ExtensionMenuBarManager.swift \
                           $E/Model/ExtensionCommandMetadata.swift \
                           $E/Model/ExtensionInstallPolicy.swift \
                           $E/Model/ExtensionListing.swift \
                           $E/Model/ExtensionGitHubSource.swift \
                           $E/Model/ExtensionPackageManager.swift \
                           $E/Model/ExtensionStoreResponse.swift \
                           $E/Model/ExtensionAppearance.swift \
                           $E/Service/ExtensionCommandMetadataStore.swift \
                           $E/Service/ExtensionVersionStore.swift \
                           $E/Service/ExtensionAppearanceStore.swift \
                           $E/Service/ExtensionCleanup.swift \
                           $E/Service/ExtensionStoreClient.swift \
                           $E/Service/ExtensionInstaller.swift \
                           $E/Service/ExtensionSignInSession.swift \
                           $E/UI/ExtensionMenuBarController.swift \
                           $E/UI/ExtensionMenuBarImage.swift \
                           $E/UI/ExtensionTintColors.swift \
                           Szcast/Platform/Appearance.swift \
                           Szcast/Platform/AppDisplayName.swift \
                           Szcast/Platform/Images/SystemIconTheme.swift \
                           Szcast/Platform/Images/RaycastIconTheme.swift \
                           Szcast/Platform/Images/IconCache.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift Szcast/DesignSystem/Theme.swift \
                           Szcast/DesignSystem/InterfaceMetrics.swift \
                           $E/Model/ExtensionBootConfig.swift \
                           $E/Model/ExtensionDeepLink.swift \
                           $E/Model/ExtensionLaunchType.swift \
                           $E/Model/ExtensionFormField.swift \
                           $E/Model/ExtensionGridLayout.swift \
                           $E/Model/ExtensionSearchState.swift \
                           $E/Model/ExtensionManifest.swift \
                           $E/Model/ExtensionRefreshPolicy.swift \
                           $E/Model/ExtensionRefreshState.swift \
                           $E/Model/RenderNode.swift \
                           $E/Model/ExtensionPickerItem.swift \
                           $E/Model/ExtensionSearchAccessory.swift \
                           $E/Service/ExtensionCatalog.swift \
                           $E/Service/ExtensionFetcher.swift \
                           Szcast/Platform/ProcessExit.swift \
                           $E/Service/ExtensionIconCache.swift \
                           $E/Service/ExtensionNodeShims.swift \
                           $E/Service/ExtensionRuntime.swift \
                           $E/Service/ExtensionNameResolver.swift \
                           $E/Service/ExtensionWebSocketBridge.swift \
                           $E/Service/ExtensionHostBridge.swift \
                           $E/Service/ExtensionManager.swift \
                           $E/Service/ExtensionManager+Catalog.swift \
                           $E/Service/ExtensionManager+Execution.swift \
                           $E/Service/ExtensionManager+BackgroundRefresh.swift \
                           $E/Service/ExtensionManager+HostContext.swift \
                           $E/UI/ExtensionAnimatedImage.swift \
                           $E/UI/ExtensionImage.swift \
                           $E/UI/ExtensionScreen.swift \
                           Szcast/Features/PaletteRowIndex.swift \
                           $L/SearchRelevance.swift \
                           Szcast/Platform/Compression/Zlib.swift \
                           Szcast/Features/Clipboard/Model/ColorValue.swift \
                           Szcast/Features/Clipboard/Model/ColorSpaces.swift
run slow lifecycle-stress-test \
                           Szcast/Platform/Signposts.swift \
                           Szcast/Platform/Appearance.swift \
                           Szcast/Platform/AppDisplayName.swift \
                           Szcast/Platform/KeychainSecretStore.swift \
                           Szcast/Platform/ProcessExit.swift \
                           Szcast/Platform/Compression/Zlib.swift \
                           Szcast/Platform/Images/SystemIconTheme.swift \
                           Szcast/Platform/Images/RaycastIconTheme.swift \
                           Szcast/Platform/Images/IconCache.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift \
                           Szcast/DesignSystem/Theme.swift \
                           Szcast/DesignSystem/InterfaceMetrics.swift \
                           Szcast/Palette/PalettePlacement.swift \
                           Szcast/Features/PaletteRowIndex.swift \
                           $L/SearchRelevance.swift \
                           Szcast/Features/Clipboard/Model/ColorValue.swift \
                           Szcast/Features/Clipboard/Model/ColorSpaces.swift \
                           $FS/Model/*.swift \
                           $FS/Service/FileSearchSession.swift \
                           $FILE_INDEX \
                           Packages/SzcastNotesCore/Sources/SzcastNotesCore/*.swift \
                           Szcast/Features/Notes/Model/NoteSearch.swift \
                           Szcast/Features/Notes/Service/*.swift \
                           Szcast/Features/Dictation/Model/DictationVocabularyExtractor.swift \
                           Szcast/Features/Dictation/Model/DictationSourcePolicy.swift \
                           Szcast/Features/Dictation/Model/DictationContextRanking.swift \
                           Szcast/Features/Dictation/Model/DictationContextGate.swift \
                           Szcast/Features/Dictation/Service/DictationContextIndex.swift \
                           Szcast/Features/Dictation/Service/DictationContextLookup.swift \
                           $E/Model/ExtensionLaunchError.swift \
                           $E/Model/ExtensionMenuBarSnapshot.swift \
                           $E/Model/ExtensionCommandMetadata.swift \
                           $E/Model/ExtensionInstallPolicy.swift \
                           $E/Model/ExtensionListing.swift \
                           $E/Model/ExtensionGitHubSource.swift \
                           $E/Model/ExtensionPackageManager.swift \
                           $E/Model/ExtensionStoreResponse.swift \
                           $E/Model/ExtensionAppearance.swift \
                           $E/Model/ExtensionBootConfig.swift \
                           $E/Model/ExtensionDeepLink.swift \
                           $E/Model/ExtensionLaunchType.swift \
                           $E/Model/ExtensionFormField.swift \
                           $E/Model/ExtensionGridLayout.swift \
                           $E/Model/ExtensionSearchState.swift \
                           $E/Model/ExtensionManifest.swift \
                           $E/Model/ExtensionRefreshPolicy.swift \
                           $E/Model/ExtensionRefreshState.swift \
                           $E/Model/RenderNode.swift \
                           $E/Model/ExtensionPickerItem.swift \
                           $E/Model/ExtensionSearchAccessory.swift \
                           $E/Service/ExtensionStorage.swift \
                           $E/Service/ExtensionMenuBarHost.swift \
                           $E/Service/ExtensionMenuBarManager.swift \
                           $E/Service/ExtensionCommandMetadataStore.swift \
                           $E/Service/ExtensionVersionStore.swift \
                           $E/Service/ExtensionAppearanceStore.swift \
                           $E/Service/ExtensionCleanup.swift \
                           $E/Service/ExtensionStoreClient.swift \
                           $E/Service/ExtensionInstaller.swift \
                           $E/Service/ExtensionSignInSession.swift \
                           $E/Service/ExtensionCatalog.swift \
                           $E/Service/ExtensionFetcher.swift \
                           $E/Service/ExtensionIconCache.swift \
                           $E/Service/ExtensionNodeShims.swift \
                           $E/Service/ExtensionRuntime.swift \
                           $E/Service/ExtensionNameResolver.swift \
                           $E/Service/ExtensionWebSocketBridge.swift \
                           $E/Service/ExtensionHostBridge.swift \
                           $E/Service/ExtensionManager.swift \
                           $E/Service/ExtensionManager+Catalog.swift \
                           $E/Service/ExtensionManager+Execution.swift \
                           $E/Service/ExtensionManager+BackgroundRefresh.swift \
                           $E/Service/ExtensionManager+HostContext.swift \
                           $E/UI/ExtensionMenuBarController.swift \
                           $E/UI/ExtensionMenuBarImage.swift \
                           $E/UI/ExtensionTintColors.swift \
                           $E/UI/ExtensionAnimatedImage.swift \
                           $E/UI/ExtensionImage.swift \
                           $E/UI/ExtensionScreen.swift
run settings-history-test  Szcast/Features/Settings/SettingsTab.swift \
                           Szcast/Features/Settings/SettingsHistory.swift \
                           Szcast/Features/Settings/SettingsAnchor.swift \
                           Szcast/Features/Settings/SettingsNavigationState.swift \
                           Szcast/Features/Settings/SettingsSearchCatalog.swift \
                           $L/SearchRelevance.swift \
                           Szcast/Platform/LocalizedResource.swift
run updates-test           Szcast/Features/Updates/Model/*.swift \
                           Szcast/Features/Updates/Service/BundleSignature.swift \
                           Szcast/Features/Updates/Service/UpdateSignature.swift
run update-check-test      Szcast/Features/Updates/Model/*.swift \
                           Szcast/Features/Updates/Service/UpdateCheckStore.swift \
                           Szcast/Platform/AppPaths.swift
run ai-provider-test       Szcast/Features/Settings/AppSettingsKey.swift \
                           Szcast/Platform/KeychainSecretStore.swift \
                           Szcast/Features/AI/Model/*.swift \
                           Szcast/Features/Dictation/Model/DictationTextModel.swift \
                           Szcast/Features/AI/Settings/AISettingsStore.swift \
                           Szcast/Features/AI/Service/CodexAppServerClient.swift \
                           Szcast/Features/AI/Service/InstalledAIProbe.swift \
                           Szcast/Platform/EphemeralHTTP.swift \
                           Szcast/Platform/ExecutableLocator.swift Szcast/Platform/ProcessExit.swift
run opencode-mcp-test      Szcast/Features/AI/Model/*.swift \
                           Szcast/Platform/ExecutableLocator.swift Szcast/Platform/ProcessExit.swift \
                           Szcast/Features/AI/Service/AIProvider.swift \
                           Szcast/Features/AI/Service/AIToolLoopProvider.swift \
                           Szcast/Features/AI/Service/InstalledCLIProvider.swift \
                           Szcast/Platform/EphemeralHTTP.swift \
                           Szcast/Features/AI/Service/OpenCodeMCPBridge.swift
run ai-chat-test           Szcast/Features/AI/Model/AIRequest.swift \
                           Szcast/Features/AI/Model/AIConnection.swift \
                           Szcast/Features/AI/Model/AIConversationOpenPolicy.swift \
                           Szcast/Features/AI/Model/AppleIntelligence.swift \
                           Szcast/Features/AI/Model/AIAttachmentPolicy.swift \
                           Szcast/Features/AI/Model/AIRetention.swift \
                           Szcast/Features/AI/Model/AITool.swift \
                           Szcast/Features/AI/Model/JSONValue.swift \
                           Szcast/Features/AI/Model/ChatMessage.swift \
                           Szcast/Features/AI/Model/ChatSession.swift \
                           Szcast/Features/AI/Model/ChatPreset.swift \
                           Szcast/Features/AI/Model/ChatPresetStore.swift \
                           Szcast/Features/AI/Model/ChatPrompt.swift \
                           Szcast/Platform/EphemeralHTTP.swift \
                           Szcast/Features/AI/Model/ChatPromptStore.swift \
                           Szcast/Features/AI/Model/ChatAgentConfiguration.swift \
                           Szcast/Features/AI/Model/AgentWorkspaceContext.swift \
                           Szcast/Features/AI/Service/BashProcessSession.swift \
                           Szcast/Features/AI/Service/AgentWorkspaceToolService.swift \
                           Szcast/Features/AI/Model/ChatChoices.swift \
                           Szcast/Features/AI/Model/ChatReferences.swift \
                           Szcast/Features/AI/Model/ChatTitle.swift \
                           Szcast/Features/AI/Model/ChatFind.swift \
                           Szcast/Features/AI/Model/ChatCitations.swift \
                           Szcast/Features/AI/Model/ChatToolScope.swift \
                           Szcast/Features/AI/Model/MarkdownBlock.swift \
                           Szcast/Features/AI/Model/MarkdownMath.swift \
                           Szcast/Features/AI/Model/MathFormula.swift \
                           Szcast/Features/AI/Model/MathNode.swift \
                           Szcast/Features/AI/Model/MathSymbolCatalog.swift \
                           Szcast/Features/AI/Service/AIProvider.swift \
                           Szcast/Features/AI/Service/ChatHistoryStore.swift \
                           Szcast/Features/AI/Service/AIToolLoopProvider.swift \
                           Szcast/Features/AI/UI/AIChatState.swift \
                           Szcast/Features/AI/UI/AIChatSurfacesState.swift \
                           Szcast/Features/AI/UI/ChatFindState.swift
run chat-route-observation-test \
                           Szcast/Features/AI/Model/AIRequest.swift \
                           Szcast/Features/AI/Model/AIConnection.swift \
                           Szcast/Features/AI/Model/AIConversationOpenPolicy.swift \
                           Szcast/Features/AI/Model/AppleIntelligence.swift \
                           Szcast/Features/AI/Model/AIAttachmentPolicy.swift \
                           Szcast/Features/AI/Model/AIRetention.swift \
                           Szcast/Features/AI/Model/AITool.swift \
                           Szcast/Features/AI/Model/JSONValue.swift \
                           Szcast/Features/AI/Model/ChatMessage.swift \
                           Szcast/Features/AI/Model/ChatSession.swift \
                           Szcast/Features/AI/Model/ChatPreset.swift \
                           Szcast/Features/AI/Model/ChatPresetStore.swift \
                           Szcast/Features/AI/Model/ChatPrompt.swift \
                           Szcast/Platform/EphemeralHTTP.swift \
                           Szcast/Features/AI/Model/ChatPromptStore.swift \
                           Szcast/Features/AI/Model/ChatAgentConfiguration.swift \
                           Szcast/Features/AI/Model/AgentWorkspaceContext.swift \
                           Szcast/Features/AI/Service/BashProcessSession.swift \
                           Szcast/Features/AI/Service/AgentWorkspaceToolService.swift \
                           Szcast/Features/AI/Model/ChatChoices.swift \
                           Szcast/Features/AI/Model/ChatReferences.swift \
                           Szcast/Features/AI/Model/ChatTitle.swift \
                           Szcast/Features/AI/Model/ChatFind.swift \
                           Szcast/Features/AI/Model/ChatCitations.swift \
                           Szcast/Features/AI/Model/ChatToolScope.swift \
                           Szcast/Features/AI/Model/MarkdownBlock.swift \
                           Szcast/Features/AI/Model/MarkdownMath.swift \
                           Szcast/Features/AI/Model/MathFormula.swift \
                           Szcast/Features/AI/Model/MathNode.swift \
                           Szcast/Features/AI/Model/MathSymbolCatalog.swift \
                           Szcast/Features/AI/Service/AIProvider.swift \
                           Szcast/Features/AI/Service/ChatHistoryStore.swift \
                           Szcast/Features/AI/Service/AIToolLoopProvider.swift \
                           Szcast/Features/AI/UI/AIChatState.swift \
                           Szcast/Features/AI/UI/AIChatSurfacesState.swift
run ai-responses-test      Szcast/Features/AI/Model/AIConnection.swift \
                           Szcast/Features/AI/Model/AppleIntelligence.swift \
                           Szcast/Features/AI/Model/AIModelDiscovery.swift \
                           Szcast/Features/AI/Model/AIRequest.swift \
                           Szcast/Features/AI/Model/AIRequestBody.swift \
                           Szcast/Features/AI/Model/AIStreamDecoder.swift \
                           Szcast/Features/AI/Model/AIResponsesDecoder.swift \
                           Szcast/Features/AI/Model/AIThinkTagDecoder.swift \
                           Szcast/Features/AI/Model/AIProviderFailure.swift \
                           Szcast/Features/AI/Model/AITool.swift \
                           Szcast/Features/AI/Model/JSONValue.swift \
                           Szcast/Features/AI/Service/AIProvider.swift \
                           Szcast/Features/AI/Service/AIToolLoopProvider.swift
run chat-markdown-test     Szcast/Platform/Appearance.swift \
                           Szcast/DesignSystem/PaletteThemePreset.swift Szcast/DesignSystem/Theme.swift \
                           Szcast/DesignSystem/InterfaceMetrics.swift \
                           Szcast/DesignSystem/ChatTypography.swift \
                           Szcast/Features/Settings/InterfaceSize.swift \
                           Szcast/Features/AI/Model/AIRequest.swift \
                           Szcast/Features/AI/Model/AITool.swift \
                           Szcast/Features/AI/Model/JSONValue.swift \
                           Szcast/Features/AI/Model/ChatMessage.swift \
                           Szcast/Features/AI/Model/ChatChoices.swift \
                           Szcast/Features/AI/Model/ChatReferences.swift \
                           Szcast/Features/AI/Model/ChatCitations.swift \
                           Szcast/Features/AI/Model/ChatFind.swift \
                           Szcast/Features/AI/Model/MarkdownBlock.swift \
                           Szcast/Features/AI/Model/MarkdownMath.swift \
                           Szcast/Features/AI/Model/MathFormula.swift \
                           Szcast/Features/AI/Model/MathNode.swift \
                           Szcast/Features/AI/Model/MathSymbolCatalog.swift \
                           Szcast/Features/AI/Model/SyntaxGrammar.swift \
                           Szcast/Features/AI/Model/SyntaxHighlighter.swift \
                           Szcast/Features/AI/Model/SyntaxStructuredLexers.swift \
                           Szcast/Features/AI/UI/ChatTextHighlight.swift \
                           Szcast/Features/AI/UI/ChatMarkdownRenderer.swift \
                           Szcast/Features/AI/UI/MathAttachmentCell.swift \
                           Szcast/Features/AI/UI/MathBox.swift \
                           Szcast/Features/AI/UI/MathFont.swift \
                           Szcast/Features/AI/UI/MathLayoutEngine.swift
run syntax-highlight-test  Szcast/Features/AI/Model/SyntaxGrammar.swift \
                           Szcast/Features/AI/Model/SyntaxHighlighter.swift \
                           Szcast/Features/AI/Model/SyntaxStructuredLexers.swift
run mcp-test               Szcast/Features/Settings/AppSettingsKey.swift \
                           Szcast/Features/AI/Model/AIConnection.swift \
                           Szcast/Features/AI/Model/AppleIntelligence.swift \
                           Szcast/Features/AI/Model/AITool.swift \
                           Szcast/Features/AI/Model/AIToolServer.swift \
                           Szcast/Features/AI/Model/JSONValue.swift \
                           Szcast/Features/MCP/Model/*.swift \
                           Szcast/Features/MCP/Settings/MCPSettingsStore.swift
run -O text-diff-test      Szcast/Features/QuickActions/Model/TextDiffEngine.swift
run index text-diff-performance Szcast/Features/QuickActions/Model/TextDiffEngine.swift
run quick-action-test      Szcast/Features/Settings/AppSettingsKey.swift \
                           Szcast/Features/AI/Model/AIConnection.swift \
                           Szcast/Features/AI/Model/AppleIntelligence.swift \
                           Szcast/Features/AI/Model/ChatGPTSubscription.swift \
                           Szcast/Features/AI/Model/InstalledAI.swift \
                           Szcast/Features/QuickActions/Model/BuiltInQuickAction.swift \
                           Szcast/Features/QuickActions/Model/CustomQuickAction.swift \
                           Szcast/Features/QuickActions/Model/CustomQuickActionStore.swift \
                           Szcast/Features/QuickActions/Model/QuickAction.swift \
                           Szcast/Features/QuickActions/Model/QuickActionFailure.swift \
                           Szcast/Features/QuickActions/Model/QuickActionPrompt.swift \
                           Szcast/Features/QuickActions/Model/QuickActionSettings.swift \
                           Szcast/Features/Dictation/Model/DictationTextModel.swift \
                           Szcast/Features/QuickActions/Settings/QuickActionSettingsStore.swift \
                           Szcast/Platform/LocalizedResource.swift
run apple-intelligence-test Szcast/Features/Settings/AppSettingsKey.swift \
                           Szcast/Features/AI/Model/*.swift \
                           Szcast/Features/AI/Service/AIProvider.swift \
                           Szcast/Platform/EphemeralHTTP.swift \
                           Szcast/Features/AI/Service/AppleIntelligenceProvider.swift
run mcp-oauth-test         Szcast/Platform/ExecutableLocator.swift \
                           Szcast/Platform/ProcessExit.swift \
                           Szcast/Platform/KeychainSecretStore.swift \
                           Szcast/Features/Settings/AppSettingsKey.swift \
                           Szcast/Features/AI/Model/AIConnection.swift \
                           Szcast/Features/AI/Model/AppleIntelligence.swift \
                           Szcast/Features/AI/Model/AITool.swift \
                           Szcast/Features/AI/Model/AIToolServer.swift \
                           Szcast/Features/AI/Model/AIStreamDecoder.swift \
                           Szcast/Features/AI/Model/AIResponsesDecoder.swift \
                           Szcast/Features/AI/Model/AIProviderFailure.swift \
                           Szcast/Features/AI/Model/AIThinkTagDecoder.swift \
                           Szcast/Features/AI/Model/AIRequest.swift \
                           Szcast/Features/AI/Model/JSONValue.swift \
                           Szcast/Features/MCP/Model/*.swift \
                           Szcast/Features/MCP/Service/*.swift
run slow mcp-stdio-test    Szcast/Platform/ExecutableLocator.swift \
                           Szcast/Platform/ProcessExit.swift \
                           Szcast/Platform/KeychainSecretStore.swift \
                           Szcast/Features/Settings/AppSettingsKey.swift \
                           Szcast/Features/AI/Model/AIConnection.swift \
                           Szcast/Features/AI/Model/AppleIntelligence.swift \
                           Szcast/Features/AI/Model/AITool.swift \
                           Szcast/Features/AI/Model/AIToolServer.swift \
                           Szcast/Features/AI/Model/AIStreamDecoder.swift \
                           Szcast/Features/AI/Model/AIResponsesDecoder.swift \
                           Szcast/Features/AI/Model/AIProviderFailure.swift \
                           Szcast/Features/AI/Model/AIThinkTagDecoder.swift \
                           Szcast/Features/AI/Model/AIRequest.swift \
                           Szcast/Features/AI/Model/JSONValue.swift \
                           Szcast/Features/MCP/Model/*.swift \
                           Szcast/Features/MCP/Service/*.swift
run autofill-policy-test   szcast/Features/Autofill/Model/*.swift
run autofill-clipboard-test szcast/Features/Autofill/Service/AutofillClipboard.swift
run browser-link-test      Packages/SzcastBrowserLinkCore/Sources/SzcastBrowserLinkCore/BrowserLinkProtocol.swift \
                           Packages/SzcastBrowserLinkCore/Sources/SzcastBrowserLinkCore/BrowserSite.swift
run usage-day-test         szcast/Features/UsageCount/Model/*.swift
run eye-break-test         szcast/Features/EyeBreaks/Model/*.swift
run focus-timer-test       szcast/Features/FocusTimer/Model/*.swift \
                           szcast/Features/FocusTimer/Service/*.swift
run completion-query-test  szcast/Features/Completion/Model/CompletionItem.swift \
                           szcast/Features/Completion/Model/CompletionQuery.swift
run completion-ranker-test szcast/Features/Learning/Model/LearningModels.swift \
                           szcast/Features/Learning/Model/SuffixQueryMatcher.swift \
                           szcast/Features/Learning/Model/AdaptiveRanker.swift \
                           szcast/Features/Completion/Model/CompletionItem.swift \
                           szcast/Features/Completion/Model/CompletionFuzzyRanker.swift
run completion-template-test szcast/Features/Snippets/Model/Snippet.swift \
                           szcast/Features/Snippets/Model/SnippetFolder.swift \
                           szcast/Features/Completion/Model/CompletionItem.swift \
                           szcast/Features/Completion/Model/CompletionTemplate.swift
run completion-config-test   szcast/Features/Snippets/Model/Snippet.swift \
                           szcast/Features/Snippets/Model/SnippetFolder.swift \
                           szcast/Features/Completion/Model/CompletionItem.swift \
                           szcast/Features/Completion/Model/CompletionQuery.swift \
                           szcast/Features/Completion/Model/CompletionTemplate.swift \
                           szcast/Features/Completion/Model/CompletionTOMLParser.swift \
                           szcast/Features/Completion/Model/CompletionConfig.swift \
                           szcast/Features/Completion/Service/CompletionConfigLoader.swift
run completion-path-test     szcast/Features/Completion/Model/CompletionItem.swift \
                           szcast/Features/Completion/Model/CompletionQuery.swift \
                           szcast/Features/Completion/Model/CompletionPathMatcher.swift \
                           szcast/Features/Completion/Service/CompletionPathService.swift
run completion-project-test  szcast/Features/Snippets/Model/Snippet.swift \
                           szcast/Features/Snippets/Model/SnippetFolder.swift \
                           szcast/Features/Completion/Model/CompletionItem.swift \
                           szcast/Features/Completion/Model/CompletionQuery.swift \
                           szcast/Features/Completion/Model/CompletionTemplate.swift \
                           szcast/Features/Completion/Model/CompletionTOMLParser.swift \
                           szcast/Features/Completion/Model/CompletionConfig.swift \
                           szcast/Features/Completion/Model/CompletionPathMatcher.swift \
                           szcast/Features/Completion/Service/TerminalContextResolver.swift \
                           szcast/Features/Completion/Service/CompletionProjectScanner.swift
run completion-provider-test szcast/Features/Snippets/Model/Snippet.swift \
                           szcast/Features/Snippets/Model/SnippetFolder.swift \
                           szcast/Features/Completion/Model/CompletionItem.swift \
                           szcast/Features/Completion/Model/CompletionQuery.swift \
                           szcast/Features/Completion/Model/CompletionTemplate.swift \
                           szcast/Features/Completion/Model/CompletionTOMLParser.swift \
                           szcast/Features/Completion/Model/CompletionConfig.swift \
                           szcast/Features/Completion/Model/CompletionProviderSpec.swift \
                           szcast/Features/Completion/Service/CompletionCustomRunner.swift
run completion-remote-test szcast/Features/Completion/Model/CompletionItem.swift \
                           szcast/Features/Completion/Model/CompletionQuery.swift \
                           szcast/Features/Completion/Model/CompletionPathMatcher.swift \
                           szcast/Features/Completion/Model/CompletionRemoteProtocol.swift \
                           szcast/Features/Completion/Service/CompletionRemoteSession.swift
run completion-settings-test szcast/Features/Snippets/Model/Snippet.swift \
                           szcast/Features/Snippets/Model/SnippetFolder.swift \
                           szcast/Features/Completion/Model/CompletionItem.swift \
                           szcast/Features/Completion/Model/CompletionQuery.swift \
                           szcast/Features/Completion/Model/CompletionTemplate.swift \
                           szcast/Features/Completion/Model/CompletionTOMLParser.swift \
                           szcast/Features/Completion/Model/CompletionConfig.swift \
                           szcast/Features/Completion/Model/CompletionConfigEditor.swift
run web-search-test        szcast/Features/AI/Model/WebSearchModel.swift \
                           szcast/Features/AI/Service/WebSearchService.swift
run widgets-test           Szcast/Features/Widgets/Model/RootWidgetModels.swift
run ext-widget-test        Szcast/Platform/Appearance.swift \
                           Szcast/Platform/AppDisplayName.swift \
                           Szcast/Platform/Compression/Zlib.swift \
                           Szcast/Platform/ProcessExit.swift \
                           Szcast/Platform/KeychainSecretStore.swift \
                           Szcast/Features/Extensions/Model/ExtensionBootConfig.swift \
                           Szcast/Features/Extensions/Model/ExtensionDeepLink.swift \
                           Szcast/Features/Extensions/Model/ExtensionLaunchError.swift \
                           Szcast/Features/Extensions/Model/ExtensionLaunchType.swift \
                           Szcast/Features/Extensions/Model/ExtensionManifest.swift \
                           Szcast/Features/Extensions/Model/ExtensionPickerItem.swift \
                           Szcast/Features/Extensions/Model/ExtensionRefreshPolicy.swift \
                           Szcast/Features/Extensions/Model/ExtensionRefreshState.swift \
                           Szcast/Features/Extensions/Model/ExtensionSearchAccessory.swift \
                           Szcast/Features/Extensions/Model/RenderNode.swift \
                           Szcast/Features/Extensions/Service/ExtensionCatalog.swift \
                           Szcast/Features/Extensions/Service/ExtensionFetcher.swift \
                           Szcast/Features/Extensions/Service/ExtensionHostBridge.swift \
                           Szcast/Features/Extensions/Service/ExtensionNameResolver.swift \
                           Szcast/Features/Extensions/Service/ExtensionNodeShims.swift \
                           Szcast/Features/Extensions/Service/ExtensionRuntime.swift \
                           Szcast/Features/Extensions/Service/ExtensionSignInSession.swift \
                           Szcast/Features/Extensions/Service/ExtensionStorage.swift \
                           Szcast/Features/Extensions/Service/ExtensionWebSocketBridge.swift \
                           Szcast/Features/Widgets/Model/RootWidgetModels.swift \
                           Szcast/Features/Widgets/Model/ExtensionWidgetModels.swift \
                           Szcast/Features/Widgets/Service/ExtensionWidgetManager.swift
run now-playing-test       Szcast/Features/Widgets/Service/NowPlayingService.swift
run resource-demand-test   $L/SearchRelevance.swift $L/ScriptRomanization.swift \
                           $L/LauncherMatch.swift $L/EntryNaming.swift $L/LauncherOrder.swift \
                           $L/LauncherSuggestions.swift $L/SearchScopes.swift \
                           $L/LauncherRankingStore.swift \
                           $FS/Model/*.swift $FS/Service/FileSearchSession.swift $FILE_INDEX \
                           Szcast/Features/Launcher/Service/AppIndex.swift \
                           Szcast/Features/Launcher/Service/AppLauncher.swift \
                           Szcast/Features/Launcher/Service/RunningAppsMonitor.swift \
                           Szcast/Features/Launcher/Service/FavoritesStore.swift \
                           Szcast/Features/Launcher/Service/AliasStore.swift \
                           Szcast/Features/Launcher/Service/VisibilityStore.swift \
                           Szcast/Features/Launcher/Service/BundleNameCache.swift \
                           Szcast/Platform/AppDisplayName.swift Szcast/Platform/BundleLocalization.swift \
                           Szcast/Platform/SystemLanguages.swift \
                           Szcast/Platform/Images/FileIconStamp.swift Szcast/Platform/Memo.swift \
                           Szcast/Platform/Signposts.swift Szcast/Platform/NotificationToken.swift \
                           Szcast/Platform/LocalizedResource.swift \
                           Szcast/Platform/Appearance.swift \
                           Szcast/Platform/Images/SystemIconTheme.swift \
                           Szcast/Platform/Images/RaycastIconTheme.swift \
                           Szcast/Platform/Images/IconCache.swift \
                           Szcast/Platform/ProcessExit.swift \
                           Szcast/Features/Extensions/Model/ExtensionManifest.swift \
                           Szcast/Features/Extensions/Model/ExtensionRefreshPolicy.swift \
                           Szcast/Features/Extensions/Model/ExtensionRefreshState.swift \
                           Szcast/Features/Dictation/Model/DictationModel.swift \
                           Szcast/Features/Dictation/Model/DictationSupportModel.swift \
                           Szcast/Features/Dictation/Model/DictationIdleRelease.swift \
                           Szcast/Features/Dictation/Model/DictationAudioChunks.swift \
                           Szcast/Features/Dictation/Model/TimedTranscript.swift \
                           Szcast/Features/Dictation/Service/DictationWire.swift \
                           Szcast/Features/Dictation/Service/DictationWorker.swift \
                           Szcast/Features/Dictation/Service/DictationModelStore.swift \
                           Szcast/Features/Dictation/Service/DictationModelDownloader.swift \
                           Szcast/Features/AI/Model/AIRequest.swift \
                           Szcast/Features/AI/Model/AIConnection.swift \
                           Szcast/Features/AI/Model/AIConversationOpenPolicy.swift \
                           Szcast/Features/AI/Model/AppleIntelligence.swift \
                           Szcast/Features/AI/Model/AIAttachmentPolicy.swift \
                           Szcast/Features/AI/Model/AIRetention.swift \
                           Szcast/Features/AI/Model/AITool.swift \
                           Szcast/Features/AI/Model/JSONValue.swift \
                           Szcast/Features/AI/Model/ChatMessage.swift \
                           Szcast/Features/AI/Model/ChatSession.swift \
                           Szcast/Features/AI/Model/ChatPreset.swift \
                           Szcast/Features/AI/Model/ChatPresetStore.swift \
                           Szcast/Features/AI/Model/ChatPrompt.swift \
                           Szcast/Platform/EphemeralHTTP.swift \
                           Szcast/Features/AI/Model/ChatPromptStore.swift \
                           Szcast/Features/AI/Model/ChatAgentConfiguration.swift \
                           Szcast/Features/AI/Model/AgentWorkspaceContext.swift \
                           Szcast/Features/AI/Service/BashProcessSession.swift \
                           Szcast/Features/AI/Service/AgentWorkspaceToolService.swift \
                           Szcast/Features/AI/Model/ChatChoices.swift \
                           Szcast/Features/AI/Model/ChatReferences.swift \
                           Szcast/Features/AI/Model/ChatTitle.swift \
                           Szcast/Features/AI/Model/ChatFind.swift \
                           Szcast/Features/AI/Model/ChatCitations.swift \
                           Szcast/Features/AI/Model/ChatToolScope.swift \
                           Szcast/Features/AI/Model/MarkdownBlock.swift \
                           Szcast/Features/AI/Model/MarkdownMath.swift \
                           Szcast/Features/AI/Model/MathFormula.swift \
                           Szcast/Features/AI/Model/MathNode.swift \
                           Szcast/Features/AI/Model/MathSymbolCatalog.swift \
                           Szcast/Features/AI/Service/AIProvider.swift \
                           Szcast/Features/AI/Service/ChatHistoryStore.swift \
                           Szcast/Features/AI/Service/AIToolLoopProvider.swift \
                           Szcast/Features/AI/UI/AIChatState.swift \
                           Szcast/Features/AI/UI/AIChatSurfacesState.swift \
                           Szcast/Features/AI/UI/ChatFindState.swift


if [ "$emit_db" -eq 1 ]; then
    printf ']\n' >> "$DB"
    [ -f .compile ] || echo '[]' > .compile
    node -e '
const fs = require("node:fs");
const [comp, db] = process.argv.slice(1);
const existing = JSON.parse(fs.readFileSync(comp, "utf8"));
const harnesses = JSON.parse(fs.readFileSync(db, "utf8"));
const kept = existing.filter((e) => !(e.files || []).some((f) => f.includes("/Tests/")));
fs.writeFileSync(comp, JSON.stringify([...kept, ...harnesses], null, 1));
console.log(harnesses.length + " harness entries indexed into .compile");
' .compile "$DB"
    exit 0
fi

if [ "$ran" -eq 0 ]; then
    echo "No harness named '$only'." >&2
    exit 2
fi

# `sort -s` is stable, so the slow harnesses lead and everything else keeps its declaration order.
JOBS="${SZCAST_TEST_JOBS:-4}"
export SZCAST_TEST_TIMEOUT="${SZCAST_TEST_TIMEOUT:-300}"
if [ "$CACHE_MODE" = "on" ]; then
    SZCAST_TEST_CACHE_TOOLCHAIN=$(compute_toolchain_digest 2>/dev/null || true)
    export SZCAST_TEST_CACHE_TOOLCHAIN
else
    unset SZCAST_TEST_CACHE_TOOLCHAIN
fi
started=$SECONDS

# Numbers each result, and names what is still running whenever the output goes quiet.
report() {
    local finished=0 line asked running file
    while :; do
        asked=$SECONDS
        if IFS= read -r -t 15 line; then
            case "$line" in
                "dispatch "*)
                    [ "$finished" -eq "$ran" ] || return 1
                    return "${line#dispatch }";;
            esac
            finished=$((finished + 1))
            printf '[%*d/%d] %s\n' "${#ran}" "$finished" "$ran" "$line"
            continue
        fi
        # Bash 3.2 returns the same status for a timeout and EOF; only EOF comes back at once.
        if [ $((SECONDS - asked)) -lt 10 ]; then return 1; fi
        running=""
        for file in "$BIN"/*.running; do
            [ -e "$file" ] && running="$running $(basename "$file" .running)"
        done
        printf '        \033[2mstill running after %ds:%s\033[0m\n' $((SECONDS - started)) "$running"
    done
}

dispatch() {
    [ -s "$1" ] || return 0
    sort -s -k1,1n "$1" | cut -d' ' -f2- | xargs -P "$2" -L1 "$SELF" --exec
}

# Without this the suite reports "all passed" whenever dispatch itself dies and no harness ran.
if ! {
    dispatch "$QUEUE" "$JOBS"
    echo "dispatch $?"
} | report; then
    echo "harness dispatch failed; no result below can be trusted" >&2
    exit 1
fi
elapsed=$((SECONDS - started))

# A compiler diagnostic is far longer than PIPE_BUF, so the workers log it and it is replayed here.
while read -r _ name _; do
    if [ -f "$BIN/$name.failed" ]; then failed+=("$name"); fi
done < "$QUEUE"

if [ ${#failed[@]} -gt 0 ]; then
    for name in "${failed[@]}"; do
        printf '\n\033[31m--- %s ---\033[0m\n' "$name"
        cat "$BIN/$name.log"
    done
    printf '\n\033[31mFAILED\033[0m  %d of %d harness(es) failed in %ds: %s\n' \
        "${#failed[@]}" "$ran" "$elapsed" "${failed[*]}" >&2
    exit 1
fi
printf '\n\033[32mPASSED\033[0m  All %d harness(es) passed in %ds.\n' "$ran" "$elapsed"
