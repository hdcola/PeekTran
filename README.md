# PeekTran

A macOS menu-bar translator: translate a screenshot region, selected text, or
whatever you just copied with a double ⌘C. Global shortcuts are customizable.
macOS 26+, English / 简体中文 UI.

**Status: M2** — core experience with two interchangeable translation backends:
a local model (Tencent HY-MT1.5 running in-process via llama.cpp) or a custom
OpenAI-compatible API. Sharing a model between your Macs (M3) is planned; see
[Docs/SPLIT_REPORT.md](Docs/SPLIT_REPORT.md) for the roadmap.

## Build

```bash
./Scripts/setup_third_party.sh   # once: clones + builds llama.cpp into third_party/ (not committed; needs cmake)
swift build
swift test
./Scripts/build_app.sh   # build/PeekTran.app, llama.cpp dylibs bundled (ad-hoc signed unless a cert is available)
open build/PeekTran.app
```

`swift build` fails until `setup_third_party.sh` has run: SwiftPM has no optional
native dependency, and `PeekTranCore` links `third_party/llama.cpp/build/bin`.

Real download + inference test (≈1–2 GB, off by default):
`PEEKTRAN_RUN_MODEL_TESTS=1 swift test --filter LocalModelIntegrationTests`
(set `PEEKTRAN_TEST_CACHE_DIR` to reuse a download, `PEEKTRAN_TEST_VARIANT` to pick Q8_0).

## Use

1. Settings → Translation Backend: pick **Local model** (download HY-MT1.5 Q4_K_M or Q8_0 in Settings → Model Library; runs offline on this Mac) or **Custom API** (OpenAI, DeepSeek, Zhipu, Ollama, custom: fill in Base URL / model / API key, press Test). Only one is used at a time.
2. ⌃⌥A translates the selection, ⌃⌥S translates a screenshot region, double ⌘C translates what you copied (opt-in). Rebind in Settings → General. (macOS cannot report a shortcut already taken by another app; if one does nothing, rebind it.)
3. Permissions (all optional, shown in Settings and onboarding): Screen Recording (screenshot), Accessibility (read selection), Input Monitoring (double ⌘C).

Plain `http` endpoints are accepted only for this Mac and private networks (LAN, Tailscale); anything else must be `https`. Translation history is not stored. With the local model, text never leaves your Mac; with a Custom API it is sent only to the API you configure.

HY-MT1.5 is under the [Tencent HY Community License](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/blob/main/License.txt), which does not apply in the EU, UK and South Korea; users there should use the Custom API backend.

## Layout

- `Sources/PeekTranCore` — UI-free: `TextTranslator` protocol, backends (`OpenAICompatibleTranslator`, `LocalModelTranslator`), `ModelDownloadManager`, `LocalModelCatalog`, settings, language/direction logic.
- `Sources/PeekTran` — menu-bar app: hotkeys, capture/OCR, panel, settings, onboarding.
- `Sources/CLlamaCpp` — header-only shim over `third_party/llama.cpp` (built by `Scripts/setup_third_party.sh`).
- `Docs/` — [GLOSSARY](Docs/GLOSSARY.md), [SPLIT_REPORT](Docs/SPLIT_REPORT.md).

Contributions follow [AGENTS.md](AGENTS.md). Code adapted from Cida (Apache-2.0) — see [NOTICE](NOTICE).
