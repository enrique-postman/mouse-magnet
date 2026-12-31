#!/bin/bash
# Stops and removes the LaunchAgent, binary and settings app. Leaves the config and log.
set -euo pipefail

LABEL="com.local.gesturebtn"
DOMAIN="gui/$(id -u)"
BIN="$HOME/.local/bin/gesturebtn"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
APP="$HOME/Applications/Mouse Magnet.app"

if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
  echo "==> Stopping $LABEL (it restores the gesture button on SIGTERM)"
  launchctl bootout "$DOMAIN/$LABEL" || true
  for _ in {1..50}; do
    launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1 || break
    sleep 0.1
  done
fi

if [[ -x "$BIN" ]]; then
  echo "==> Restoring the gesture button"
  "$BIN" restore || true
fi

rm -f "$PLIST" "$BIN"
rm -rf "$APP"
echo "Removed $BIN, $PLIST and $APP."
echo "Kept ~/.config/gesturebtn and ~/Library/Logs/gesturebtn.log; delete them by hand if you want."
