#!/bin/bash
set -euo pipefail

APP_PATH="${1:-/Applications/szcast.app}"
TARGET_DIR="${SZCAST_CLI_INSTALL_DIR:-$HOME/.local/bin}"
LINK_PATH="$TARGET_DIR/szcast-cli"
SOURCE_BIN="$APP_PATH/Contents/Helpers/szcast-cli"

if [ ! -x "$SOURCE_BIN" ]; then
    echo "error: szcast-cli binary not found or not executable at: $SOURCE_BIN" >&2
    echo "fix: pass your built app path, e.g. Scripts/install-cli.sh \"/path/to/szcast.app\"" >&2
    exit 1
fi

mkdir -p "$TARGET_DIR"

if [ -e "$LINK_PATH" ] && [ ! -L "$LINK_PATH" ]; then
    echo "error: refusing to overwrite regular file at $LINK_PATH" >&2
    echo "fix: move or remove $LINK_PATH manually, then re-run install-cli.sh" >&2
    exit 1
fi

ln -sfn "$SOURCE_BIN" "$LINK_PATH"
echo "installed: $LINK_PATH -> $SOURCE_BIN"

case ":$PATH:" in
    *":$TARGET_DIR:"*) ;;
    *) echo "note: add '$TARGET_DIR' to your PATH to invoke szcast-cli directly" >&2 ;;
esac
