#!/bin/bash
# Capture Light/Dark WebP documentation screenshots for szcast docs-site.
# Defaults to an isolated fictional demo profile (~/.config/szcast-docs-demo)
# and launches a new instance with `open -n -g -F -a <app> --env SZCAST_CONFIG_DIR=<dir> -u <url>`.
#
# Isolation caveats (NOT yet fully isolated in szcast):
#   - SZCAST_CONFIG_DIR redirects AppPaths (settings.json, Application Support, Caches,
#     and default content folders), but UserDefaults.standard is NOT yet isolated:
#     AppSettings.swift and several stores still read/write the bundle's real plist domain.
#   - szcast has no single-instance lock yet; `open -n` spawns a second process sharing the
#     same bundle ID, so global hotkeys, Hyper Key HID remap, menu bar items, clipboard
#     monitors, and LaunchServices URL routing can collide with a running instance.
#   - macOS TCC permissions and Keychain scopes are keyed by bundle ID, not SZCAST_CONFIG_DIR.
#   - demo-fixtures.json is staged in the demo directory but is not yet auto-loaded by szcast.
#
# Usage:
#   ./Scripts/capture-docs-shots.sh --canary --dry-run
#   ./Scripts/capture-docs-shots.sh --canary --theme both
#   ./Scripts/capture-docs-shots.sh --shot clipboard --theme dark
#
# Options:
#   --canary              Capture the 5 canary shots:
#                         quickstart, dictation, clipboard, window-management, snippets
#   --shot <slug>         Capture a single shot slug (repeatable)
#   --theme <mode>        light | dark | both (default: both)
#   --output-dir <dir>    Destination directory (default: docs-site/public/images)
#   --demo-config <dir>   Isolated demo profile directory (default: ~/.config/szcast-docs-demo)
#   --app <path>          App bundle path to inspect/launch in live mode (default: /Applications/szcast.app)
#   --allow-running-app   Explicitly allow live capture while szcast is already running
#   --dry-run             Print the capture plan and tool checks without launching apps or writing files
#   -h, --help            Show this help message
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

OUTPUT_DIR="${REPO_ROOT}/docs-site/public/images"
DEMO_CONFIG="${HOME}/.config/szcast-docs-demo"
APP_PATH="/Applications/szcast.app"
THEME="both"
DRY_RUN=0
USE_CANARY=0
ALLOW_RUNNING_APP=0
MAX_WIDTH_PX=1600
WEBP_QUALITY=85
SELECTED_SHOTS=()

CANARY_SHOTS=(
  "quickstart"
  "dictation"
  "clipboard"
  "window-management"
  "snippets"
)

usage() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --canary)
      USE_CANARY=1
      shift
      ;;
    --shot)
      [[ $# -ge 2 ]] || die "--shot requires a slug"
      SELECTED_SHOTS+=("$2")
      shift 2
      ;;
    --theme)
      [[ $# -ge 2 ]] || die "--theme requires light, dark, or both"
      THEME="$2"
      shift 2
      ;;
    --output-dir)
      [[ $# -ge 2 ]] || die "--output-dir requires a path"
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --demo-config)
      [[ $# -ge 2 ]] || die "--demo-config requires a path"
      DEMO_CONFIG="$2"
      shift 2
      ;;
    --app)
      [[ $# -ge 2 ]] || die "--app requires a path"
      APP_PATH="$2"
      shift 2
      ;;
    --allow-running-app)
      ALLOW_RUNNING_APP=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1 (use --help for usage)"
      ;;
  esac
done

case "${THEME}" in
  light) THEMES=("light") ;;
  dark)  THEMES=("dark") ;;
  both)  THEMES=("light" "dark") ;;
  *)     die "invalid --theme '${THEME}' (expected light, dark, or both)" ;;
esac

# Resolve shot list.
if [[ "${USE_CANARY}" -eq 1 && "${#SELECTED_SHOTS[@]}" -eq 0 ]]; then
  SHOTS=("${CANARY_SHOTS[@]}")
elif [[ "${#SELECTED_SHOTS[@]}" -gt 0 ]]; then
  SHOTS=("${SELECTED_SHOTS[@]}")
else
  SHOTS=("${CANARY_SHOTS[@]}")
fi

# Safety invariant: never allow the real user config directory as DEMO_CONFIG.
REAL_CONFIG="${HOME}/.config/szcast"
resolve_path() {
  python3 -c 'import os,sys; print(os.path.realpath(os.path.expanduser(sys.argv[1])))' "$1"
}
DEMO_CONFIG_REAL="$(resolve_path "${DEMO_CONFIG}")"
REAL_CONFIG_REAL="$(resolve_path "${REAL_CONFIG}")"
if [[ "${DEMO_CONFIG_REAL}" == "${REAL_CONFIG_REAL}" || "${DEMO_CONFIG_REAL}" == "${REAL_CONFIG_REAL}/"* ]]; then
  die "refusing to use real szcast config directory (${REAL_CONFIG_REAL}) for docs screenshots"
fi

# Return shot metadata: "<deep_link>|<alt_text>|<demo_caption>"
shot_meta() {
  local slug="$1"
  case "${slug}" in
    quickstart)
      printf '%s\n' "szcast://search?fallbackText=notes|szcast launcher window showing everyday quick actions and fictional workspace results|Quick launcher search"
      ;;
    dictation)
      printf '%s\n' "szcast://settings/dictation|szcast Dictation settings with offline speech model choices and Fast rules-only cleanup|Offline dictation settings"
      ;;
    clipboard)
      printf '%s\n' "szcast://command/clipboard-history|szcast Clipboard History window displaying fictional sample notes, links, and copied text|Searchable clipboard history"
      ;;
    window-management)
      printf '%s\n' "szcast://settings/window-management|szcast Window Management settings showing keyboard layouts and snap options|Window Management layouts"
      ;;
    snippets)
      printf '%s\n' "szcast://command/snippets|szcast Snippets library displaying fictional reusable replies and short trigger codes|Reusable snippets library"
      ;;
    *)
      die "unknown shot slug '${slug}' (supported: ${CANARY_SHOTS[*]})"
      ;;
  esac
}

# Validate all requested slugs upfront.
for slug in "${SHOTS[@]}"; do
  shot_meta "${slug}" >/dev/null
done

# Check required host utilities.
REQUIRED_TOOLS=(screencapture cwebp sips python3 osascript)
MISSING_TOOLS=()
for tool in "${REQUIRED_TOOLS[@]}"; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    MISSING_TOOLS+=("${tool}")
  fi
done

list_app_pids() {
  local target_prefix="$1"
  ps -axo pid=,command= | awk -v prefix="${target_prefix}" '
    {
      pid = $1
      sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "")
      if (index($0, prefix) == 1) print pid
    }
  '
}

app_is_running() {
  local default_bin="/Applications/szcast.app/Contents/MacOS/"
  local selected_bin="${APP_PATH}/Contents/MacOS/"
  if [[ -n "$(list_app_pids "${default_bin}")" ]]; then
    return 0
  fi
  if [[ "${selected_bin}" != "${default_bin}" && -n "$(list_app_pids "${selected_bin}")" ]]; then
    return 0
  fi
  return 1
}

if [[ "${DRY_RUN}" -eq 1 ]]; then
  printf '=== szcast docs screenshot capture (DRY RUN) ===\n'
  printf 'Profile (isolated): %s\n' "${DEMO_CONFIG_REAL}"
  printf 'Real profile guard: %s (untouched)\n' "${REAL_CONFIG_REAL}"
  printf 'Output directory:   %s\n' "${OUTPUT_DIR}"
  printf 'Manifest path:      %s/assets-manifest.json\n' "${OUTPUT_DIR}"
  printf 'Themes:             %s\n' "${THEMES[*]}"
  printf 'Max width / quality:%dpx @2x, WebP q=%d\n' "${MAX_WIDTH_PX}" "${WEBP_QUALITY}"
  printf 'App path:           %s\n' "${APP_PATH}"
  printf 'Launch command:     open -n -g -F -a %q --env %q -u <deep_link>\n' \
    "${APP_PATH}" "SZCAST_CONFIG_DIR=${DEMO_CONFIG_REAL}"
  if app_is_running; then
    if [[ "${ALLOW_RUNNING_APP}" -eq 1 ]]; then
      printf 'Live app status:    RUNNING (--allow-running-app set; live mode spawns a separate PID)\n'
    else
      printf 'Live app status:    RUNNING (live capture will refuse unless --allow-running-app is passed)\n'
    fi
  else
    printf 'Live app status:    not running\n'
  fi
  if [[ "${#MISSING_TOOLS[@]}" -eq 0 ]]; then
    printf 'Required tools:     OK (%s)\n' "${REQUIRED_TOOLS[*]}"
  else
    printf 'Required tools:     MISSING (%s)\n' "${MISSING_TOOLS[*]}"
  fi
  printf '\nIsolation caveats:\n'
  printf '  - UserDefaults.standard is NOT yet isolated by SZCAST_CONFIG_DIR (AppSettings.swift and some stores).\n'
  printf '  - No single-instance lock exists in szcast; open -n shares bundle ID, TCC grants, and Keychain scopes.\n'
  printf '  - Global hotkeys, Hyper Key HID remap, clipboard watchers, and URL routing may collide if another copy runs.\n'
  printf '  - demo-fixtures.json is staged only and is not yet auto-loaded by szcast.\n'
  printf '\nPlanned captures (%d files):\n' "$(( ${#SHOTS[@]} * ${#THEMES[@]} ))"
  for slug in "${SHOTS[@]}"; do
    IFS='|' read -r deep_link alt_text caption <<< "$(shot_meta "${slug}")"
    for theme in "${THEMES[@]}"; do
      printf '  - %s/%s-%s.webp  [%s]  <- %s (%s)\n' \
        "${OUTPUT_DIR}" "${slug}" "${theme}" "${theme}" "${deep_link}" "${caption}"
    done
  done
  printf '\nDry run complete. No apps were launched, no macOS appearance changed, and no files were written.\n'
  exit 0
fi

# Live capture safety checks.
if [[ "${#MISSING_TOOLS[@]}" -gt 0 ]]; then
  die "missing required tool(s): ${MISSING_TOOLS[*]}"
fi

if app_is_running && [[ "${ALLOW_RUNNING_APP}" -ne 1 ]]; then
  die "szcast is currently running (/Applications/szcast.app or ${APP_PATH}). Quit it first or pass --allow-running-app to opt in."
fi

[[ -d "${APP_PATH}" ]] || die "app bundle not found at ${APP_PATH}"

printf 'warning: SZCAST_CONFIG_DIR redirects AppPaths only; UserDefaults.standard, TCC, Keychain scopes, and global hooks are not yet isolated.\n' >&2
if app_is_running; then
  printf 'warning: --allow-running-app is active; launching an additional copy via open -n may collide with the running instance.\n' >&2
fi

# Seed isolated fictional demo fixtures (never touching ~/.config/szcast).
mkdir -m 700 -p "${DEMO_CONFIG_REAL}"
chmod 700 "${DEMO_CONFIG_REAL}"
mkdir -p "${OUTPUT_DIR}"
cat > "${DEMO_CONFIG_REAL}/demo-fixtures.json" <<'JSON'
{
  "profile": "szcast-docs-demo",
  "fictional": true,
  "snippets": [
    { "keyword": ";addr", "title": "Office Address", "text": "42 Maple Street, Suite 3B, Portland, OR" },
    { "keyword": ";intro", "title": "Quick Intro", "text": "Hi Maya, thanks for reaching out — Tuesday afternoon works well." }
  ],
  "clipboard": [
    "Weekly team sync moved to 2:30 PM on Thursday.",
    "https://example.org/handbook/getting-started",
    "Order confirmation #DEMO-4821 — pickup ready tomorrow."
  ]
}
JSON

# Save and restore system appearance so live runs leave the Mac unchanged.
ORIGINAL_DARK="$(osascript -e 'tell application "System Events" to tell appearance preferences to get dark mode')"
restore_appearance() {
  osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to ${ORIGINAL_DARK}" >/dev/null 2>&1 || true
}
trap restore_appearance EXIT

set_appearance() {
  local mode="$1"
  if [[ "${mode}" == "dark" ]]; then
    osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true'
  else
    osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false'
  fi
  sleep 0.6
}

find_front_szcast_window_id() {
  local target_pid="$1"
  python3 - "${target_pid}" <<'PY'
import sys
try:
    import Quartz
except ImportError:
    sys.exit(2)

target_pid = int(sys.argv[1])
windows = Quartz.CGWindowListCopyWindowInfo(
    Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements,
    Quartz.kCGNullWindowID,
)
for w in windows:
    owner_pid = int(w.get("kCGWindowOwnerPID", -1))
    layer = int(w.get("kCGWindowLayer", 0))
    bounds = w.get("kCGWindowBounds", {})
    width = float(bounds.get("Width", 0))
    height = float(bounds.get("Height", 0))
    if owner_pid == target_pid and layer == 0 and width >= 200 and height >= 120:
        print(int(w["kCGWindowNumber"]))
        sys.exit(0)
sys.exit(1)
PY
}

wait_for_new_app_pid() {
  local target_prefix="$1"
  local before_pids="$2"
  local attempts=25
  local i pid
  for (( i = 0; i < attempts; i++ )); do
    while IFS= read -r pid; do
      [[ -n "${pid}" ]] || continue
      if ! printf '%s\n' "${before_pids}" | grep -Fxq "${pid}"; then
        printf '%s\n' "${pid}"
        return 0
      fi
    done < <(list_app_pids "${target_prefix}")
    sleep 0.2
  done
  return 1
}

stop_demo_pid() {
  local pid="${1:-}"
  [[ -n "${pid}" ]] || return 0
  if kill -0 "${pid}" 2>/dev/null; then
    kill -TERM "${pid}" 2>/dev/null || true
    local i
    for (( i = 0; i < 15; i++ )); do
      kill -0 "${pid}" 2>/dev/null || return 0
      sleep 0.1
    done
    kill -KILL "${pid}" 2>/dev/null || true
  fi
}

MANIFEST_TMP="$(mktemp)"
printf '[]\n' > "${MANIFEST_TMP}"

append_manifest() {
  local slug="$1" theme="$2" filename="$3" width="$4" height="$5" alt_text="$6" caption="$7"
  python3 - "$MANIFEST_TMP" "$slug" "$theme" "$filename" "$width" "$height" "$alt_text" "$caption" <<'PY'
import json, sys, datetime
path, slug, theme, filename, width, height, alt_text, caption = sys.argv[1:]
with open(path, "r", encoding="utf-8") as fh:
    entries = json.load(fh)
entries.append({
    "slug": slug,
    "theme": theme,
    "file": filename,
    "width": int(width),
    "height": int(height),
    "alt": alt_text,
    "caption": caption,
    "fictionalDemoProfile": True,
    "capturedAt": datetime.datetime.now(datetime.timezone.utc).isoformat(),
})
with open(path, "w", encoding="utf-8") as fh:
    json.dump(entries, fh, indent=2)
    fh.write("\n")
PY
}

WORK_TMP="$(mktemp -d)"
ACTIVE_DEMO_PID=""
cleanup() {
  stop_demo_pid "${ACTIVE_DEMO_PID}"
  ACTIVE_DEMO_PID=""
  rm -rf "${WORK_TMP}" "${MANIFEST_TMP}"
  restore_appearance
}
trap cleanup EXIT INT TERM

APP_EXEC_PREFIX="${APP_PATH}/Contents/MacOS/"

for theme in "${THEMES[@]}"; do
  set_appearance "${theme}"
  for slug in "${SHOTS[@]}"; do
    IFS='|' read -r deep_link alt_text caption <<< "$(shot_meta "${slug}")"
    printf '▸ Capturing %s (%s) via %s\n' "${slug}" "${theme}" "${deep_link}"
    BEFORE_PIDS="$(list_app_pids "${APP_EXEC_PREFIX}")"
    open -n -g -F -a "${APP_PATH}" --env "SZCAST_CONFIG_DIR=${DEMO_CONFIG_REAL}" -u "${deep_link}"

    if ! ACTIVE_DEMO_PID="$(wait_for_new_app_pid "${APP_EXEC_PREFIX}" "${BEFORE_PIDS}")"; then
      die "failed to detect newly launched isolated szcast PID for '${slug}'"
    fi
    sleep 1.2

    if ! WINDOW_ID="$(find_front_szcast_window_id "${ACTIVE_DEMO_PID}")"; then
      die "could not locate on-screen window for isolated PID ${ACTIVE_DEMO_PID} ('${slug}'; PyObjC Quartz required)"
    fi

    RAW_PNG="${WORK_TMP}/${slug}-${theme}.png"
    OUT_NAME="${slug}-${theme}.webp"
    OUT_PATH="${OUTPUT_DIR}/${OUT_NAME}"

    screencapture -l "${WINDOW_ID}" -x -o "${RAW_PNG}"

    RAW_WIDTH="$(sips -g pixelWidth "${RAW_PNG}" | awk '/pixelWidth/{print $2}')"
    if [[ "${RAW_WIDTH}" -gt "${MAX_WIDTH_PX}" ]]; then
      sips --resampleWidth "${MAX_WIDTH_PX}" "${RAW_PNG}" >/dev/null
    fi

    cwebp -quiet -q "${WEBP_QUALITY}" "${RAW_PNG}" -o "${OUT_PATH}"
    OUT_W="$(sips -g pixelWidth "${OUT_PATH}" 2>/dev/null | awk '/pixelWidth/{print $2}' || true)"
    OUT_H="$(sips -g pixelHeight "${OUT_PATH}" 2>/dev/null | awk '/pixelHeight/{print $2}' || true)"
    if [[ -z "${OUT_W}" || -z "${OUT_H}" ]]; then
      OUT_W="$(sips -g pixelWidth "${RAW_PNG}" | awk '/pixelWidth/{print $2}')"
      OUT_H="$(sips -g pixelHeight "${RAW_PNG}" | awk '/pixelHeight/{print $2}')"
    fi
    append_manifest "${slug}" "${theme}" "${OUT_NAME}" "${OUT_W}" "${OUT_H}" "${alt_text}" "${caption}"
    stop_demo_pid "${ACTIVE_DEMO_PID}"
    ACTIVE_DEMO_PID=""
  done
done

MANIFEST_PATH="${OUTPUT_DIR}/assets-manifest.json"
cp "${MANIFEST_TMP}" "${MANIFEST_PATH}"
printf '✓ Wrote %s\n' "${MANIFEST_PATH}"
