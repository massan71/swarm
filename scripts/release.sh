#!/usr/bin/env bash
# Build, verify and publish a Swarm release on GitHub, then update the Homebrew cask.
#
#   scripts/release.sh <version> <notes.md> [--yes | --dry-run]
#
#   <version>   e.g. 0.2.0 (the tag will be v<version>)
#   <notes.md>  release notes ("What's new"); install steps and the zip's
#               SHA-256 are appended automatically
#   --yes       publish without asking for confirmation
#   --dry-run   build and verify, show the cask change, publish nothing
#
# The cask is Casks/swarm.rb in massan71/homebrew-tap, found at $HOMEBREW_TAP_DIR,
# next to this repository (../homebrew-tap), or where Homebrew keeps the tap
# (brew --repository massan71/tap). It is updated, committed and pushed after the
# GitHub release is published.
#
# Steps: checks the repository, builds the app (build number = number of commits),
# zips it without Finder/iCloud attributes, verifies the unzipped app, then (after
# confirmation) tags, pushes and creates the GitHub release. Nothing is pushed if
# any check fails.
#
# Optional: RELEASE_COMMIT_TRAILER is appended to the Homebrew cask commit message.

set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }

VERSION="${1:-}"
NOTES="${2:-}"
MODE="${3:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "usage: scripts/release.sh <version> <notes.md> [--yes | --dry-run]"
[[ -f "$NOTES" ]] || die "notes file not found: $NOTES"
[[ -z "$MODE" || "$MODE" == "--yes" || "$MODE" == "--dry-run" ]] || die "unknown option: $MODE"
NOTES="$(cd "$(dirname "$NOTES")" && pwd)/$(basename "$NOTES")"
TAG="v$VERSION"
DRY=false; [[ "$MODE" == "--dry-run" ]] && DRY=true

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# --- Locate the Homebrew tap -------------------------------------------------
TAP_DIR=""
for d in "${HOMEBREW_TAP_DIR:-}" "$ROOT/../homebrew-tap" "$(brew --repository massan71/tap 2>/dev/null || true)"; do
  if [[ -n "$d" && -f "$d/Casks/swarm.rb" ]]; then TAP_DIR="$(cd "$d" && pwd)"; break; fi
done
CASK="${TAP_DIR:+$TAP_DIR/Casks/swarm.rb}"

# --- Repository checks -------------------------------------------------------
command -v gh >/dev/null || die "GitHub CLI (gh) is not installed"
gh auth status >/dev/null 2>&1 || die "gh is not logged in (run: gh auth login)"
if ! $DRY; then
  [[ "$(git branch --show-current)" == "main" ]] || die "not on main"
  [[ -z "$(git status --porcelain)" ]] || die "working tree has uncommitted changes"
  git fetch -q origin
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || die "main is not in sync with origin/main"
fi
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "tag $TAG already exists"
git ls-remote --exit-code --tags origin "refs/tags/$TAG" >/dev/null 2>&1 && die "tag $TAG already exists on GitHub"
if ! $DRY; then
  git config user.email >/dev/null || die "no git user.email set for this repository (tags would use your hostname)"
  [[ -z "$CASK" ]] || git -C "$TAP_DIR" config user.email >/dev/null || die "no git user.email set in the tap $TAP_DIR"
fi
if [[ -n "$CASK" && -n "$(git -C "$TAP_DIR" status --porcelain)" ]]; then
  die "Homebrew tap $TAP_DIR has uncommitted changes"
fi

# --- Build -------------------------------------------------------------------
BUILD="$(git rev-list --count HEAD)"
OUT="$ROOT/build/release"
rm -rf "$OUT"
mkdir -p "$OUT/stage"
echo "Building Swarm $VERSION (build $BUILD)…"
VERSION="$VERSION" BUILD="$BUILD" ./scripts/bundle.sh >/dev/null 2>"$OUT/bundle.log" || { cat "$OUT/bundle.log" >&2; die "build failed"; }

# Finder/iCloud extended attributes break the signature check, so copy without them
ditto --norsrc --noextattr --noacl "$ROOT/build/Swarm.app" "$OUT/stage/Swarm.app"
ZIP="$OUT/Swarm-$VERSION.zip"
ditto -c -k --norsrc --noextattr --keepParent "$OUT/stage/Swarm.app" "$ZIP"

# --- Verify the unzipped app -------------------------------------------------
CHECK="$(mktemp -d)"
ditto -x -k "$ZIP" "$CHECK"
APP="$CHECK/Swarm.app"
codesign --verify --deep --strict "$APP" || die "signature check failed"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/Swarm")"
[[ "$ARCHS" == *arm64* ]] || die "no arm64 slice: $ARCHS"
[[ -x "$APP/Contents/MacOS/tor" ]] || die "Tor is not bundled (brew install tor)"
if otool -L "$APP/Contents/MacOS/Swarm" "$APP/Contents/MacOS/tor" "$APP"/Contents/Frameworks/*.dylib | grep -q /opt/homebrew; then
  die "the app still links libraries from /opt/homebrew"
fi
APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[[ "$APP_VERSION" == "$VERSION" ]] || die "app reports version $APP_VERSION"
rm -rf "$CHECK"
SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
echo "Verified: signature, $ARCHS, bundled Tor and libraries, version $APP_VERSION"
echo "$ZIP ($(du -h "$ZIP" | cut -f1)) SHA-256 $SHA"

# --- Release notes -----------------------------------------------------------
FULL_NOTES="$OUT/notes.md"
{
  cat "$NOTES"
  cat <<NOTES_EOF

## Install

With Homebrew: \`brew install --cask massan71/tap/swarm\` (or \`brew upgrade --cask swarm\`).

Or by hand: download \`Swarm-$VERSION.zip\`, unzip it, move \`Swarm.app\` to \`/Applications\` (replace the old version), then run \`xattr -dr com.apple.quarantine /Applications/Swarm.app\`. This build is ad-hoc signed and not notarized.

Requires macOS 14 or later on Apple Silicon.

SHA-256 of \`Swarm-$VERSION.zip\`:
\`$SHA\`
NOTES_EOF
} > "$FULL_NOTES"

# --- Cask update (applied to a copy first, so a bad edit is caught before publishing)
update_cask() {  # file
  sed -i '' -E "s/^  version \"[^\"]*\"/  version \"$VERSION\"/; s/^  sha256 \"[^\"]*\"/  sha256 \"$SHA\"/" "$1"
  grep -q "^  version \"$VERSION\"" "$1" && grep -q "^  sha256 \"$SHA\"" "$1" && ruby -c "$1" >/dev/null
}
if [[ -n "$CASK" ]]; then
  PREVIEW="$OUT/swarm.rb"
  cp "$CASK" "$PREVIEW"
  update_cask "$PREVIEW" || die "could not update the version and sha256 in $CASK"
else
  echo "warning: Homebrew tap not found; the cask will not be updated" >&2
fi

if $DRY; then
  echo
  echo "Dry run: nothing tagged, published or pushed."
  echo "Release notes: $FULL_NOTES"
  [[ -n "$CASK" ]] && { echo "Cask change ($CASK):"; diff -u "$CASK" "$PREVIEW" || true; }
  exit 0
fi

# --- Publish -----------------------------------------------------------------
if [[ "$MODE" != "--yes" ]]; then
  read -r -p "Tag and publish $TAG on GitHub${CASK:+ and update the Homebrew cask}? [y/N] " answer
  [[ "$answer" == "y" || "$answer" == "Y" ]] || { echo "Not published."; exit 1; }
fi

git tag -a "$TAG" -m "Swarm $VERSION"
git push -q origin "$TAG"
gh release create "$TAG" "$ZIP" --title "Swarm $VERSION" --notes-file "$FULL_NOTES" --verify-tag

# Confirm GitHub has the same file
REMOTE_SHA="$(gh release view "$TAG" --json assets --jq '.assets[] | select(.name == "Swarm-'"$VERSION"'.zip") | .digest' | sed 's/^sha256://')"
[[ "$REMOTE_SHA" == "$SHA" ]] || die "uploaded file checksum differs: $REMOTE_SHA"
echo "Published $TAG: $(gh release view "$TAG" --json url --jq .url)"

# --- Homebrew cask -----------------------------------------------------------
if [[ -n "$CASK" ]]; then
  git -C "$TAP_DIR" pull -q --ff-only
  update_cask "$CASK" || { git -C "$TAP_DIR" checkout -q -- Casks/swarm.rb; die "could not update $CASK; update it by hand (version $VERSION, sha256 $SHA)"; }
  CASK_MESSAGE="Update Swarm to $VERSION"
  [[ -n "${RELEASE_COMMIT_TRAILER:-}" ]] && CASK_MESSAGE="$CASK_MESSAGE"$'\n\n'"$RELEASE_COMMIT_TRAILER"
  git -C "$TAP_DIR" commit -q -m "$CASK_MESSAGE" -- Casks/swarm.rb
  git -C "$TAP_DIR" push -q
  echo "Updated Homebrew cask: brew upgrade --cask swarm"
else
  echo "Homebrew tap not found; cask not updated (version $VERSION, sha256 $SHA)"
fi
