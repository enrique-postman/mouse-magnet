#!/bin/bash
# Runs `swift <args>` for this package, working around two Command Line Tools
# (no Xcode) problems:
#
# 1. Leftover `*.private.swiftinterface` files from an older CLT install shadow
#    the current PackageDescription module, so every Package.swift fails with
#    "Undefined symbols … Package.__allocating_init" or "extra argument". We
#    point SwiftPM at a cleaned copy of the manifest API instead.
# 2. `swift test` can't find the Testing framework that CLT ships, so we add its
#    search and runtime paths.
#
# With Xcode selected (xcode-select -p), this just runs `swift`.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
args=("$@")

if [[ "$DEV_DIR" == *CommandLineTools* ]]; then
  PM="$DEV_DIR/usr/lib/swift/pm"
  if compgen -G "$PM/ManifestAPI/PackageDescription.swiftmodule/*.private.swiftinterface" >/dev/null; then
    LIBS="$ROOT/.build/swiftpm-libs"
    STAMP="$(stat -f '%m %z' "$PM/ManifestAPI/libPackageDescription.dylib")"
    if [[ ! -f "$LIBS/.stamp" || "$(cat "$LIBS/.stamp")" != "$STAMP" ]]; then
      rm -rf "$LIBS"
      mkdir -p "$LIBS"
      cp -R "$PM/ManifestAPI" "$PM/PluginAPI" "$LIBS/"
      find "$LIBS" -name '*.private.swiftinterface' -delete
      echo "$STAMP" > "$LIBS/.stamp"
    fi
    export SWIFTPM_CUSTOM_LIBS_DIR="$LIBS"
  fi

  if [[ "${1:-}" == "test" ]]; then
    FW="$DEV_DIR/Library/Developer/Frameworks"
    LIB="$DEV_DIR/Library/Developer/usr/lib"
    args+=(
      -Xswiftc "-F$FW"
      -Xlinker "-F$FW"
      -Xlinker -rpath -Xlinker "$FW"
      -Xlinker -rpath -Xlinker "$LIB"
    )
  fi
fi

cd "$ROOT"
exec swift "${args[@]}"
