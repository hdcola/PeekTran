#!/usr/bin/env bash
# Install -> launch -> uninstall smoke test from a LOCAL package, with no
# dependency on the public repository, a Release or the tap. Meant for a clean
# macOS VM (it writes to /Applications and ~/Library, and starts the app).
#
#   Scripts/test_install.sh --dmg PeekTran-0.1.0.dmg --brew     # via a local cask in a throwaway tap
#   Scripts/test_install.sh --dmg PeekTran-0.1.0.dmg --manual   # by hand: mount, copy, as Docs/INSTALL.md
#
# Needs a logged-in GUI session (the app is menu-bar only). The script never
# touches Gatekeeper, TCC or Keychain trust settings; the one trust step is the
# documented per-app `xattr -dr com.apple.quarantine`, which it runs on the app
# copy it installed. Refuses to run if PeekTran is already installed or running,
# and without PEEKTRAN_TEST_CONFIRM=1 (so it is not run on a dev Mac by accident).
set -euo pipefail

DMG="" MODE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dmg) DMG="${2:?}"; shift 2 ;;
    --brew) MODE=brew; shift ;;
    --manual) MODE=manual; shift ;;
    *) echo "usage: $0 --dmg <PeekTran-X.Y.Z.dmg> (--brew | --manual)" >&2; exit 1 ;;
  esac
done
[ -f "$DMG" ] && [ -n "$MODE" ] || { echo "usage: $0 --dmg <PeekTran-X.Y.Z.dmg> (--brew | --manual)" >&2; exit 1; }
DMG="$(cd "$(dirname "$DMG")" && pwd)/$(basename "$DMG")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP=/Applications/PeekTran.app
BUNDLE_ID=org.hdcola.peektran
TAP=peektran-local/test
fail=0
step() { echo; echo "==> $*"; }
ok()   { echo "ok   $*"; }
bad()  { echo "FAIL $*" >&2; fail=1; }

[ "${PEEKTRAN_TEST_CONFIRM:-}" = 1 ] || { echo "This installs PeekTran into /Applications and removes its data. Run it in a clean VM with PEEKTRAN_TEST_CONFIRM=1." >&2; exit 2; }
[ -e "$APP" ] && { echo "error: $APP already exists; use a clean VM" >&2; exit 2; }
pgrep -x PeekTran >/dev/null && { echo "error: PeekTran is already running" >&2; exit 2; }
[ -n "$(launchctl managername 2>/dev/null | grep -i Aqua || true)" ] || echo "warning: no Aqua (GUI) session; the launch check will likely fail" >&2

step "1/5 package checks"
"$SCRIPT_DIR/verify_package.sh" "$DMG" || bad "verify_package"

step "2/5 install ($MODE)"
MNT=""
cleanup() {
  [ -n "$MNT" ] && hdiutil detach "$MNT" -quiet 2>/dev/null || true
  if [ "$MODE" = brew ]; then brew untap "$TAP" >/dev/null 2>&1 || true; fi
}
trap cleanup EXIT
if [ "$MODE" = brew ]; then
  command -v brew >/dev/null || { echo "error: Homebrew not installed in this VM (use --manual, or install it from brew.sh)" >&2; exit 2; }
  brew tap-new --no-git "$TAP" >/dev/null
  CASKDIR="$(brew --repository "$TAP")/Casks"
  mkdir -p "$CASKDIR"
  "$SCRIPT_DIR/make_cask.sh" --dmg "$DMG" > "$CASKDIR/peektran.rb"
  ruby -c "$CASKDIR/peektran.rb" >/dev/null && ok "cask syntax"
  brew install --cask "$TAP/peektran"
else
  MNT="$(mktemp -d /tmp/peektran-install.XXXXXX)"
  hdiutil attach "$DMG" -nobrowse -readonly -mountpoint "$MNT" -quiet
  ditto "$MNT/PeekTran.app" "$APP"
  hdiutil detach "$MNT" -quiet; MNT=""
  # What a browser download would add to the app:
  xattr -w com.apple.quarantine "0083;$(printf '%x' "$(date +%s)");Safari;" "$APP"
fi
[ -d "$APP" ] && ok "$APP installed" || bad "$APP missing after install"
codesign --verify --deep --strict "$APP" && ok "installed app signature intact" || bad "installed app signature broken"
[ -s "$APP/Contents/Resources/Licenses/llama.cpp-LICENSE-MIT.txt" ] && ok "licenses present in installed app" || bad "licenses missing in installed app"
if xattr "$APP" | grep -q com.apple.quarantine; then ok "app is quarantined (as for a real download)"; else echo "note: app not quarantined"; fi

step "3/5 manual allow step (as documented)"
xattr -dr com.apple.quarantine "$APP"
xattr "$APP" | grep -q com.apple.quarantine && bad "quarantine still set" || ok "quarantine cleared"

step "4/5 launch"
before="$(ls ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -c '^PeekTran' || true)"
open -a "$APP"
for _ in $(seq 1 20); do pgrep -x PeekTran >/dev/null && break; sleep 1; done
pgrep -x PeekTran >/dev/null && ok "process started" || bad "process did not start"
sleep 6
pgrep -x PeekTran >/dev/null && ok "still running after 6 s" || bad "process exited"
after="$(ls ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -c '^PeekTran' || true)"
[ "$after" = "$before" ] && ok "no crash report" || bad "new PeekTran crash report in ~/Library/Logs/DiagnosticReports"
osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
for _ in $(seq 1 10); do pgrep -x PeekTran >/dev/null || break; sleep 1; done
pgrep -x PeekTran >/dev/null && { pkill -x PeekTran || true; echo "note: needed pkill to stop the app"; } || ok "app quit"

step "5/5 uninstall"
if [ "$MODE" = brew ]; then
  brew uninstall --cask --zap "$TAP/peektran"
else
  rm -rf "$APP"
  rm -rf ~/Library/Application\ Support/PeekTran ~/Library/Caches/$BUNDLE_ID ~/Library/HTTPStorages/$BUNDLE_ID \
         ~/Library/Preferences/$BUNDLE_ID.plist "$HOME/Library/Saved Application State/$BUNDLE_ID.savedState"
fi
[ -e "$APP" ] && bad "$APP still there" || ok "app removed"
for p in "$HOME/Library/Application Support/PeekTran" "$HOME/Library/Preferences/$BUNDLE_ID.plist" "$HOME/Library/Caches/$BUNDLE_ID"; do
  [ -e "$p" ] && bad "leftover: $p" || ok "gone: ${p/#$HOME/~}"
done
echo "note: Keychain items (service $BUNDLE_ID.*, API keys / share tokens) are not removed by uninstall; see Docs/INSTALL.md"
echo
[ "$fail" -eq 0 ] && echo "test_install ($MODE): PASSED" || { echo "test_install ($MODE): FAILED" >&2; exit 1; }
