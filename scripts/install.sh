#!/bin/bash
# Builds gesturebtn, installs it to ~/.local/bin, installs the example config if
# there is none, and loads a LaunchAgent so it runs at login. Also installs the
# settings app to ~/Applications.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="com.local.gesturebtn"
DOMAIN="gui/$(id -u)"
BIN="$HOME/.local/bin/gesturebtn"
CONFIG="$HOME/.config/gesturebtn/config.json"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/gesturebtn.log"
APP="$HOME/Applications/Mouse Magnet.app"

echo "==> Building (release)"
"$ROOT/scripts/swift.sh" build -c release --product gesturebtn
"$ROOT/scripts/build-app.sh"

if launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1; then
  echo "==> Stopping the running copy"
  launchctl bootout "$DOMAIN/$LABEL" || true
  for _ in {1..50}; do
    launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1 || break
    sleep 0.1
  done
fi

echo "==> Installing $BIN"
mkdir -p "$(dirname "$BIN")" "$(dirname "$CONFIG")" "$(dirname "$PLIST")" "$(dirname "$LOG")"
# Replace a symlink into the build folder with a real copy, so rebuilding
# doesn't change the program the LaunchAgent runs (or its code signature).
if [[ -L "$BIN" ]]; then
  echo "    replacing symlink $BIN -> $(readlink "$BIN")"
  rm -f "$BIN"
fi
install -m 755 "$ROOT/.build/release/gesturebtn" "$BIN"
# A stable identifier helps macOS keep permission grants across rebuilds.
codesign --force --sign - --identifier "$LABEL" "$BIN"

if [[ -f "$CONFIG" ]]; then
  echo "==> Keeping existing config $CONFIG"
else
  echo "==> Installing example config to $CONFIG"
  cp "$ROOT/support/config.example.json" "$CONFIG"
fi
"$BIN" check-config --config "$CONFIG"

echo "==> Installing $APP"
mkdir -p "$(dirname "$APP")"
rm -rf "$APP"
cp -R "$ROOT/.build/Mouse Magnet.app" "$APP"

echo "==> Loading LaunchAgent $PLIST"
sed "s|__HOME__|$HOME|g" "$ROOT/support/$LABEL.plist" > "$PLIST"
plutil -lint "$PLIST" >/dev/null
launchctl bootstrap "$DOMAIN" "$PLIST"

cat <<EOF

Installed. gesturebtn now runs at login.
  Log:     $LOG   (tail -f "$LOG")
  Config:  $CONFIG   (edit, then: launchctl kill HUP $DOMAIN/$LABEL)
  App:     $APP   (edits the config for you)
  Status:  launchctl print $DOMAIN/$LABEL | head -20
  Remove:  $ROOT/scripts/uninstall.sh

If keystroke actions do nothing, add $BIN under System Settings →
Privacy & Security → Accessibility.
EOF
