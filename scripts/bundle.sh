#!/usr/bin/env bash
# Builds a self-contained Swarm.app (release) into ./build.
# libtorrent and its non-system dylibs (OpenSSL) are copied into
# Contents/Frameworks and re-pointed via @rpath, so the app runs without Homebrew.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Swarm"
APP="$ROOT/build/Swarm.app"
FW="$APP/Contents/Frameworks"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$FW"
cp "$BIN" "$APP/Contents/MacOS/Swarm"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
[ -f "$ROOT/Resources/AppIcon.icns" ] && cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"

# Non-system dylibs a Mach-O file links against.
deps() { otool -L "$1" | tail -n +2 | awk '{print $1}' | grep -vE '^(/usr/lib|/System|@)' || true; }

# Copy every dependency (recursively) into Frameworks and rewrite load commands.
bundle_deps() {
  local target="$1" dep name
  for dep in $(deps "$target"); do
    name="$(basename "$dep")"
    if [ ! -f "$FW/$name" ]; then
      cp -L "$dep" "$FW/$name"
      chmod u+w "$FW/$name"
      install_name_tool -id "@rpath/$name" "$FW/$name"
      bundle_deps "$FW/$name"
    fi
    install_name_tool -change "$dep" "@rpath/$name" "$target"
  done
}

bundle_deps "$APP/Contents/MacOS/Swarm"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/Swarm" 2>/dev/null || true

# Tor client for private search (optional: brew install tor).
TOR_BIN="${TOR_BIN:-$(command -v tor || true)}"
if [ -n "$TOR_BIN" ]; then
  cp -L "$TOR_BIN" "$APP/Contents/MacOS/tor"
  chmod u+w "$APP/Contents/MacOS/tor"
  bundle_deps "$APP/Contents/MacOS/tor"
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/tor" 2>/dev/null || true
else
  echo "warning: tor not found; Search via Tor will be unavailable in this build" >&2
fi
for lib in "$FW"/*.dylib; do
  install_name_tool -add_rpath "@loader_path" "$lib" 2>/dev/null || true
done

codesign --force --sign - "$FW"/*.dylib
[ -f "$APP/Contents/MacOS/tor" ] && codesign --force --sign - "$APP/Contents/MacOS/tor"
codesign --force --sign - "$APP"

echo "Bundled: $(ls "$FW" | tr '\n' ' ')"
echo "Built $APP"
