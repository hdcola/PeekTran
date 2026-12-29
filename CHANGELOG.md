# Changelog

## Unreleased

- M0: SwiftPM scaffold (`PeekTranCore` + `PeekTran`), menu-bar shell, settings window, zh-Hans/en localization, CI, `Scripts/build_app.sh`.
- M1: translate selection (⌥A), translate screenshot (⌥S), translate on double ⌘C, custom global shortcuts, translation panel, permission guidance, onboarding, custom OpenAI-compatible API backend (presets, test connection, Keychain, translation prompt).
- Fix: screenshot translation no longer silently finds no text when Vision's per-app model cache was left half-written (e.g. app quit during the first, ~30 s, compile); it is detected, cleared and rebuilt automatically, and recognition failures are shown instead of "no text". Text recognition is warmed up at launch and the panel shows "Recognizing text…" meanwhile.
- Fix: the translation panel no longer vanishes while it is settling in or while a permission hint / error is showing.
- Change: default shortcuts are now ⌃⌥A / ⌃⌥S (macOS lets two apps register the same hot key without telling either; ⌥A/⌥S clash with OmniVoice). Settings explains this.
- Fix: permission rows share one monitor that refreshes on events and polls every 3 s only while something is missing (was ~4 system permission requests per second).
- Build: `build_app.sh` signs with the stable "OmniVoice Dev Signing" identity by default (see Docs/SIGNING.md) so permissions survive rebuilds.
- Security: plain http is only allowed to this Mac and private networks (loopback, LAN, link-local, Tailscale `100.64.0.0/10` and `*.ts.net`, `*.local`); any other remote endpoint must be https. Settings shows an error (not a warning) and the request layer refuses; App Transport Security is back on (`NSAllowsLocalNetworking` + a `ts.net` exception) instead of allowing arbitrary loads.
- Fix: translate on double ⌘C did nothing for anyone who had granted Input Monitoring but never flipped the switch (it was off by default, with the permission shown as Granted). Until the switch is touched it now follows the permission (logic in `DoubleCopyPreference`, unit-tested; the permission is re-read at 1/3/8 s after launch in case the system answers late), and the key monitor is reinstalled whenever Input Monitoring changes (a monitor installed before the grant never hears keys).
- Fix: screenshot translation no longer trusts a single empty Vision answer: it waits for the launch-time model compile, retries with other recognition settings and a padded 2x copy, and only then reports "no text". Diagnostics go to the `org.hdcola.peektran` log (`ocr` category); `defaults write org.hdcola.peektran org.hdcola.peektran.debugOCR -bool YES` keeps the recognized image in `~/Library/Caches/org.hdcola.peektran/ocr-debug`.
