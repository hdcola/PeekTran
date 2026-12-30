#!/usr/bin/env bash
# Checks a PeekTran .dmg (or a built .app) without installing anything:
# bundle id and version, signature, bundled licenses (PeekTran MITNC-1.1,
# NOTICE, Apache-2.0, llama.cpp MIT), llama dylibs self-contained.
#
# Usage: Scripts/verify_package.sh build/PeekTran-<version>.dmg | build/PeekTran.app
set -euo pipefail

TARGET="${1:?usage: $0 <PeekTran-X.Y.Z.dmg | PeekTran.app>}"
fail=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*" >&2; fail=1; }

MNT=""
cleanup() { [ -n "$MNT" ] && hdiutil detach "$MNT" -quiet 2>/dev/null || true; }
trap cleanup EXIT

if [ -d "$TARGET" ]; then
  APP="$TARGET"
else
  MNT="$(mktemp -d /tmp/peektran-verify.XXXXXX)"
  hdiutil attach "$TARGET" -nobrowse -readonly -noverify -mountpoint "$MNT" -quiet
  APP="$MNT/PeekTran.app"
  [ -L "$MNT/Applications" ] && ok "dmg: Applications symlink" || bad "dmg: no Applications symlink"
  for f in LICENSE NOTICE Apache-2.0.txt llama.cpp-LICENSE-MIT.txt; do
    [ -s "$MNT/Licenses/$f" ] && ok "dmg: Licenses/$f" || bad "dmg: Licenses/$f missing"
  done
fi
[ -d "$APP" ] || { bad "PeekTran.app not found"; exit 1; }
PLIST="$APP/Contents/Info.plist"
pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST"; }

[ "$(pb CFBundleIdentifier)" = "org.hdcola.peektran" ] && ok "bundle id" || bad "bundle id"
ok "version $(pb CFBundleShortVersionString) ($(pb CFBundleVersion))"
if [[ "$TARGET" == *.dmg ]]; then
  want="PeekTran-$(pb CFBundleShortVersionString).dmg"
  [ "$(basename "$TARGET")" = "$want" ] && ok "file name matches version" || bad "file name should be $want"
fi

codesign --verify --deep --strict "$APP" 2>/dev/null && ok "codesign verify --deep --strict" || bad "codesign verify"

L="$APP/Contents/Resources/Licenses"
grep -q "MITNC-1.1" "$L/LICENSE" 2>/dev/null && ok "bundled LICENSE is MITNC-1.1" || bad "bundled LICENSE missing/not MITNC-1.1"
grep -q "llama.cpp" "$L/NOTICE" 2>/dev/null && ok "bundled NOTICE mentions llama.cpp" || bad "bundled NOTICE missing"
grep -q "Hy-MT3" "$L/NOTICE" 2>/dev/null && ! grep -q -i -E "HY Community License|South Korea|European Union" "$L/NOTICE" \
  && ok "bundled NOTICE describes Hy-MT3 (no regional restriction)" || bad "bundled NOTICE still mentions HY-MT1.5 / regional limits"
grep -q "Apache License" "$L/Apache-2.0.txt" 2>/dev/null && ok "bundled Apache-2.0 text" || bad "bundled Apache-2.0 missing"
grep -q "Permission is hereby granted" "$L/llama.cpp-LICENSE-MIT.txt" 2>/dev/null \
  && grep -q "ggml authors\|Georgi Gerganov" "$L/llama.cpp-LICENSE-MIT.txt" \
  && ok "bundled llama.cpp MIT notice" || bad "bundled llama.cpp MIT notice missing"

exe="$APP/Contents/MacOS/PeekTran"
if otool -l "$exe" | grep -A2 LC_RPATH | grep -q "@executable_path/../Frameworks"; then ok "exe rpath -> Frameworks"; else bad "exe rpath"; fi
if otool -l "$exe" | grep -A2 LC_RPATH | grep -q "third_party"; then bad "exe still has absolute third_party rpath"; else ok "no absolute third_party rpath"; fi
ls "$APP/Contents/Frameworks"/libllama*.dylib >/dev/null 2>&1 && ok "libllama bundled" || bad "libllama not bundled"
# Every dylib dependency must be a system path or resolve inside the bundle.
for lib in "$exe" "$APP"/Contents/Frameworks/lib*.dylib; do
  [ -L "$lib" ] && continue
  while read -r dep; do
    case "$dep" in
      /usr/lib/*|/System/*|"") ;;
      @rpath/*) [ -e "$APP/Contents/Frameworks/${dep#@rpath/}" ] || bad "$(basename "$lib"): unresolved $dep" ;;
      @loader_path/*) ;;
      *) bad "$(basename "$lib"): non-bundled dependency $dep" ;;
    esac
  done < <(otool -L "$lib" | tail -n +2 | awk '{print $1}')
done
[ "$fail" -eq 0 ] && echo "verify_package: all checks passed" || { echo "verify_package: FAILED" >&2; exit 1; }
