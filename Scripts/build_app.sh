#!/usr/bin/env bash
# Builds build/PeekTran.app from the SwiftPM executable: release build,
# hand-assembled bundle (Info.plist, icon, .lproj folders), then signing.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_NAME="PeekTran"
APP_BUNDLE="$ROOT_DIR/build/$APP_NAME.app"

# The local-model backend links llama.cpp, which is not committed; build it first.
LLAMA_BIN="$ROOT_DIR/third_party/llama.cpp/build/bin"
if [ ! -f "$LLAMA_BIN/libllama.dylib" ]; then
  echo "==> llama.cpp not built yet: running Scripts/setup_third_party.sh"
  "$SCRIPT_DIR/setup_third_party.sh"
fi

echo "==> swift build --configuration release"
swift build --package-path "$ROOT_DIR" --configuration release
BIN_DIR="$(swift build --package-path "$ROOT_DIR" --configuration release --show-bin-path)"

echo "==> packaging $APP_BUNDLE"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
# llama.cpp dylibs: copy them next to the app and re-point every rpath at the
# bundle. The SwiftPM build records an absolute rpath into third_party/ (fine
# for `swift run`, wrong for a distributed app), and each dylib records its
# own absolute rpath to find its siblings.
FRAMEWORKS="$APP_BUNDLE/Contents/Frameworks"
mkdir -p "$FRAMEWORKS"
cp -a "$LLAMA_BIN"/lib*.dylib "$FRAMEWORKS/"
for lib in "$FRAMEWORKS"/lib*.dylib; do
  [ -L "$lib" ] && continue
  install_name_tool -delete_rpath "$LLAMA_BIN" "$lib" 2>/dev/null || true
  install_name_tool -add_rpath "@loader_path" "$lib"
done
install_name_tool -delete_rpath "$LLAMA_BIN" "$APP_BUNDLE/Contents/MacOS/$APP_NAME" 2>/dev/null || true
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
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

# Licenses travel with the bundle: PeekTran's own license (MITNC-1.1), NOTICE,
# the Apache-2.0 text for the files adapted from Cida, and llama.cpp's MIT
# notice (required whenever the llama dylibs are redistributed).
LICENSES_DIR="$APP_BUNDLE/Contents/Resources/Licenses"
LLAMA_LICENSE="$ROOT_DIR/third_party/llama.cpp/LICENSE"
[ -f "$LLAMA_LICENSE" ] || { echo "error: $LLAMA_LICENSE not found (run Scripts/setup_third_party.sh)" >&2; exit 1; }
mkdir -p "$LICENSES_DIR"
cp "$ROOT_DIR/LICENSE" "$LICENSES_DIR/LICENSE"
cp "$ROOT_DIR/NOTICE" "$LICENSES_DIR/NOTICE"
cp "$ROOT_DIR/LICENSES/Apache-2.0.txt" "$LICENSES_DIR/Apache-2.0.txt"
cp "$LLAMA_LICENSE" "$LICENSES_DIR/llama.cpp-LICENSE-MIT.txt"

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
# install_name_tool invalidated the signatures above: sign the dylibs first,
# then the app (without --deep the nested code would keep stale signatures).
for lib in "$FRAMEWORKS"/lib*.dylib; do
  [ -L "$lib" ] && continue
  codesign --force --sign "$SIGN_IDENTITY" "$lib"
done
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

codesign -dv "$APP_BUNDLE" 2>&1 | grep -E "^(Identifier|Authority|Signature|TeamIdentifier)" | sed 's/^/    /' || true

echo "==> done: $APP_BUNDLE"
echo "Run with: open \"$APP_BUNDLE\""
