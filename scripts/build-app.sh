#!/bin/bash
# Builds the settings app and wraps it as ".build/Mouse Magnet.app".
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/.build/Mouse Magnet.app"

"$ROOT/scripts/swift.sh" build -c release --product gesturebtn-ui

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$ROOT/support/Info.plist" "$APP/Contents/Info.plist"
install -m 755 "$ROOT/.build/release/gesturebtn-ui" "$APP/Contents/MacOS/gesturebtn-ui"
codesign --force --sign - "$APP"
echo "Built $APP"
