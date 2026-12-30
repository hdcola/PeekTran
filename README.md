# PeekTran

A macOS menu-bar translator: translate a screenshot region, selected text, or
whatever you just copied with a double ⌘C. Global shortcuts are customizable.
macOS 26+, English / 简体中文 UI.

**Status: M3 (part 1)** — core experience with two interchangeable translation
backends: a local model (Tencent HY-MT1.5 running in-process via llama.cpp) or a
custom OpenAI-compatible API. A Mac with the local model can also share it with
your other devices (Settings → Model Sharing). Bonjour discovery and pairing is
the next step; see [Docs/SPLIT_REPORT.md](Docs/SPLIT_REPORT.md) for the roadmap.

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

### Share your model with other devices

On the Mac that has the model: Settings → **Model Sharing** → turn on **Share this Mac's model**, then **Add a client** for each person or device. The token is shown once; copy it. The node is an OpenAI-compatible endpoint (`/v1/chat/completions`, `/v1/models`, `/health`).

On the other device: Settings → Translation Backend → **Custom API** → Service **PeekTran shared node**, paste the node's address (`http://192.168.x.y:47821/v1`, or its Tailscale address) as Base URL and the token as API Key, press Test. For devices outside your network, install [Tailscale](https://tailscale.com) on both and use the node's `100.x.y.z` / `*.ts.net` address; PeekTran never opens a port to the internet.

- Off by default; one token per client, revocable; only a hash of each token is stored.
- Plain `http`: only connections from this Mac, the LAN and Tailscale are accepted (the node refuses public source addresses; the client refuses public `http` endpoints).
- One translation runs at a time, up to 8 wait in line (then HTTP 429 "busy"); request bodies are limited to 64 KB; repeated wrong tokens from one address are blocked for a minute.
- The log (`org.hdcola.peektran`, category `share`) and the status screen hold only time, client name, path and result — never the text.
- If the node can't be reached, the client says so (is the Mac on, awake, sharing, on the same network / Tailscale?).
- Requires the node's local model to be downloaded (Model Library). macOS asks for Local Network access the first time.

Plain `http` endpoints are accepted only for this Mac and private networks (LAN, Tailscale); anything else must be `https`. Translation history is not stored. With the local model, text never leaves your Mac; with a Custom API it is sent only to the API you configure.

HY-MT1.5 is under the [Tencent HY Community License](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/blob/main/License.txt), which does not apply in the EU, UK and South Korea; users there should use the Custom API backend.

## Layout

- `Sources/PeekTranCore` — UI-free: `TextTranslator` protocol, backends (`OpenAICompatibleTranslator`, `LocalModelTranslator`), the shared node (`Sharing/`: HTTP server, tokens, request queue), `ModelDownloadManager`, `LocalModelCatalog`, settings, language/direction logic.
- `Sources/PeekTran` — menu-bar app: hotkeys, capture/OCR, panel, settings, onboarding.
- `Sources/CLlamaCpp` — header-only shim over `third_party/llama.cpp` (built by `Scripts/setup_third_party.sh`).
- `Docs/` — [GLOSSARY](Docs/GLOSSARY.md), [SPLIT_REPORT](Docs/SPLIT_REPORT.md).

Contributions follow [AGENTS.md](AGENTS.md). Code adapted from Cida (Apache-2.0) — see [NOTICE](NOTICE).
