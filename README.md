# PeekTran

A macOS menu-bar translator: translate a screenshot region, selected text, or
whatever you just copied with a double ⌘C. Global shortcuts are customizable.
macOS 26+, English / 简体中文 UI.

**Status: M1** — core experience with a custom OpenAI-compatible API backend.
Local models (M2) and sharing a model between your Macs (M3) are planned; see
[Docs/SPLIT_REPORT.md](Docs/SPLIT_REPORT.md) for the roadmap.

## Build

```bash
swift build
swift test
./Scripts/build_app.sh   # build/PeekTran.app (ad-hoc signed unless a cert is available)
open build/PeekTran.app
```

## Use

1. Settings → Translation Backend: pick a service (OpenAI, DeepSeek, Zhipu, Ollama, custom), fill in Base URL / model / API key, press Test.
2. ⌃⌥A translates the selection, ⌃⌥S translates a screenshot region, double ⌘C translates what you copied (opt-in). Rebind in Settings → General. (macOS cannot report a shortcut already taken by another app; if one does nothing, rebind it.)
3. Permissions (all optional, shown in Settings and onboarding): Screen Recording (screenshot), Accessibility (read selection), Input Monitoring (double ⌘C).

Plain `http` endpoints are accepted only for this Mac and private networks (LAN, Tailscale); anything else must be `https`. Translation history is not stored. Text is sent only to the API you configure.

## Layout

- `Sources/PeekTranCore` — UI-free: `TextTranslator` protocol, `OpenAICompatibleTranslator`, settings, language/direction logic.
- `Sources/PeekTran` — menu-bar app: hotkeys, capture/OCR, panel, settings, onboarding.
- `Docs/` — [GLOSSARY](Docs/GLOSSARY.md), [SPLIT_REPORT](Docs/SPLIT_REPORT.md).

Contributions follow [AGENTS.md](AGENTS.md). Code adapted from Cida (Apache-2.0) — see [NOTICE](NOTICE).
