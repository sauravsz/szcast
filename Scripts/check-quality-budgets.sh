#!/bin/bash
# Quality-budget ratchets for CI and local checks. Explicitly excludes KeeSZ and TOTP paths.
set -euo pipefail

cd "$(dirname "$0")/.." || exit 1

SKIP_SWIFTLINT=0
for arg in "$@"; do
    case "$arg" in
        --skip-swiftlint) SKIP_SWIFTLINT=1 ;;
        -h|--help)
            cat <<'EOF'
Usage: ./Scripts/check-quality-budgets.sh [--skip-swiftlint]

Checks:
  1. SwiftLint zero-error / zero-warning ratchet across non-redacted Swift files.
  2. Non-generated, non-redacted Swift file size ratchets (>1500 lines count & single-file max).
  3. Localization catalog and bundled resource size budgets under szcast/Resources/.
EOF
            exit 0
            ;;
        *)
            echo "Unknown argument: $arg" >&2
            exit 2
            ;;
    esac
done

# Ratchets: tighten as modularization and optimization land; never raise casually.
MAX_SWIFTLINT_ERRORS=0
MAX_SWIFTLINT_WARNINGS=0
MAX_FILES_OVER_1500=13
MAX_SINGLE_FILE_LINES=2450

# Resource byte ceilings (derived from live 2026-12 baseline with headroom for normal edits).
MAX_LOCALIZABLE_BYTES=$((8 * 1024 * 1024))      # baseline ~7.04 MB
MAX_INFOPLIST_STRINGS_BYTES=$((64 * 1024))       # baseline ~17 KB
MAX_RAYCAST_RUNTIME_BYTES=$((512 * 1024))        # baseline ~278 KB
MAX_LLAMA_SERVER_BYTES=$((20 * 1024 * 1024))     # baseline ~15.15 MB
MAX_RESOURCES_TOTAL_BYTES=$((32 * 1024 * 1024))  # baseline ~25.03 MB

failed=0

if [ "$SKIP_SWIFTLINT" -eq 0 ]; then
    if ! command -v swiftlint >/dev/null; then
        echo "✗ swiftlint not found. Install it with:  brew install swiftlint" >&2
        exit 2
    fi
    swiftlint_json="$(mktemp "${TMPDIR:-/tmp}/szcast-swiftlint.XXXXXX")"
    trap 'rm -f "$swiftlint_json"' EXIT
    # SwiftLint exits non-zero on violations; parse JSON and discard stderr progress so redacted names never print.
    swiftlint lint --quiet --reporter json > "$swiftlint_json" 2>/dev/null || true
    if ! python3 - "$swiftlint_json" "$MAX_SWIFTLINT_ERRORS" "$MAX_SWIFTLINT_WARNINGS" <<'PY'
import json
import sys

path, max_errors, max_warnings = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
with open(path, "r", encoding="utf-8") as fh:
    raw = fh.read().strip()
items = json.loads(raw) if raw else []
filtered = [
    item for item in items
    if "keesz" not in item.get("file", "").lower()
    and "totp" not in item.get("file", "").lower()
]
errors = [i for i in filtered if i.get("severity") == "Error"]
warnings = [i for i in filtered if i.get("severity") == "Warning"]
print(f"SwiftLint (non-redacted): {len(errors)} error(s) (budget {max_errors}), "
      f"{len(warnings)} warning(s) (budget {max_warnings})")
if len(errors) > max_errors or len(warnings) > max_warnings:
    for item in (errors + warnings)[:40]:
        rel = item.get("file", "")
        if "/szcast/" in rel:
            rel = rel.split("/szcast/", 1)[1]
        print(f"  {item.get('severity')} [{item.get('rule_id')}] {rel}:{item.get('line')} - {item.get('reason')}",
              file=sys.stderr)
    sys.exit(1)
PY
    then
        failed=1
    fi
fi

if ! python3 - \
    "$MAX_FILES_OVER_1500" \
    "$MAX_SINGLE_FILE_LINES" \
    "$MAX_LOCALIZABLE_BYTES" \
    "$MAX_INFOPLIST_STRINGS_BYTES" \
    "$MAX_RAYCAST_RUNTIME_BYTES" \
    "$MAX_LLAMA_SERVER_BYTES" \
    "$MAX_RESOURCES_TOTAL_BYTES" <<'PY'
import os
import sys

(
    max_over_1500,
    max_single_lines,
    max_localizable,
    max_infoplist,
    max_runtime,
    max_llama,
    max_resources_total,
) = [int(x) for x in sys.argv[1:]]

def is_redacted(path: str) -> bool:
    low = path.lower()
    return "keesz" in low or "totp" in low

swift_files = []
scan_roots = ["szcast"]
if os.path.isdir("Packages"):
    for pkg in sorted(os.listdir("Packages")):
        src_dir = os.path.join("Packages", pkg, "Sources")
        if os.path.isdir(src_dir):
            scan_roots.append(src_dir)

for scan_root in scan_roots:
    for root, dirs, names in os.walk(scan_root):
        dirs[:] = [d for d in dirs if d != ".build" and not is_redacted(d)]
        for name in names:
            if not name.endswith(".swift") or name.endswith(".generated.swift"):
                continue
            rel = os.path.join(root, name)
            if is_redacted(rel):
                continue
            with open(rel, "r", encoding="utf-8", errors="replace") as fh:
                lines = sum(1 for _ in fh)
            swift_files.append((lines, rel))

swift_files.sort(reverse=True)
over_1500 = [(lc, p) for lc, p in swift_files if lc > 1500]
over_1000 = [(lc, p) for lc, p in swift_files if lc > 1000]
largest_lines, largest_path = swift_files[0] if swift_files else (0, "(none)")

failed = False
print(f"File sizes (non-generated, non-redacted): "
      f"{len(over_1500)} file(s) >1500 lines (budget {max_over_1500}), "
      f"{len(over_1000)} file(s) >1000 lines (info), "
      f"max {largest_lines} lines ({largest_path}, budget {max_single_lines})")
if len(over_1500) > max_over_1500:
    print(f"✗ Oversized-file count {len(over_1500)} exceeds budget {max_over_1500}:", file=sys.stderr)
    for lc, p in over_1500:
        print(f"  {lc:5d}  {p}", file=sys.stderr)
    failed = True
if largest_lines > max_single_lines:
    print(f"✗ Largest file {largest_path} ({largest_lines} lines) exceeds budget {max_single_lines}",
          file=sys.stderr)
    failed = True

budgets = [
    ("szcast/Resources/Localizable.xcstrings", max_localizable),
    ("szcast/Resources/InfoPlist.xcstrings", max_infoplist),
    ("szcast/Resources/RaycastRuntime.generated.js", max_runtime),
    ("szcast/Resources/llama-server", max_llama),
]
for rel, limit in budgets:
    if not os.path.exists(rel):
        continue
    size = os.path.getsize(rel)
    print(f"Resource budget: {rel} = {size:,} B (budget {limit:,} B)")
    if size > limit:
        print(f"✗ {rel} ({size:,} B) exceeds budget {limit:,} B", file=sys.stderr)
        failed = True

total_bytes = 0
for root, dirs, names in os.walk("szcast/Resources"):
    dirs[:] = [d for d in dirs if not is_redacted(d)]
    for name in names:
        if name == ".DS_Store" or is_redacted(name):
            continue
        total_bytes += os.path.getsize(os.path.join(root, name))

print(f"Resource total: szcast/Resources = {total_bytes:,} B ({total_bytes / (1024 * 1024):.2f} MiB, "
      f"budget {max_resources_total:,} B)")
if total_bytes > max_resources_total:
    print(f"✗ szcast/Resources total ({total_bytes:,} B) exceeds budget {max_resources_total:,} B",
          file=sys.stderr)
    failed = True

sys.exit(1 if failed else 0)
PY
then
    failed=1
fi

if [ "$failed" -ne 0 ]; then
    exit 1
fi

echo "✓ quality-budgets-ok"
