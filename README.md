# PeekTran

**English** · [简体中文](README.zh-CN.md)

A macOS menu-bar translator. Translate selected text, a screenshot region, or
whatever you just copied, in a small panel next to your work. Use a model that
runs on your own Mac, the translation built into macOS, or any OpenAI-compatible API. UI in English, 简体中文 and Français.

> **Status:** early release (0.x). PeekTran is self-signed and not notarized, so
> macOS asks you to allow it once (see [Install](#install)).

## Features

- **Translate selection** — select text in any app and press **⌥A**. The
  translation panel opens with the original and the translation.
- **Translate on double ⌘C** — press ⌘C twice quickly to translate what you
  just copied. Opt-in (needs Input Monitoring).
- **Translate screenshot** — press **⌥S**, drag a box around text on screen
  (Esc cancels), and PeekTran recognizes the text (Apple Vision) and translates
  it. Useful for images, PDFs and apps where text cannot be selected. A table in
  the box is translated cell by cell and shown as a table; **Copy Translation**
  pastes it into Excel or Numbers as cells.
- **Translate a document** — menu bar → **Translate Document…** opens the
  window; drop a `.txt` / `.md` / `.docx` / `.pdf` / `.epub` file on it, choose one, or open it with
  PeekTran from Finder. The window shows the file and the direction (the source
  is detected; both languages can be changed there, for this document only) and
  waits for **Start Translation**. A document in another language goes into your
  language; one in your language goes into the language you used last for a
  document (English the first time). The file is translated paragraph by
  paragraph; when it is done you choose **Save Translation** and/or **Save
  Bilingual Version**, both next to the original, as `name.en.md` and
  `name.en.bilingual.md` (or `.docx`; an existing file is never overwritten). Markdown structure — headings, lists, quotes, tables, code
  blocks, front matter, links — is kept; code and URLs are not translated. A Word
  file is changed in place, so styles, tables, headers, footers, footnotes,
  pictures and links stay; a sentence that had a bold word keeps the formatting of
  its first run only, and comments, tracked deletions and text in charts or
  SmartArt are not translated (see [the design notes](Docs/DOCUMENT_TRANSLATION_DESIGN.md)).
  The Word bilingual version puts each translated paragraph, in the same style, right after its original (in table cells, headers, footers and footnotes too). Stop at any time and continue
  later; closing the window before saving asks first. A PDF gives a **reading
  version**: its text layer is cut into paragraphs (running headers, footers and
  page numbers are dropped, hyphenated words joined, large text marked as a
  heading) and saved as Markdown with a marker per page — `name.en.md` or the
  bilingual file — not as a PDF; the page layout is not kept. With a custom API
  whose model reads images, choose **Keep layout (PDF)** (**Beta**) instead: pick the pages
  (`5,6,19-28`), see the estimate (requests, tokens, time), and the chosen pages are
  translated in place and saved as `name.zh-Hans.pdf`. PeekTran sends the whole
  page pictures and their text to the service, two requests per page, and asks
  first (separately from the text notice); it works page by page, can be stopped,
  retried for failed pages and recovered after a quit; **Compare Side by Side** shows the original and the translation next to each other, page by page as they finish. **Compare Two PDFs…** (menu bar, or the empty document window) opens any PDF next to its exported translation the same way, later or after a restart, without a model and without sending anything; choosing one of the two fills in the other when it is beside it under the export name (`report.pdf`, `report.zh-Hans.pdf`); when only some pages were exported, PeekTran finds the matching original pages and you can correct them. There is no file size limit (a document may have up to 2000 pages, a Keep layout run up to 300). The original's bookmarks are kept, and pages that are not translated keep their searchable text. Charts and pictures stay;
  text that cannot be fitted or covered cleanly stays in English. Links of the
  original keep working in the new PDF (without a border; a link to a page you did
  not choose does nothing), notes and the like are copied, and highlights on
  translated words are dropped. **Keep layout is a Beta.** Known limits: it works
  only with a custom API whose model reads images; notes on rotated pages are not
  kept; a few chart labels may stay in English; and the first **Test vision** can
  wrongly report a failure, in which case press it again. A scan (pictures of
  pages, no text layer), a password-protected PDF and one that forbids copying are
  refused with a message. Multi-column pages, tables, formulas and footnotes may
  come out in a wrong order or as separate lines. An **EPUB** book is changed in
  place like a Word file and saved as an EPUB (`name.en.epub`, or the bilingual
  file): chapters, cover, pictures, fonts, styles and links stay, and the text of
  every chapter and of the table of contents is translated (a sentence with an
  emphasised word keeps the formatting of its first piece; the book's title and
  author metadata, code and `<pre>` blocks are not translated). A book with DRM
  is refused with a message.
- **Custom shortcuts** — rebind the actions in Settings → General. macOS cannot
  report a shortcut already taken by another app; if one does nothing, rebind it.
- **Three interchangeable backends, one in use at a time**
  - **Local model** — Tencent Hy-MT3 1.8B runs in-process through llama.cpp.
    Download Q4_K_M or Q8_0 (about 1–2 GB) in Settings → Model Library; it
    translates offline.
  - **Custom API** — any OpenAI-compatible service (presets for OpenAI,
    DeepSeek, Zhipu and Ollama, or your own): fill in Base URL, model and API
    key, then press Test. The API key is kept in the Keychain.
  - **Apple Translation** — the Translation framework built into macOS 26, on
    this Mac. No setup beyond the system's language packs: Settings shows
    whether the packs for your two languages are installed and downloads them
    through the system's own sheet. It shows the whole translation when done
    (it cannot write it as it goes), and languages Apple does not offer, such as
    Cantonese, show a clear message. It is not shared through Model Sharing.
- **Show translation as it is written** — the panel fills in while the text is
  being produced, for the local model, a custom API and a shared node. On by
  default; turn it off in Settings → Translation Backend. Stop ends a
  translation early and says so in the footer.
- **Model sharing and pairing** — a Mac that has the local model can share it
  with your other devices (Settings → Model Sharing). Other PeekTran copies on
  the network find it automatically and pair with a 6-digit confirmation code;
  see [below](#share-your-model-with-other-devices).
- **The panel remembers where you put it**, across closing and relaunching,
  also across displays. *Reset Panel Position* in the menu bar popover goes back
  to the default.
- **My language / foreign language** — pick your own language and the one you
  read most often; the direction is chosen automatically, so a third language
  is translated into yours.
- **Interface in English, 简体中文 or Français** — follows the system language,
  or pick one in Settings → General → Interface language (applies after a restart). It does
  not change which languages you translate between.
- Menu-bar only (no Dock icon, no window), onboarding for permissions, and a
  *What's New* window after an update (Settings → About → See What's New).
- No translation history is kept. The only thing saved is the progress of a
  document translation (see [Privacy](#privacy)). PeekTran does not check for
  updates by itself.

## Requirements

- macOS 26 (Tahoe) or later.
- For the local model: about 1–2 GB of disk space for the download, and enough
  memory for the model (Q4_K_M is the smaller one).
- For a Custom API: an OpenAI-compatible endpoint and, usually, an API key.

## Permissions

All optional; each is asked for when you first use the feature, shown in
Settings and walked through by onboarding. System Settings → Privacy & Security:

| Permission | Used for |
|---|---|
| Screen Recording | Translate screenshot. Quit and reopen PeekTran after granting it; macOS applies it only to a new process. |
| Accessibility | Reading the selected text (Translate selection). |
| Input Monitoring | Translate on double ⌘C. |
| Local Network | Model sharing: announcing and finding shared nodes. |

## Privacy

- **Local model:** text never leaves your Mac.
- **Apple Translation:** translated on your Mac by macOS; language packs are downloaded by the system.
- **Custom API:** text is sent only to the API you configure.
- Translation history is not stored. API keys and share tokens are kept in the
  macOS Keychain.
- **Keep layout (PDF)** sends a **picture of every chosen page** (and the text
  on it) to your custom API — everything visible on the page goes, photos included.
  PeekTran asks before sending to a service outside your network (once per
  service, if you tick "don't ask again"), and keeps no page pictures itself; its
  saved progress holds page text, not page pictures.
- **Document translation saves its progress on this Mac** so a stopped or crashed
  translation can continue: the translated paragraphs are kept in
  `~/Library/Application Support/org.hdcola.peektran/DocumentJobs/`, readable
  only by you. Nothing is written next to your file until you save, and saving
  one version does not delete the progress, so the other version can still be
  saved while the window is open. The folder is deleted when you leave the
  document (close the window or choose another file) after it was saved with
  nothing failed; in every other case — closed without saving, stopped, a quit or
  a crash — it is deleted after 7 days, and putting the same file in again
  finishes or saves it without translating again (**Discard Progress** deletes
  it at once). Before a whole
  document is sent to a cloud API, PeekTran asks once per document, and you can
  turn the question off for that service. Documents translated with the local
  model or Apple Translation never leave your Mac.
- **Plain `http`** endpoints are accepted only for this Mac and private
  networks: your LAN, Tailscale (`100.64.0.0/10`, `*.ts.net`) and `*.local`.
  Anything else must be `https`; PeekTran refuses it, also when a server
  redirects there.

## Install

```bash
brew tap hdcola/tap && brew trust hdcola/tap
brew install --cask peektran
```

or download the DMG from [Releases](https://github.com/hdcola/PeekTran/releases). PeekTran is self-signed and not notarized, so
macOS asks you to allow it once; see [Docs/INSTALL.md](Docs/INSTALL.md) for that
step, permissions and uninstalling. Releases are cut as in [Docs/RELEASING.md](Docs/RELEASING.md).

## Use

1. Settings → Translation Backend: pick **Local model** (download HY-MT3 Q4_K_M or Q8_0 in Settings → Model Library; runs offline on this Mac), **Apple Translation** (built into macOS; the system downloads language packs for your two languages) or **Custom API** (OpenAI, DeepSeek, Zhipu, Ollama, custom: fill in Base URL / model / API key, press Test). Only one is used at a time.
2. ⌥A translates the selection, ⌥S translates a screenshot region, double ⌘C translates what you copied (opt-in). Rebind in Settings → General.
3. Grant the permissions you need (see [Permissions](#permissions)).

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
- Requires the node's local model to be downloaded (Model Library).

## The local model

Tencent Hy-MT3 1.8B is under [Apache-2.0](https://huggingface.co/tencent/Hy-MT3-1.8B-GGUF/blob/main/LICENSE.txt) with no additional restrictions. It is not part of the app; it is downloaded from Hugging Face when you ask for it. Upgrading from an earlier version that used HY-MT1.5: download an HY-MT3 model in Settings → Model Library; the old HY-MT1.5 file is kept (and listed there) until you delete it.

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

## Layout

- `Sources/PeekTranCore` — UI-free: `TextTranslator` protocol, backends (`OpenAICompatibleTranslator`, `LocalModelTranslator`), the shared node (`Sharing/`: HTTP server, tokens, request queue, Bonjour discovery, pairing), `ModelDownloadManager`, `LocalModelCatalog`, settings, language/direction logic.
- `Sources/PeekTran` — menu-bar app: hotkeys, capture/OCR, panel, settings, onboarding.
- `Sources/CLlamaCpp` — header-only shim over `third_party/llama.cpp` (built by `Scripts/setup_third_party.sh`).
- `Docs/` — [INSTALL](Docs/INSTALL.md), [RELEASING](Docs/RELEASING.md), [GLOSSARY](Docs/GLOSSARY.md), [SPLIT_REPORT](Docs/SPLIT_REPORT.md) (roadmap).

Contributions follow [AGENTS.md](AGENTS.md). Code adapted from Cida (Apache-2.0) — see [NOTICE](NOTICE).

## License

This project is licensed under the [MIT + No Capture License (MITNC-1.1)](LICENSE) (`LicenseRef-MITNC-1.1`). Files adapted from Cida remain under Apache-2.0 (full text in `LICENSES/Apache-2.0.txt`), and third-party components keep their own licenses; see [NOTICE](NOTICE).
