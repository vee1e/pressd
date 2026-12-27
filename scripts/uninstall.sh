#!/bin/sh
# Stops pressd and removes its LaunchAgent. Leaves the app bundle, config and
# logs in place; delete manually if you want a full wipe.
set -eu
UID_NUM=$(id -u)

launchctl bootout "gui/$UID_NUM/com.local.pressd" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/com.local.pressd.plist"

echo "pressd LaunchAgent removed."
echo "App bundle: $HOME/Applications/pressd.app (still present)"
echo "Config:     $HOME/.config/pressd/config.json (still present)"
echo "Log:        $HOME/Library/Logs/pressd.log (still present)"
