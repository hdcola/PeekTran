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
- M2: local translation model. Tencent HY-MT1.5 1.8B (Q4_K_M / Q8_0) runs in-process through llama.cpp, with a Model Library tab to download (resumable, SHA-256 verified, disk-space check), choose and delete models. Translation Backend is now a choice between Local model and Custom API in Settings and onboarding; the local model covers every language in the picker. `ModelDownloadManager`, entity masking and the HY-MT prompt are ported from OmniVoice. Existing custom-API users keep the Custom API backend.
- Build: llama.cpp is built by `Scripts/setup_third_party.sh` into `third_party/` (not committed; run it once before `swift build`); `build_app.sh` bundles its dylibs into the app and signs them; CI runs the setup step (cached).
- Note: HY-MT1.5's Tencent HY Community License does not apply in the EU, UK and South Korea; the Model Library says so and points to the Custom API backend.
