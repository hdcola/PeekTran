#!/usr/bin/env bash
# Prints the Homebrew cask for PeekTran to stdout.
#
#   Scripts/make_cask.sh --version 0.1.0 --sha256 <hex>      # release cask (GitHub Releases URL)
#   Scripts/make_cask.sh --dmg build/PeekTran-0.1.0.dmg       # local cask (file:// URL, sha256 computed)
#
# The release form is what goes into hdcola/homebrew-tap as Casks/peektran.rb
# (done by hand at release time, see Docs/RELEASING.md). The local form is for
# testing an install without the repository or a Release (Scripts/test_install.sh).
set -euo pipefail

VERSION="" SHA="" DMG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --version) VERSION="${2:?}"; shift 2 ;;
    --sha256)  SHA="${2:?}"; shift 2 ;;
    --dmg)     DMG="${2:?}"; shift 2 ;;
    *) echo "usage: $0 (--version X.Y.Z --sha256 HEX | --dmg PATH)" >&2; exit 1 ;;
  esac
done

URL_LINE='url "https://github.com/hdcola/PeekTran/releases/download/v#{version}/PeekTran-#{version}.dmg"'
if [ -n "$DMG" ]; then
  [ -f "$DMG" ] || { echo "error: $DMG not found" >&2; exit 1; }
  DMG="$(cd "$(dirname "$DMG")" && pwd)/$(basename "$DMG")"
  base="$(basename "$DMG")"            # PeekTran-<version>.dmg
  VERSION="${base#PeekTran-}"; VERSION="${VERSION%.dmg}"
  SHA="$(shasum -a 256 "$DMG" | awk '{print $1}')"
  URL_LINE="url \"file://${DMG}\""
fi
[ -n "$VERSION" ] && [ -n "$SHA" ] || { echo "error: need --version and --sha256, or --dmg" >&2; exit 1; }
[[ "$SHA" =~ ^[0-9a-f]{64}$ ]] || { echo "error: sha256 must be 64 lowercase hex characters" >&2; exit 1; }

cat <<CASK
cask "peektran" do
  version "$VERSION"
  sha256 "$SHA"

  $URL_LINE
  name "PeekTran"
  desc "Menu-bar translator for screenshots, selected text and copied text"
  homepage "https://github.com/hdcola/PeekTran"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :tahoe

  app "PeekTran.app"

  # PeekTran is a menu-bar app that is usually running: quit it before removing it.
  uninstall quit: "org.hdcola.peektran"

  zap trash: [
    "~/Library/Application Support/PeekTran",
    "~/Library/Caches/org.hdcola.peektran",
    "~/Library/HTTPStorages/org.hdcola.peektran",
    "~/Library/Preferences/org.hdcola.peektran.plist",
    "~/Library/Saved Application State/org.hdcola.peektran.savedState",
  ]

  caveats <<~EOS
    PeekTran #{version} is signed with a self-signed certificate and is not
    notarized, so macOS will not open it until you allow it once. Either:

      xattr -dr com.apple.quarantine /Applications/PeekTran.app

    or open PeekTran once, then System Settings > Privacy & Security >
    "PeekTran was blocked" > Open Anyway.

    PeekTran then asks for Screen Recording, Accessibility and Input
    Monitoring. The local translation model (Tencent Hy-MT3, Apache-2.0) is
    not included; download it from Settings > Model Library.

    Full steps: https://github.com/hdcola/PeekTran/blob/main/Docs/INSTALL.md
  EOS
end
CASK
