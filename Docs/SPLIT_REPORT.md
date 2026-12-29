# PeekTran 拆分调研报告（基于 OmniVoice main @ dfae722，v0.10.0）

只读调研，未改动任何 OmniVoice 代码。

## a) 技术栈与目录结构

- 纯 Swift，SwiftPM（swift-tools-version 6.2），macOS 26+，菜单栏 App（`LSUIElement`，SwiftUI `MenuBarExtra(.window)` + AppKit 面板）。无 Xcode 工程（仅 `UITests/` 有 xcodeproj + XCUITest）。
- 三个 C shim target：`CAudioCpp`、`CLlamaCpp`、`CSherpaOnnx`，链接 `third_party/` 下**不入库**的 audio.cpp / llama.cpp / sherpa-onnx（`Scripts/setup_third_party.sh` 拉取并 cmake 构建；Package.swift 用 `unsafeFlags` 硬编码路径）。
- 两个 Swift target：`OmniVoiceCore`（无 UI：Providers/Inference/Polish/SelectionTranslation/Persistence(SwiftData)/Audio/Dictation/Settings）与 `OmniVoice`（App 壳：`SelectionTranslation/` `Views/` `Dictation/` `FloatingPanel/` `AppDelegate`）。两个 target 都是 `.swiftLanguageMode(.v5)`。
- 本地化：`Resources/{en,zh-Hans}.lproj/Localizable.strings(+stringsdict)`，术语以 `Docs/GLOSSARY.md` 为准。发布：`Scripts/build_app.sh` / `build_dmg.sh`，自签证书，DMG + Homebrew cask（`Docs/RELEASING.md`、`SIGNING.md`）。
- 数据：设置全在 `UserDefaults`，API Key 在 Keychain，历史记录用 SwiftData（与翻译无关）。

## b) 翻译相关代码清单

**Core（`Sources/OmniVoiceCore/`）**

| 文件 | 职责 | 耦合点 |
|---|---|---|
| `SelectionTranslation/SelectionTranslator.swift`（433 行） | 快捷翻译状态机：phase、分段翻译、取消/代际、系统引擎 `translationTask` 桥接、HY-MT1.5 后端适配（`SelectionModelBackend`，协议 `SelectionModelTranslating`） | `ProviderCatalog`、`ModelDownloadManager`、`LanguagePreferences`、`LanguageCatalog`、`HYMT15ModelPool`；`followRecording` 引擎耦合 `RecordingSession`（拆分时删除） |
| `SelectionTranslation/SelectionTextChunker.swift`、`SelectionLanguageDirection.swift`、`RecognizedTextLayout.swift`、`SpeechVoiceResolver.swift`、`DoubleCopyDetector.swift` | 分段、中外自动方向判定、OCR 版面还原、朗读语音选择、双击 ⌘C 时间窗判定 | 仅依赖 `LanguageCatalog`，基本独立、纯逻辑、有单测 |
| `Inference/HYMT15Translator.swift`（590 行）、`HYMT15ModelPool.swift`、`LlamaGenerationSupport.swift`、`EntityMasker.swift`、`ModelLanguageMapping.swift` | llama.cpp C ABI 进程内跑 HY-MT1.5 1.8B GGUF；提示词、输出清洗、实体遮蔽、模型池引用计数 | 依赖 `CLlamaCpp`；`HYMT15Translator` 内含流式 feed/flush/历史上下文（服务录音，快捷翻译只用无状态 `translateText`），可裁剪 |
| `Inference/ModelDownloadManager.swift`（696 行） | 模型下载：断点/重定向、进度/速度/ETA、SHA256 校验、磁盘空间预检、孤儿临时文件清理、多文件包 | 仅依赖 `ModelVariant`（定义在 `ProviderCatalog.swift`），通用性好 |
| `Providers/ProviderCatalog.swift` | 引擎/模型变体目录（含 HY-MT1.5 Q4_K_M/Q8_0 的 HF URL+sha256、内存估算） | 混有 R2T2/T3PO/sherpa 语音条目，需摘出 HY-MT 部分 |
| `Providers/SystemTranslationProvider.swift`、`HYMT15TranslationProvider.swift`、`ModelTranslationProvider.swift`、`TranslationProvider.swift`、`TranslationCommitEagerness.swift` | 录音用的流式 `TranslationProvider` 协议及实现 | **属转录功能**，PeekTran 不需要（快捷翻译已刻意独立于它们） |
| `Polish/OpenAICompatiblePolisher.swift`、`PolishSettings.swift`、`PolishCredentialStore.swift`、`PolishPromptBuilder.swift`、`PolishOutputGuard.swift` | **自定义 AI 模型 API 的现成实现**：OpenAI 兼容 `chat/completions`、预设（OpenAI/DeepSeek/智谱/Ollama/自定义）、思考模型处理（reasoning_effort、`<think>` 剥离、400 重试）、超时、测试连接、Keychain 存 Key、可注入 transport | 目前用于语音输入润色，提示词是“润色”而非“翻译”；换成翻译提示词即可复用 |
| `Settings/LanguagePreferences.swift`、`Providers/LanguageCatalog.swift`、`Settings/AppLanguage.swift` | 我的语言/外语、语言目录、界面语言 | `LanguagePreferences` 含录音/语音输入的迁移与方向枚举，需瘦身 |

**App 壳（`Sources/OmniVoice/`）**

| 文件 | 职责 | 耦合点 |
|---|---|---|
| `SelectionTranslation/SelectionTranslationController.swift` | 总控：面板、热键、⌥A/⌥S/双击 ⌘C 流程、朗读、权限提示 | `onToggleTranscription`（转录快捷键，删除）；`GlobalShortcutAction` 含 `toggleTranscription` |
| `GlobalHotKey.swift`、`GlobalShortcut.swift`、`ShortcutRecorderView.swift` | Carbon `RegisterEventHotKey` 全局热键、冲突检测、录制 UI、UserDefaults 持久化 | 几乎独立（原自 Cida，Apache-2.0，注意保留署名）；签名常量 `"OMNV"` 要改 |
| `DoubleCopyMonitor.swift` | 双击 ⌘C：`NSEvent` 全局 keyDown 监听，需「输入监控」权限；布局/应用切换处理 | 只依赖 `DoubleCopyDetector` |
| `ScreenTextCapture.swift`（294 行） | ScreenCaptureKit 冻结屏幕 + 全屏框选覆盖层 + Vision OCR | 独立；需「屏幕录制」权限 |
| `SelectedTextReader.swift` | AX 读选区，失败回退模拟 ⌘C 并还原剪贴板（⌥A 用） | 独立；需「辅助功能」权限 |
| `SelectionTranslationPanel.swift`/`View.swift` | 翻译面板（NSPanel + SwiftUI）、双栏、目标语言菜单、朗读 | View 内含 `.translationTask`（系统翻译桥）；用 `SelectionSpeaker`（AVSpeech） |
| `Views/SelectionTranslationSettingsView.swift`、`ShortcutsSettingsSection.swift`、`PermissionsSettingsSection.swift`、`ModelManagementView.swift`（409 行）、`SettingsComponents.swift`、`KeyCap.swift`、`LanguagePickers.swift`、`SettingsView.swift`、`OnboardingView.swift`（635 行）、`MenuBarContentView.swift` | 设置分组表单、快捷键/权限/模型库界面、新手引导、菜单栏弹窗 | 大量引用 `RecordingSession`/`DictationController` 环境对象，需逐个剥离 |
| `Dictation/DictationPolishSettingsView.swift` | API 配置界面（预设、Base URL、模型、Key、超时、测试连接、隐私确认） | 绑定 `DictationController.polish`，需改绑 |

## c) 现有实现与可复用程度

| 能力 | 现状 | 复用度 |
|---|---|---|
| 截屏翻译 | SCScreenshotManager 冻结 + 自绘框选 + Vision OCR（语言取“我的语言/外语”）+ `RecognizedTextLayout` | 高：直接搬，约 300 行 |
| 双击 ⌘C | 全局 keyDown 监听 + `DoubleCopyDetector`，默认关，用户开启时才弹输入监控授权；等 120ms 后读剪贴板且不改剪贴板 | 高：直接搬 |
| 全局快捷键 | Carbon 热键 + 录制 + 冲突检测 + 持久化（“未设置”与“默认”区分） | 高：直接搬；动作枚举替换 |
| 设置界面 | `Form.grouped` + `SettingsFormRow` 等组件，通用/快捷翻译/模型库/关于 tab，Toolbar tab、权限行、导航状态 | 中高：组件可搬，页面要重组 |
| 模型下载 | `ModelDownloadManager` 能力完整、有测试；`ModelManagementView` 提供下载/删除/进度/磁盘警告 | 高：搬 Manager 与 View，目录收缩到翻译模型 |
| API 配置 | OpenAI 兼容客户端 + Keychain + 预设 + 测试连接 + 隐私确认 | 高（后端）/中（UI）：需增加“翻译提示词”与 `TextTranslator` 协议；注意目前提示词写死中文润色，需重写 |
| 本地翻译 | HY-MT1.5 经 llama.cpp 进程内推理，已含 Q4/Q8 目录与校验 | 中：模型与提示词可搬，但 **llama.cpp 构建链是最大负担**（见下） |
| 系统翻译 | Apple `Translation` 框架，只能在 SwiftUI `.translationTask` 中拿 session | 非需求（需求二选一），可作为第三可选后端，成本很低 |

## d) 建议架构与模块划分

**形态**：新仓库，菜单栏 App，保持 SwiftPM 双 target（`PeekTranCore` + `PeekTran`），语言模式沿用 v5。

```
PeekTranCore/
  Translation/   TextTranslator 协议 + TranslationRequest/Result
                 Backends/LocalLlamaTranslator (HY-MT1.5)
                 Backends/OpenAICompatibleTranslator (改自 OpenAICompatiblePolisher)
                 Backends/RemoteSharedTranslator (连接他人共享的节点)
                 BackendRouter（用户二选一 + 共享节点作为第三种“远程”）
  Models/        ModelVariant 目录、ModelDownloadManager
  Selection/     Chunker、LanguageDirection、DoubleCopyDetector、RecognizedTextLayout
  Settings/      LanguagePreferences(瘦身)、AppLanguage、Keychain 存储
  Sharing/       （阶段 3）HTTP 服务、发现、鉴权
PeekTran/
  Capture/ (ScreenTextCapture、SelectedTextReader)
  Hotkeys/ (GlobalHotKey、GlobalShortcut、ShortcutRecorder、DoubleCopyMonitor)
  Panel/   (翻译面板)
  Settings/(通用、翻译后端、快捷键、模型库、共享、关于)
  Onboarding/
```

关键设计：把 `SelectionTranslator` 里“引擎 ID 字符串 + 系统翻译 + HY-MT 后端”改为统一 `TextTranslator` 协议，三种后端（本地模型 / 自定义 API / 远程共享）同一接口，**远程共享节点与“自定义 API”本质都是 OpenAI 兼容端点**，可共用一个客户端。

**可直接搬运**：GlobalHotKey/GlobalShortcut/ShortcutRecorderView、DoubleCopyMonitor+Detector、ScreenTextCapture、SelectedTextReader、SelectionTextChunker、SelectionLanguageDirection、RecognizedTextLayout、ModelDownloadManager（+测试）、OpenAICompatiblePolisher 的传输/思考模型处理/测试连接、Keychain 存储、SettingsComponents/KeyCap、权限行、字符串本地化与 GLOSSARY 流程、构建/签名/DMG 脚本。

**需要改写/新写**：`SelectionTranslator`（去 `RecordingSession`/`followRecording`、重做引擎抽象）；`SelectionTranslationController`（去转录动作）；`ProviderCatalog`（只留 HY-MT 变体）；`HYMT15Translator`（裁掉流式/历史，只留 `translateText`）；翻译提示词（API 后端）；设置页重组、新手引导（三步改为：权限 → 后端二选一 → 快捷键）；术语表（新项目 GLOSSARY）；Package.swift（只链 llama）；菜单栏弹窗。**丢弃**：音频采集、ASR（R2T2/sherpa）、录音会话/SwiftData 历史、语音输入、字幕面板、T3PO。

**最大技术风险**：本地模型沿用 llama.cpp 需自建 cmake 产物（`unsafeFlags` + 本地 rpath，CI 与分发麻烦，包体变大）。可选替代：①继续 llama.cpp（最稳、已验证）；②内置 `llama-server` 子进程，由 App 管理——同时直接免费获得“本地 HTTP + OpenAI 兼容”，对共享功能很有利，但要处理子进程生命周期与签名；③用 MLX/Ollama 做外部依赖（用户门槛高）。

## e) 模型共享方案选项

**共性**：共享方暴露 OpenAI 兼容 `/v1/chat/completions`（+ 一个 `/health`、`/v1/models`），使用方在“自定义 API”里填地址即可，**客户端零新增协议**。

| 方案 | 做法 | 优点 | 风险/成本 |
|---|---|---|---|
| A 内置 HTTP 服务（推荐起步） | App 内嵌轻量 HTTP 服务（NWListener/SwiftNIO/Hummingbird），监听端口，转发给本地 HY-MT；Bearer Token 鉴权 | 与现有 API 配置一致；实现量中等 | macOS 本地网络权限弹窗；防火墙；明文 HTTP 传输 |
| B 子进程 llama-server | 直接托管 llama-server 并加反代鉴权 | 实现最快；OpenAI 兼容现成 | 额外二进制与签名；默认无鉴权需代理；并发/排队不可控 |
| C 局域网发现 | Bonjour（`NWBrowser`/`NWListener` 的 `_peektran._tcp`），列出附近节点，配对码确认后下发 Token | 体验好，免输 IP | 需 `NSLocalNetworkUsageDescription` + `NSBonjourServices`；自签沙箱外无大问题 |
| D 远程（跨网段/公网） | 用户自备 Tailscale/WireGuard/Cloudflare Tunnel，PeekTran 只需“手填地址+Token” | 安全成本转嫁给成熟方案；无需自建 NAT 穿透 | 不自带体验；公网直暴露不可取 |
| E 自建中继/穿透 | 自运营服务器 | 最“开箱即用” | 运营成本、隐私合规，**不建议** |

**鉴权与安全**：默认关闭、显式开启；每个客户端独立 Token（可撤销）；首次配对需共享方确认；速率限制与并发上限（防止占满 GPU）；请求体大小上限；日志不落原文；TLS 方面局域网可选自签证书+指纹固定（成本高），否则只在可信网络使用并明示“明文传输”；绑定网卡可选（仅局域网，不监听 0.0.0.0 的公网接口）。

**主要风险**：①共享方机器负载/内存（模型常驻 1.5–2.5GB）；②Token 泄露=他人白用算力；③明文 HTTP 在不可信 Wi‑Fi 被窃听（翻译文本可能含隐私）；④本地网络权限与自签应用的 Gatekeeper/重新授权问题（OmniVoice 自签 DMG，更新后权限会重置，见 `Docs/SIGNING.md`）；⑤使用方离线/节点睡眠时的失败回退（需“节点不可达→提示或回退本地”）；⑥并发请求下 llama.cpp 单模型串行，需排队。

## f) 分阶段里程碑

1. **M0 脚手架（~1 周）**：新仓库、Package、本地化/GLOSSARY/CHANGELOG/CI 流程、构建脚本；菜单栏壳与设置窗口。
2. **M1 核心体验（~2 周）**：搬入热键/双击 ⌘C/截屏 OCR/翻译面板；先接**自定义 API 后端**（最小依赖，可立刻端到端跑通）；权限引导。
3. **M2 本地模型（~2 周）**：llama.cpp 集成、HY-MT 变体目录、`ModelDownloadManager` + 模型库页；后端二选一设置页与新手引导；DMG 打包签名。→ **可发布 v0.1**
4. **M3 共享（~2–3 周）**：HTTP 服务 + Token 鉴权 + 手填地址使用 → Bonjour 发现与配对 → 限流/并发/日志、节点状态界面。
5. **M4 打磨**：多显示器/剪贴板边界、更多语言、公证与自动更新、可选系统翻译后端。

## g) 需用户决策的问题清单

1. **PeekTran 与 OmniVoice 的关系**：拆出后 OmniVoice 是否删除快捷翻译（共用库？还是各自一份拷贝）？是否把共享部分抽成 Swift Package 双方依赖？
2. **本地推理栈**：继续 llama.cpp 进程内，还是托管 `llama-server` 子进程（更利于共享，但多一个二进制）？
3. **本地模型范围**：只 HY-MT1.5 1.8B（Q4/Q8）？是否支持用户自选 GGUF？是否要支持更大模型？
4. **“二选一”的边界**：共享节点是算作“自定义 API 的一种”，还是第三个独立选项？是否保留系统翻译后端？
5. **共享的使用场景**：仅局域网，还是必须支持远程？远程是否可以要求用户自备 Tailscale 等？
6. **安全等级**：局域网是否接受明文 HTTP+Token？是否要求 TLS/配对码？是否需要按客户端限额？
7. **API 协议**：是否只支持 OpenAI 兼容？是否需要 DeepL/Google 等传统翻译 API？
8. **分发**：沿用自签+DMG+Homebrew，还是这次就做 Developer ID 公证与自动更新？（影响权限是否每次更新重置）
9. **系统/平台**：仍限 macOS 26+（因 Translation/Speech 框架）？去掉系统翻译后能否放宽到 macOS 14/15 以扩大用户面？
10. **功能取舍**：朗读、翻译历史、OCR 版面还原、面板失焦自动隐藏是否保留？要不要保存翻译历史（需 SwiftData）？
11. **界面语言与术语**：中英双语是否保留？是否需要新建 GLOSSARY 与新的快捷键默认值（⌥A/⌥S 沿用？）。
12. **许可**：热键/截屏代码来自 Cida（Apache-2.0），PeekTran 是否开源及选用何种许可，需保留署名与 NOTICE。
13. **项目命名与标识**：Bundle ID、Keychain service、UserDefaults 前缀（现为 `org.hdcola.omnivoice.*`）以及热键签名常量的新命名；是否提供从 OmniVoice 导入设置/API Key 的迁移。
