#!/usr/bin/env bash
# Builds build/Swarm-<version>.zip for a GitHub release and prints its SHA-256
# (for the Homebrew cask). The version comes from Resources/Info.plist.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
./scripts/bundle.sh
ZIP="$ROOT/build/Swarm-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$ROOT/build/Swarm.app" "$ZIP"
echo "version: $VERSION"
echo "zip:     $ZIP"
echo "sha256:  $(shasum -a 256 "$ZIP" | awk '{print $1}')"
