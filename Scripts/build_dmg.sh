#!/usr/bin/env bash
# Packs build/PeekTran.app (from Scripts/build_app.sh) into
# build/PeekTran-<version>.dmg and prints its sha256.
#
# The DMG holds the app, an /Applications symlink (drag-to-install) and the
# license files (LICENSE, NOTICE, LICENSES/, llama.cpp's MIT notice) next to
# it. It is self-signed content, not notarized: see Docs/INSTALL.md.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_NAME="PeekTran"
APP_BUNDLE="$ROOT_DIR/build/$APP_NAME.app"
STAGING_DIR="$ROOT_DIR/build/dmg-staging"

if [ ! -d "$APP_BUNDLE" ]; then
  echo "error: $APP_BUNDLE not found; run Scripts/build_app.sh first" >&2
  exit 1
fi
if [ ! -f "$APP_BUNDLE/Contents/Resources/Licenses/llama.cpp-LICENSE-MIT.txt" ]; then
  echo "error: $APP_BUNDLE has no bundled licenses; rebuild it with Scripts/build_app.sh" >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_BUNDLE/Contents/Info.plist")"
DMG_PATH="$ROOT_DIR/build/$APP_NAME-$VERSION.dmg"

echo "==> staging DMG contents"
rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR"
# ditto keeps the signature, symlinks and extended attributes intact.
ditto "$APP_BUNDLE" "$STAGING_DIR/$APP_NAME.app"
ln -s /Applications "$STAGING_DIR/Applications"
mkdir -p "$STAGING_DIR/Licenses"
cp "$APP_BUNDLE"/Contents/Resources/Licenses/* "$STAGING_DIR/Licenses/"

echo "==> creating $DMG_PATH"
rm -f "$DMG_PATH"
hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$STAGING_DIR" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$STAGING_DIR"

SHA="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
echo "$SHA  $(basename "$DMG_PATH")" > "$DMG_PATH.sha256"
echo "==> done: $DMG_PATH"
echo "    sha256: $SHA"
echo "    (self-signed, not notarized: see Docs/INSTALL.md)"
