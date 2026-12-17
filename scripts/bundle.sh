#!/usr/bin/env bash
# Builds Swarm.app (release) into ./build.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Swarm"
APP="$ROOT/build/Swarm.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Swarm"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
[ -f "$ROOT/Resources/AppIcon.icns" ] && cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"

# Optional: ship the engine inside the app (Contents/Resources/engine/qbittorrent-nox).
if [ "${EMBED_ENGINE:-0}" = "1" ]; then
  ENGINE="$HOME/Library/Application Support/Swarm/bin/qbittorrent-nox"
  mkdir -p "$APP/Contents/Resources/engine"
  cp "$ENGINE" "$APP/Contents/Resources/engine/"
fi

codesign --force --deep --sign - "$APP"
echo "Built $APP"
