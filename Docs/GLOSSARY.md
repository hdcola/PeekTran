# Glossary (命名规范)

Use these names in UI copy, docs, CHANGELOG and PRs.

| Concept | 中文 (UI) | English | Code |
|---|---|---|---|
| Translation window | 翻译面板 | Translation panel | `SelectionTranslationPanel` |
| ⌥A action | 划词翻译 | Translate selection | `translateSelection` |
| ⌥S action | 截图翻译 | Translate screenshot | `captureText` |
| Double ⌘C action | 连按两次 ⌘C 翻译 | Translate on double ⌘C | `DoubleCopyMonitor` |
| Where translations come from | 翻译后端 | Translation backend | `TextTranslator` |
| OpenAI-compatible service configured by the user (also a shared node) | 自定义 API | Custom API | `OpenAICompatibleTranslator` |
| On-device model backend (HY-MT3 via llama.cpp) | 本地模型 | Local model | `LocalModelTranslator` |
| macOS built-in Translation framework backend (language packs downloaded by the system) | 苹果翻译 | Apple Translation | `AppleTranslationTranslator` |
| A table recognized in a screenshot, translated cell by cell and shown as a grid | 表格翻译 | Table translation | `TableTranslationRunner` |
| Showing the translation while it is produced | 边翻译边显示 | Show translation as it is written | `TextTranslator.translateStreaming` |
| Translating a whole .txt / .md / .docx / .pdf / .epub file and saving the translation beside it | 文档翻译 | Document translation | `DocumentTranslationJob` / `DocumentTranslationRunner` |
| Saving only the translated text of a document | 保存纯译文 | Save Translation | `DocumentOutput.Kind.translation` |
| Saving each paragraph followed by its translation | 保存对照版 | Save Bilingual Version | `DocumentOutput.Kind.bilingual` |
| Translated paragraphs of a document kept on disk so a stopped translation can continue | 文档翻译进度 | Saved progress | `DocumentJobStore` |
| The list of saved progress that was never fully saved, to recover or discard | 未保存的译文 | Unsaved Translations | `DocumentJobStore.listSavedProgress` |
| PDF output that replaces the text on the original pages (needs a model that reads images) | 保持版式 | Keep layout (Beta since 0.8.0; write "Beta" in both languages) | `PDFLayoutTranslationJob` / `PDFLayoutSession` |
| Window showing the original and the Keep layout translation page by page | 左右对照 | Compare Side by Side | `PDFCompare` |
| Side-by-side window for an original PDF and an exported translation chosen from disk | 对照打开两个 PDF | Compare Two PDFs | `PDFFilePair` / `FileCompareController` |
| The other file of the pair, filled in from the same folder by its export name | 自动匹配 | Matched automatically | `PDFPairFinder` / `PDFPairSelection` |
| A rebuilt page of a layout translation with a good part still in the original language | 部分翻译 | Partly translated | `PageReport.isPartial` |
| Model can take a page picture as input | 看图 | Image input (Settings: Model reads images, Test vision) | `VisionSupport` |
| One piece of text on a page that is translated and set as a unit | 文字块 | Text block | `LayoutBlock` |
| Downloadable local models page | 模型库 | Model Library | `ModelLibraryView` |
| One downloadable quantization of a model | 模型版本 | Model variant | `ModelVariant` |
| Sharing this Mac's local model with other devices | 模型共享 | Model Sharing | `ShareNode` |
| A Mac that shares its model (an OpenAI-compatible endpoint) | 共享节点 | Shared node | `ShareServer` / `ShareService` |
| Someone or some device allowed to use the node | 客户端 | Client | `ShareClient` |
| Secret that identifies a client to the node (entered as API Key on the other side) | 令牌 | Token | `ShareClientRegistry` |
| Finding shared nodes on the local network (Bonjour `_peektran._tcp`) | 附近的共享节点 | Nearby shared nodes | `NodeBrowser` |
| Asking a node's owner to approve a device, with a code both sides show | 配对 | Pairing | `PairingCoordinator` / `PairingClient` |
| The 6-digit code both screens show during pairing | 配对码 | Pairing code | `PairingCrypto.code` |
| Own language / other language | 我的语言 / 外语 | My language / Foreign language | `LanguagePreferences` |
| Global key bindings | 快捷键 | Shortcuts | `GlobalShortcut` |
| First-run window | 新手引导（权限 → 翻译后端 → 快捷键） | Onboarding | `OnboardingView` |
| Status-bar icon + popover | 菜单栏 | Menu bar | `MenuBarExtra` |
| Settings tabs | 通用 · 翻译后端 · 模型库 · 模型共享 · 关于 | General · Translation Backend · Model Library · Model Sharing · About | `SettingsTab` |

Rules: there is no main window (menu-bar only); don't use 托盘; say "API Key" not "密钥" in UI; the node's credential is "令牌 / Token", and "撤销 / Revoke" removes it. Pairing: the requester "配对 / Pair", the owner "批准 / Approve" or "拒绝 / Decline".

## French (UI)

System names follow macOS in French: Réglages Système, Confidentialité et sécurité, Accessibilité, Surveillance de l’entrée (Input Monitoring), Enregistrement de l’écran, Réseau local, Ouverture (Login Items), Contenu énoncé (Spoken Content), Voix système, Finder « Afficher dans le Finder », Réglages…, Quitter. Typography: ’ apostrophes, « » quotes, and a no-break space before `: ; ? !` and inside « ».

| English | Français |
|---|---|
| Translation panel | panneau de traduction |
| Translate selection / screenshot | Traduire la sélection / la capture |
| Translation backend | moteur de traduction |
| Custom API | API personnalisée |
| Local model | modèle local |
| Apple Translation | Traduction Apple |
| Model Library / Model Sharing | Bibliothèque de modèles / Partage du modèle |
| Shared node / Client / Token | nœud partagé / client / jeton |
| Pair / Pairing code / Approve / Decline / Revoke | Jumeler / code de jumelage / Approuver / Refuser / Révoquer |
| My language / Foreign language | Ma langue / Langue étrangère |
| Shortcuts / Onboarding | Raccourcis / assistant de démarrage |
| API Key / Keychain | Clé API / trousseau |
| Keep layout (PDF) | Mise en page (PDF) · bêta; in sentences « la mise en page conservée » |
| Compare Side by Side | Comparer côte à côte |
| Compare Two PDFs | Comparer deux PDF |
| Matched automatically / Choose Other File… | Associé automatiquement / Choisir un autre fichier… |
| Save Translation / Save Bilingual Version | Enregistrer la traduction / Enregistrer en bilingue |
