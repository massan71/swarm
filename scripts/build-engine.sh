#!/usr/bin/env bash
# Builds qBittorrent's headless engine (qbittorrent-nox) from the upstream source
# and installs it where Swarm looks for it:
#   ~/Library/Application Support/Swarm/bin/qbittorrent-nox
#
# Requires Homebrew. Installs build dependencies: cmake ninja qtbase qttools
# libtorrent-rasterbar boost openssl@3.
set -euo pipefail

QBT_TAG="${QBT_TAG:-release-5.3.1}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/engine-src/qBittorrent"
BUILD="$ROOT/engine-src/build"
DEST="${DEST:-$HOME/Library/Application Support/Swarm/bin}"

command -v brew >/dev/null || { echo "Homebrew is required: https://brew.sh" >&2; exit 1; }

echo "==> Installing build dependencies with Homebrew"
brew install cmake ninja qtbase qttools libtorrent-rasterbar boost openssl@3

echo "==> Fetching qBittorrent $QBT_TAG"
if [ -d "$SRC/.git" ]; then
  git -C "$SRC" fetch --depth 1 origin "refs/tags/$QBT_TAG:refs/tags/$QBT_TAG"
  git -C "$SRC" checkout -q "$QBT_TAG"
else
  mkdir -p "$(dirname "$SRC")"
  git clone --depth 1 --branch "$QBT_TAG" https://github.com/qbittorrent/qBittorrent.git "$SRC"
fi

echo "==> Configuring (headless: GUI=OFF)"
BREW="$(brew --prefix)"
cmake -S "$SRC" -B "$BUILD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DGUI=OFF -DWEBUI=ON -DPLUGINS=OFF -DSTACKTRACE=OFF \
  -DCMAKE_PREFIX_PATH="$BREW/opt/qtbase;$BREW/opt/qttools;$BREW/opt/libtorrent-rasterbar;$BREW/opt/boost;$BREW/opt/openssl@3" \
  -DOPENSSL_ROOT_DIR="$BREW/opt/openssl@3"

echo "==> Building"
cmake --build "$BUILD"

BIN="$(find "$BUILD" -name qbittorrent-nox -type f -perm -u+x | head -1)"
[ -n "$BIN" ] || { echo "Build finished but qbittorrent-nox was not found" >&2; exit 1; }

mkdir -p "$DEST"
cp "$BIN" "$DEST/qbittorrent-nox"
echo "==> Installed: $DEST/qbittorrent-nox"
"$DEST/qbittorrent-nox" --version
