#!/usr/bin/env bash
# Builds build/PeekTran.app from the SwiftPM executable: release build,
# hand-assembled bundle (Info.plist, icon, .lproj folders), then signing.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_NAME="PeekTran"
APP_BUNDLE="$ROOT_DIR/build/$APP_NAME.app"

echo "==> swift build --configuration release"
swift build --package-path "$ROOT_DIR" --configuration release
BIN_DIR="$(swift build --package-path "$ROOT_DIR" --configuration release --show-bin-path)"

echo "==> packaging $APP_BUNDLE"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$SCRIPT_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [ -f "$ROOT_DIR/Resources/AppIcon.icns" ]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
else
  echo "warning: Resources/AppIcon.icns not found; the app will have the default icon" >&2
fi

# UI localization: English source strings are the keys (Text("Settings") etc.),
# so en.lproj/Localizable.strings may stay empty; zh-Hans carries the
# translations. The .app is hand-assembled (not an SPM resource bundle), so
# the lproj folders are copied straight into Contents/Resources and resolved
# through Bundle.main.
for lproj in "$ROOT_DIR"/Resources/*.lproj; do
  [ -d "$lproj" ] || continue
  cp -R "$lproj" "$APP_BUNDLE/Contents/Resources/"
done

# Ad-hoc signing ("-") makes the app identity the binary's cdhash, which
# changes every build, so macOS (TCC) resets the screen recording /
# accessibility / input monitoring grants on every update. A fixed
# code-signing certificate keeps the identity stable. Selection order:
#   1. SIGN_IDENTITY, if set ("-" forces ad-hoc; a missing cert is an error)
#   2. the default certificate below, if it exists in the keychain
#   3. ad-hoc, e.g. for contributors and CI without the certificate
# Shared with OmniVoice on purpose (owner decision): one self-signed identity
# for both apps. TCC keys grants on bundle id + certificate, so PeekTran's
# grants (org.hdcola.peektran) stay separate from OmniVoice's.
DEFAULT_SIGN_IDENTITY="OmniVoice Dev Signing"
has_identity() {
  security find-identity -p codesigning | grep -qF "\"$1\""
}
if [ -n "${SIGN_IDENTITY:-}" ]; then
  if [ "$SIGN_IDENTITY" != "-" ] && ! has_identity "$SIGN_IDENTITY"; then
    echo "error: code-signing identity \"$SIGN_IDENTITY\" not found in keychain" >&2
    exit 1
  fi
elif has_identity "$DEFAULT_SIGN_IDENTITY"; then
  SIGN_IDENTITY="$DEFAULT_SIGN_IDENTITY"
else
  SIGN_IDENTITY="-"
fi
if [ "$SIGN_IDENTITY" = "-" ]; then
  echo "==> WARNING: ad-hoc codesigning; screen recording / accessibility / input monitoring grants reset on every rebuild (see Docs/SIGNING.md)" >&2
else
  echo "==> codesigning with \"$SIGN_IDENTITY\""
fi
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

codesign -dv "$APP_BUNDLE" 2>&1 | grep -E "^(Identifier|Authority|Signature|TeamIdentifier)" | sed 's/^/    /' || true

echo "==> done: $APP_BUNDLE"
echo "Run with: open \"$APP_BUNDLE\""
