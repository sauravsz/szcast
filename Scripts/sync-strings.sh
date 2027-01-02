#!/bin/bash
# Merge the strings the compiler extracted into Localizable.xcstrings, as an Xcode build in the IDE
# does; `xcodebuild` alone never writes them back. Run after changing any UI text.
set -euo pipefail
cd "$(dirname "$0")/.." || exit 1

DERIVED=build/strings
# Debug sets SWIFT_USE_INTEGRATED_DRIVER=NO and SWIFT_EXEC=swiftc-jobs.sh in project.yml, which
# suppresses per-file .stringsdata emission; override both here (keeping SWIFT_EXEC with the
# integrated driver fails with "invalid driver name: swiftc-jobs").
xcodebuild build -project szcast.xcodeproj -scheme Szcast -configuration Debug \
    CODE_SIGNING_ALLOWED=NO SWIFT_USE_INTEGRATED_DRIVER=YES SWIFT_EXEC= \
    -derivedDataPath "$DERIVED" -quiet

# A read loop rather than `mapfile`, which is bash 4 — macOS ships bash 3.2.
STRINGS_DIR="$DERIVED/Build/Intermediates.noindex/Szcast.build/Debug/Szcast.build"
args=()
per_file_count=0
while IFS= read -r f; do
    args+=(--stringsdata "$f")
    if [ "${f##*/}" != "ExtractedAppShortcutsMetadata.stringsdata" ]; then
        per_file_count=$((per_file_count + 1))
    fi
done < <(find "$STRINGS_DIR" -name '*.stringsdata')

if [ "$per_file_count" -eq 0 ]; then
    echo "sync-strings: no per-file .stringsdata files found in $STRINGS_DIR (only ExtractedAppShortcutsMetadata.stringsdata or none); aborting before xcstringstool sync to avoid wiping catalog strings stale." >&2
    exit 1
fi

MIN_STRINGS_FILES="${SYNC_STRINGS_MIN_FILES:-50}"
if [ "$per_file_count" -lt "$MIN_STRINGS_FILES" ]; then
    echo "sync-strings: only $per_file_count per-file .stringsdata files found (minimum $MIN_STRINGS_FILES); aborting to avoid partial extraction wiping Localizable.xcstrings." >&2
    exit 1
fi

CATALOG="szcast/Resources/Localizable.xcstrings"
# xcstringstool matches the table by filename. Randomize the directory, not the table.
TMP_DIR="$(mktemp -d "$DERIVED/sync.XXXXXX")"
TMP_CATALOG="$TMP_DIR/${CATALOG##*/}"
trap 'rm -rf "$TMP_DIR"' EXIT
cp "$CATALOG" "$TMP_CATALOG"

# Count stale keys before sync so we catch Xcode regressions that mark the whole catalog stale.
STALE_BEFORE="$(node -e '
const fs = require("fs");
const c = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
const entries = Object.values(c.strings || {});
const stale = entries.filter(e => e.extractionState === "stale").length;
console.log(`${entries.length} ${stale}`);
' "$CATALOG")"
TOTAL_BEFORE="${STALE_BEFORE% *}"
COUNT_STALE_BEFORE="${STALE_BEFORE#* }"

# The catalog's file name is its table, so only `Localizable` strings land in it.
xcrun xcstringstool sync "$TMP_CATALOG" "${args[@]}"

STALE_AFTER="$(node -e '
const fs = require("fs");
const c = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
const entries = Object.values(c.strings || {});
const stale = entries.filter(e => e.extractionState === "stale").length;
console.log(`${entries.length} ${stale}`);
' "$TMP_CATALOG")"
TOTAL_AFTER="${STALE_AFTER% *}"
COUNT_STALE_AFTER="${STALE_AFTER#* }"
STALE_JUMP=$((COUNT_STALE_AFTER - COUNT_STALE_BEFORE))
MAX_STALE_JUMP="${SYNC_STRINGS_MAX_STALE_JUMP:-250}"

if [ "$TOTAL_AFTER" -eq 0 ] || { [ "${SYNC_STRINGS_ALLOW_LARGE_PRUNE:-0}" != "1" ] && [ "$STALE_JUMP" -gt "$MAX_STALE_JUMP" ]; }; then
    echo "sync-strings: aborting — extraction looks incomplete (keys $TOTAL_BEFORE -> $TOTAL_AFTER, stale $COUNT_STALE_BEFORE -> $COUNT_STALE_AFTER, jump +$STALE_JUMP > $MAX_STALE_JUMP). Set SYNC_STRINGS_ALLOW_LARGE_PRUNE=1 if intentional." >&2
    exit 1
fi

mv "$TMP_CATALOG" "$CATALOG"

node Scripts/check-localizations.js
