# Installing PeekTran

Requires macOS 26 (Tahoe) or later.

PeekTran is signed with a self-signed certificate and is **not notarized**, so
macOS blocks it on first launch until you allow it once. This is expected; the
steps are below.

## Install

### Homebrew

```bash
brew tap hdcola/tap
brew trust hdcola/tap      # Homebrew 7+; older versions skip this
brew install --cask peektran
```

### By hand

Download `PeekTran-<version>.dmg` from the
[Releases](https://github.com/hdcola/PeekTran/releases) page, open it and drag
`PeekTran.app` onto `Applications`. The DMG also holds a `Licenses` folder.

## Allow it to open (once)

Pick one.

**Terminal** (also fixes the "PeekTran is damaged and can't be opened" message):

```bash
xattr -dr com.apple.quarantine /Applications/PeekTran.app
```

**System Settings:** open PeekTran (it is refused), then System Settings →
Privacy & Security → scroll to "PeekTran was blocked…" → **Open Anyway** →
confirm with your password.

PeekTran lives in the menu bar only (no Dock icon, no window): look for the
viewfinder-and-eye icon at the top right.

## Permissions

The first time you use a feature macOS asks for the matching permission
(System Settings → Privacy & Security): Screen Recording (translate
screenshot), Accessibility (translate selection), Input Monitoring (double ⌘C),
Local Network (model sharing). Onboarding walks through them. After granting
Screen Recording, quit and reopen PeekTran; macOS only applies it to a new
process.

The first time you translate a screenshot (⌥S), macOS may also show a dialog
saying "PeekTran" is requesting to bypass the system private window picker and
directly access your screen and audio. This is the same Screen Recording
access: PeekTran captures the area you drag, not a window you pick from the
system's own picker. Click **Allow** (the dialog's other button is
**Open System Settings**); screenshot translation worked after Allow.

Updates signed with the same certificate keep these permissions.

If you saved an API Key (or paired with a shared node), macOS can ask for your
login password once after an update, the first time PeekTran uses it. PeekTran
says so first; click **Always Allow** in the system dialog.

## Local model

The translation model is not part of the app. Settings → Model Library
downloads Tencent Hy-MT3 1.8B (about 1–2 GB) from Hugging Face. The model is
licensed under Apache-2.0 with no regional restrictions. If you used an earlier
build, the old HY-MT1.5 files stay in `~/Library/Application Support/PeekTran/Models`
until you delete them in the Model Library (or uninstall with `--zap`).

## Update

`brew upgrade --cask peektran`, or download the new DMG and replace the app.
You will have to allow the new copy again (see above).

## Uninstall

```bash
brew uninstall --cask --zap peektran      # app + settings + downloaded models
```

or, by hand: quit PeekTran, delete `/Applications/PeekTran.app`, then

```bash
rm -rf ~/Library/Application\ Support/PeekTran ~/Library/Caches/org.hdcola.peektran \
       ~/Library/HTTPStorages/org.hdcola.peektran ~/Library/Preferences/org.hdcola.peektran.plist
tccutil reset All org.hdcola.peektran
```

Not removed by either: API keys and share tokens in your Keychain (open
Keychain Access and search for `org.hdcola.peektran`), and a "launch at login"
entry (System Settings → General → Login Items).

## Licenses

PeekTran's own license (MITNC-1.1), `NOTICE`, the Apache-2.0 text for the code
adapted from Cida, and llama.cpp's MIT notice ship inside the app
(`PeekTran.app/Contents/Resources/Licenses/`) and beside it in the DMG.

## Test an install without the public repository

`Scripts/test_install.sh` installs, launches and uninstalls a **local** DMG,
through a local cask (`--brew`) or by hand (`--manual`). Run it in a clean macOS
VM with a logged-in desktop session:

```bash
# on the build Mac
./Scripts/build_app.sh && ./Scripts/build_dmg.sh      # build/PeekTran-<version>.dmg
# copy the DMG and the Scripts/ folder into the VM, then, inside the VM:
PEEKTRAN_TEST_CONFIRM=1 ./Scripts/test_install.sh --dmg ~/PeekTran-<version>.dmg --manual
PEEKTRAN_TEST_CONFIRM=1 ./Scripts/test_install.sh --dmg ~/PeekTran-<version>.dmg --brew   # needs Homebrew in the VM
```

It checks the package (`Scripts/verify_package.sh`: signature, bundled
licenses, self-contained dylibs), installs, confirms the quarantine flag and
the manual allow step, launches the app and checks it stays up without a crash
report, quits it, uninstalls and checks nothing is left behind. It does not
touch Gatekeeper, TCC or Keychain trust.
