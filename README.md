# PeekTran

A macOS menu-bar translator: translate a screenshot region, selected text, or
whatever you just copied with a double ⌘C. Global shortcuts are customizable.
macOS 26+, English / 简体中文 UI.

**Status: M3** — core experience with two interchangeable translation
backends: a local model (Tencent Hy-MT3 running in-process via llama.cpp) or a
custom OpenAI-compatible API. A Mac with the local model can also share it with
your other devices (Settings → Model Sharing). Other PeekTrans on the network find it automatically and pair with a confirmation code; see [Docs/SPLIT_REPORT.md](Docs/SPLIT_REPORT.md) for the roadmap.

## Install

```bash
brew tap hdcola/tap && brew trust hdcola/tap
brew install --cask peektran
```

or download the DMG from Releases. PeekTran is self-signed and not notarized, so
macOS asks you to allow it once; see [Docs/INSTALL.md](Docs/INSTALL.md) for that
step, permissions and uninstalling. Releases are cut as in [Docs/RELEASING.md](Docs/RELEASING.md).

## Build

```bash
./Scripts/setup_third_party.sh   # once: clones + builds llama.cpp into third_party/ (not committed; needs cmake)
swift build
swift test
./Scripts/build_app.sh   # build/PeekTran.app, llama.cpp dylibs and licenses bundled (ad-hoc signed unless a cert is available)
open build/PeekTran.app
./Scripts/build_dmg.sh   # build/PeekTran-<version>.dmg
./Scripts/verify_package.sh build/PeekTran-*.dmg
```

`swift build` fails until `setup_third_party.sh` has run: SwiftPM has no optional
native dependency, and `PeekTranCore` links `third_party/llama.cpp/build/bin`.

Real download + inference test (≈1–2 GB, off by default):
`PEEKTRAN_RUN_MODEL_TESTS=1 swift test --filter LocalModelIntegrationTests`
(set `PEEKTRAN_TEST_CACHE_DIR` to reuse a download, `PEEKTRAN_TEST_VARIANT` to pick Q8_0).

## Use

1. Settings → Translation Backend: pick **Local model** (download HY-MT3 Q4_K_M or Q8_0 in Settings → Model Library; runs offline on this Mac) or **Custom API** (OpenAI, DeepSeek, Zhipu, Ollama, custom: fill in Base URL / model / API key, press Test). Only one is used at a time.
2. ⌃⌥A translates the selection, ⌃⌥S translates a screenshot region, double ⌘C translates what you copied (opt-in). Rebind in Settings → General. (macOS cannot report a shortcut already taken by another app; if one does nothing, rebind it.)
3. Permissions (all optional, shown in Settings and onboarding): Screen Recording (screenshot), Accessibility (read selection), Input Monitoring (double ⌘C).

### Share your model with other devices

On the Mac that has the model: Settings → **Model Sharing** → turn on **Share this Mac's model**, then **Add a client** for each person or device. The token is shown once; copy it. The node is an OpenAI-compatible endpoint (`/v1/chat/completions`, `/v1/models`, `/health`).

**Automatic (same network).** On the other device: Settings → Translation Backend → **Custom API** → Service **PeekTran shared node**. The Macs that are sharing appear under **Nearby shared nodes**; press **Pair…**. The sharing Mac opens Settings → Model Sharing with a **Pairing request** and a 6-digit code; the other screen shows the same code. If they match, press **Codes match — approve**. The other device then has its own token (kept in the Keychain; the sharing Mac can **Revoke** it) and its Base URL / API Key are filled in. Press Test. Pairing asks for macOS's Local Network permission the first time; until it is allowed, nothing is announced or found (the app says so after a few seconds — allow PeekTran in System Settings → Privacy & Security → Local Network). If the node's address changes (another network), pair again.

**By hand (Tailscale, or no discovery).** On the other device: same place, paste the node's address (`http://192.168.x.y:47821/v1`, or its Tailscale address) as Base URL and the token as API Key, press Test. For devices outside your network, install [Tailscale](https://tailscale.com) on both and use the node's `100.x.y.z` / `*.ts.net` address; PeekTran never opens a port to the internet.

- Off by default; one token per client, revocable; only a hash of each token is stored. The node announces itself on the network (Bonjour `_peektran._tcp`) only while sharing is on.
- Pairing: nothing is issued before the owner approves; unanswered requests expire after 2 minutes; one waiting request per address, 3 overall, 5 requests per minute per address. The token is sent encrypted to the requester's one-time key, and the matching code shows no one swapped keys on the way.
- Plain `http`: only connections from this Mac, the LAN and Tailscale are accepted (the node refuses public source addresses; the client refuses public `http` endpoints).
- One translation runs at a time, up to 8 wait in line (then HTTP 429 "busy"); request bodies are limited to 64 KB; repeated wrong tokens from one address are blocked for a minute.
- The log (`org.hdcola.peektran`, category `share`) and the status screen hold only time, client name, path and result — never the text.
- If the node can't be reached, the client says so (is the Mac on, awake, sharing, on the same network / Tailscale?).
- Requires the node's local model to be downloaded (Model Library). macOS asks for Local Network access the first time.

Plain `http` endpoints are accepted only for this Mac and private networks (LAN, Tailscale); anything else must be `https`. Translation history is not stored. With the local model, text never leaves your Mac; with a Custom API it is sent only to the API you configure.

The local model, Tencent Hy-MT3 1.8B, is under [Apache-2.0](https://huggingface.co/tencent/Hy-MT3-1.8B-GGUF/blob/main/LICENSE.txt) with no additional restrictions. Upgrading from an earlier version that used HY-MT1.5: download an HY-MT3 model in Settings → Model Library; the old HY-MT1.5 file is kept (and listed there) until you delete it.

## Layout

- `Sources/PeekTranCore` — UI-free: `TextTranslator` protocol, backends (`OpenAICompatibleTranslator`, `LocalModelTranslator`), the shared node (`Sharing/`: HTTP server, tokens, request queue, Bonjour discovery, pairing), `ModelDownloadManager`, `LocalModelCatalog`, settings, language/direction logic.
- `Sources/PeekTran` — menu-bar app: hotkeys, capture/OCR, panel, settings, onboarding.
- `Sources/CLlamaCpp` — header-only shim over `third_party/llama.cpp` (built by `Scripts/setup_third_party.sh`).
- `Docs/` — [GLOSSARY](Docs/GLOSSARY.md), [SPLIT_REPORT](Docs/SPLIT_REPORT.md).

Contributions follow [AGENTS.md](AGENTS.md). Code adapted from Cida (Apache-2.0) — see [NOTICE](NOTICE).

## License

This project is licensed under the [MIT + No Capture License (MITNC-1.1)](LICENSE) (`LicenseRef-MITNC-1.1`).
