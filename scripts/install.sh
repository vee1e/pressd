#!/usr/bin/env bash
# Installs pressd on macOS:
#   - installs ~/Applications/pressd.app (from local build or GitHub Releases)
#   - seeds ~/.config/pressd/config.json if missing
#   - writes ~/Library/LaunchAgents/com.local.pressd.plist (RunAtLoad, KeepAlive)
#   - starts the agent via launchctl
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: pressd requires macOS." >&2
    exit 1
fi

RELEASE_ZIP_URL="https://github.com/vee1e/pressd/releases/latest/download/pressd-macos-universal.zip"
HOME_APP_DIR="$HOME/Applications"
INSTALLED_APP="$HOME_APP_DIR/pressd.app"
LOG_DIR="$HOME/Library/Logs"
CONFIG_DIR="$HOME/.config/pressd"
PLIST="$HOME/Library/LaunchAgents/com.local.pressd.plist"
UID_NUM="$(id -u)"

SCRIPT_PATH="${BASH_SOURCE[0]:-}"
SCRIPT_DIR=""
REPO_ROOT=""
if [[ -n "$SCRIPT_PATH" && -f "$SCRIPT_PATH" ]]; then
    SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
    REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
fi

SOURCE_APP="${1:-}"
TMP_DIR=""
cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}
trap cleanup EXIT

if [[ -z "$SOURCE_APP" ]]; then
    if [[ -n "$SCRIPT_DIR" && -d "$SCRIPT_DIR/pressd.app" ]]; then
        SOURCE_APP="$SCRIPT_DIR/pressd.app"
    elif [[ -n "$REPO_ROOT" && -d "$REPO_ROOT/build/pressd.app" ]]; then
        SOURCE_APP="$REPO_ROOT/build/pressd.app"
    fi
fi

mkdir -p "$HOME_APP_DIR" "$LOG_DIR" "$CONFIG_DIR" "$HOME/Library/LaunchAgents"

if [[ -z "$SOURCE_APP" ]]; then
    echo "==> Downloading pressd from GitHub Releases..."
    TMP_DIR="$(mktemp -d)"
    curl -fL --progress-bar "$RELEASE_ZIP_URL" -o "$TMP_DIR/pressd.zip"
    ditto -x -k "$TMP_DIR/pressd.zip" "$TMP_DIR"
    SOURCE_APP="$TMP_DIR/pressd.app"
fi

SRC_REAL="$(cd "$SOURCE_APP" && pwd)"
DST_REAL=""
if [[ -d "$INSTALLED_APP" ]]; then
    DST_REAL="$(cd "$INSTALLED_APP" && pwd)"
fi

if [[ "$SRC_REAL" != "$DST_REAL" ]]; then
    echo "==> Installing pressd.app to $INSTALLED_APP"
    rm -rf "$INSTALLED_APP"
    ditto "$SOURCE_APP" "$INSTALLED_APP"
    xattr -dr com.apple.quarantine "$INSTALLED_APP" 2>/dev/null || true
    # Preserve a custom signing certificate if present; otherwise ad-hoc sign cleanly.
    if ! codesign -dv "$INSTALLED_APP" 2>&1 | grep -q "^Authority="; then
        codesign --force --deep --sign - --identifier com.local.pressd "$INSTALLED_APP" >/dev/null 2>&1 || true
    fi
else
    echo "==> Using existing app at $INSTALLED_APP"
fi

echo "==> Seeding config if missing"
if [[ ! -f "$CONFIG_DIR/config.json" ]]; then
    if [[ -f "$INSTALLED_APP/Contents/Resources/config.example.json" ]]; then
        cp "$INSTALLED_APP/Contents/Resources/config.example.json" "$CONFIG_DIR/config.json"
        echo "    wrote $CONFIG_DIR/config.json"
    elif [[ -n "$REPO_ROOT" && -f "$REPO_ROOT/Resources/config.example.json" ]]; then
        cp "$REPO_ROOT/Resources/config.example.json" "$CONFIG_DIR/config.json"
        echo "    wrote $CONFIG_DIR/config.json"
    else
        echo "    pressd will create default config on first launch"
    fi
else
    echo "    keeping existing $CONFIG_DIR/config.json"
fi

echo "==> Writing LaunchAgent $PLIST"
cat > "$PLIST" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>com.local.pressd</string>
	<key>ProgramArguments</key>
	<array>
		<string>$INSTALLED_APP/Contents/MacOS/pressd</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>StandardOutPath</key>
	<string>$LOG_DIR/pressd.log</string>
	<key>StandardErrorPath</key>
	<string>$LOG_DIR/pressd.log</string>
	<key>ProcessType</key>
	<string>Interactive</string>
</dict>
</plist>
PLIST_EOF

echo "==> Starting LaunchAgent (gui/$UID_NUM)"
launchctl bootout "gui/$UID_NUM/com.local.pressd" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST"
launchctl enable "gui/$UID_NUM/com.local.pressd"
launchctl kickstart -k "gui/$UID_NUM/com.local.pressd" 2>/dev/null || true

echo ""
echo "pressd is installed and running."
echo "Enable pressd in System Settings -> Privacy & Security -> Accessibility."
echo "Config: $CONFIG_DIR/config.json"
echo "Logs:   $LOG_DIR/pressd.log"

if [[ -z "${SSH_CONNECTION:-}" ]]; then
    open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" 2>/dev/null || true
fi
