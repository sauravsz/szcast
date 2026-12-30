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

# The catalog's file name is its table, so only `Localizable` strings land in it.
xcrun xcstringstool sync szcast/Resources/Localizable.xcstrings "${args[@]}"

node Scripts/check-localizations.js
