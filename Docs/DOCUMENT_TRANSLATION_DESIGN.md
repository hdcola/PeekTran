# 文档翻译（Document translation）设计方案

状态：**第一阶段（P1 + P2，txt/Markdown）已实现**（PR #30，已合并）；**P3 docx 已实现**（PR `feature/docx-translation`，见第 9 节）；**P4 PDF（阅读版）已实现**（见第 11 节）；**docx 对照版已做**（第 12 节）；扫描件 OCR 未做。基于 `origin/main @ d06bd01`（0.3.0 之后）。
下文第 1–6 节是原设计，保留；**与主人拍板结果（第 7 节）冲突的地方，以第 7 节和第 8 节为准**。
PR 列表里没有任何与文档翻译相关的进行中工作（#1–#29 全部已合并，最近的是 CI 与 INSTALL 文档）。
主人原话只有"设计增加文档翻译"，格式与交互均未指定，下文先给推荐，再列需要拍板的问题（第 7 节）。

术语按 `Docs/GLOSSARY.md`：新增一行 **文档翻译 / Document translation**（代码名 `DocumentTranslationRunner`），其余沿用"翻译后端 / 本地模型 / 自定义 API / 苹果翻译 / 共享节点 / 翻译面板"。

---

## 0. 现状（设计依据）

| 事实 | 出处 |
|---|---|
| 后端统一接口 `TextTranslator.translate(_:)` / `translateStreaming`，面板不得引用具体后端（AGENTS.md） | `Sources/PeekTranCore/Translation/TextTranslator.swift` |
| 已有分段器：按行/段拆，列表标记当版面原样保留，硬换行文本重新合并，超长段按句切，**每块 ≤ 800 字符** | `Selection/SelectionTextChunker.swift` |
| 已有"逐段翻译 + 代际取消 + 流式回填"的状态机（面向短文本，结果只在内存里） | `Selection/SelectionTranslator.swift` |
| 已有"表格按单元格翻译、批 24 格、失败批保留原文、连续 3 批失败就停、相同文本只译一次"的 runner——文档翻译的容错模式可直接照搬 | `Table/TableTranslationRunner.swift` |
| `EntityMasker`：URL、路径、反引号代码、命令行参数、标识符、文件名换成 `⟦n⟧` 占位符再还原 | `LocalModel/EntityMasker.swift` |
| 本地模型 HY-MT3 1.8B（Q4_K_M 1286 MB / 约 1.7 GB 内存；Q8_0 1820 MB / 约 2.3 GB），`n_ctx = 4096`（提示与输出共用），`maxNewTokens = 1024`，超预算**直接拒绝而不是截断**；所有推理走**一个串行队列**（`llama_context` 不能并发解码）；Metal 全层卸载 | `LocalModel/HYMT3Translator.swift` |
| 自定义 API：`max_tokens = min(字符数×3+256, 8192)`；默认空闲超时 30 s；支持流式；400 重试、思考模型处理 | `Translation/OpenAICompatibleTranslator.swift`、`CustomAPISettings.swift` |
| 共享节点：同一时刻只跑 1 个翻译，最多 8 个排队，超出返回 429；请求体上限 64 KB；排队等待上限 60 s | `Sharing/ShareRequestGate.swift`、`ShareHTTP.swift` |
| 苹果翻译：`TranslationSession(installedSource:target:)`，不弹 UI，语言包缺失时报错并指向设置页；必须知道源语言 | `Translation/AppleTranslationTranslator.swift` |
| 截图翻译已用 Vision（含 macOS 26 的 `RecognizeDocumentsRequest` 表格识别）做 OCR——扫描版 PDF 可复用 | `Capture/ScreenTableRecognizer.swift` |
| 无沙盒：自签名、未公证、没有 entitlements；需要 Screen Recording / Accessibility / Input Monitoring / Local Network | `Scripts/build_app.sh`、`Scripts/Info.plist`、README「Permissions」 |
| 隐私承诺：本地模型/苹果翻译不出本机；自定义 API 只发往用户配置的地址；**翻译历史不保存** | README「Privacy」 |
| 菜单栏 App（`LSUIElement`），没有主窗口；设置/面板是 AppKit 面板 | `Scripts/Info.plist`、GLOSSARY |
| 依赖：只有 llama.cpp（`third_party/`，不入库）；**没有任何第三方 Swift 包** | `Package.swift` |

结论：**翻译引擎层几乎都已具备**（分段、占位符保护、容错 runner、取消）。文档翻译真正新增的是：文件解析/写回、任务持久化（断点续译）、一个能放下进度的窗口、和"整篇文档会被发往云端"的隐私确认。

---

## 1. 用户场景与范围

### 1.1 场景
1. 收到一份外文 README / 论文笔记 / 说明书（`.md` `.txt`），想整篇读中文，现在只能划词一段段译。
2. 收到一份外文 Word 合同/报告（`.docx`），要一份能发给同事的中文版，**格式不能乱**。
3. 收到外文 PDF（论文、手册、扫描件），想先"读懂"，不一定要还原版式。
4. 字幕、网页、epub 等——用户可能会问，但不在近期范围。

### 1.2 格式矩阵与推荐

| 格式 | 解析难度 | 版式保留难度 | 本机可用能力 | 建议 |
|---|---|---|---|---|
| `.txt` | 极低 | 无（只有段落与换行） | 分段器现成 | **第一版** |
| `.md` | 低（块级扫描即可） | 低（结构由标记承载） | 分段器已识别标题/引用/列表；EntityMasker 保护代码与链接 | **第一版** |
| `.docx` | 中（ZIP + `word/document.xml`） | 中高（run 级样式、表格、页眉页脚、批注、修订） | 见 4.1 | **第二阶段** |
| `.pdf`（文字层） | 中（PDFKit 抽文字） | **极高**（PDF 没有"段落"，只有按坐标摆放的字形） | `PDFDocument` / `PDFPage.string` 已核实存在 | 第三阶段，**只承诺"可读的译文"，不承诺还原版式** |
| `.pdf`（扫描件） | 高（需 OCR） | 极高 | Vision 已在用 | 第三阶段末或更后 |
| `.epub` `.html` `.srt` `.pptx` `.xlsx` | — | — | — | 暂不做 |

**第一版做**：`.txt`、`.md`；整篇译完，输出新文件；进度/取消/失败重试/断点续译；三种后端都能用。
**第一版不做**：docx、PDF、批量多文件、文件夹监视、在原文件上原地改写、术语表 UI、翻译记忆跨文档共享。

**理由**：
- 与现状契合：分段器本就是为 Markdown 源文本/硬换行文本写的，几乎零解析风险；能把"任务管理、缓存、续译、进度窗口、隐私确认"这些**每种格式都要用的外壳**先在最简单的格式上验证。
- 价值/风险比：docx 与 PDF 才是用户最痛的，但版式保留做不好会比不做更糟（译文溢出、乱码、丢表格）。先交付可靠的外壳，再逐格式加解析器。
- 若主人认为"没有 PDF 就没价值"，见问题 1/2——可以把 PDF 的"可读译文"（输出 Markdown/HTML，不还原版式）提前，它比还原版式便宜得多。

---

## 2. 交互

### 2.1 入口（均新增，不改现有 ⌥A / ⌥S）
1. **菜单栏**：`MenuBarContentView` 增加"翻译文档…"（Translate document…），打开文件选择面板（`NSOpenPanel`，限定受支持类型）。
2. **拖放**：把文件拖到菜单栏图标上（`NSStatusItem.button` 注册 drag destination），或拖到文档翻译窗口里。无窗口常驻，所以拖到图标是主路径。
3. **Finder**：`Info.plist` 增加 `CFBundleDocumentTypes`（Role: Viewer，类型 `public.plain-text`、`net.daringfireball.markdown`，之后加 docx/pdf），这样右键 → "打开方式 → PeekTran"、以及把文件拖到 Dock/应用图标都可用。`LSUIElement` 应用仍能响应 `application(_:open:)`。**Finder 服务（Services 菜单）列为可选**，收益小于成本。
4. **快捷键**：不给默认值（⌥ 组合已被占用的风险文档里反复出现，见 0.3.0 CHANGELOG）；在 Settings → General → Shortcuts 里加一行"翻译文档"，用户可自行绑定，行为同菜单项。
5. **不做**：自动监视文件夹、浏览器扩展。

### 2.2 文档翻译窗口（新 AppKit 面板/窗口，不复用翻译面板）
翻译面板是"一段原文 + 一段译文"的形态，装不下长任务，所以另开一个小窗口（可同时存在多个任务，第一版限制同时只**运行** 1 个，其余排队）：

```
┌ 文档翻译 ─────────────────────────────────┐
│ report.md              English → 简体中文   │
│ 后端：本地模型（HY-MT3 Q4_K_M）  ⓘ 不会联网  │
│ ███████████░░░░░░░  63%   段 128 / 203       │
│ 已用 3:12 · 预计还需约 2 分钟（估计）         │
│ ⚠ 2 段失败（点此查看）                       │
│ [ 取消 ]   [ 暂停 ]   [ 预览译文 ]            │
└─────────────────────────────────────────────┘
```

- **进度**：按"段数"算（比字符数更稳定）；预计剩余时间用最近 20 段的滑动平均，并标注"估计"。
- **取消**：取消当前任务；已完成的段落已落盘，窗口提示"保留进度，下次可继续"或"丢弃进度"。取消要真正中断本地推理（现有 `translateStreaming` 约定：取消调用 Task 即停止，推理线程每个 token 检查取消标志）。
- **暂停/继续**：本质是取消 + 保留进度 + 再次启动，复用续译机制，不另造状态。
- **错误**：沿用 `TranslationError.message`。分三级：①单段失败 → 该段保留原文并标橙（与表格翻译一致），任务继续；②连续 3 段失败（仿 `maximumConsecutiveFailures`）→ 暂停任务并显示原因 + "重试 / 换后端 / 导出已译部分"；③开始前就失败（未配置、模型未下载、苹果语言包缺失）→ 不创建任务，直接给出设置页入口。
- **结果呈现**：完成后窗口显示"打开译文 / 在 Finder 中显示 / 复制路径"；"预览译文"用只读的双栏（原文/译文按段对齐，点段落可单段重译）——第一版预览可以只做单栏译文，双栏列为第二阶段。
- **导出**：
  - 默认写在源文件旁：`report.zh-Hans.md`（语言码取目标语言；重名则加序号，**绝不覆盖**）。若源目录不可写，弹出保存面板。
  - 选项"对照版"：原文段与译文段交替（`.md`/`.txt` 都能做），默认关。
  - 第一版不提供"导出为其他格式"（译 md 输出 md）。
- **本地化**：新 UI 英文原文作 key，补 `zh-Hans.lproj/Localizable.strings`（AGENTS.md）。

### 2.3 与现有功能的关系
- 文档翻译用的是**设置里已选的后端**（"同一时刻只用一个"的既有设计不变），不在窗口里另选，只显示当前后端与"是否联网"。
- 语言方向：整篇文档只做一次语言检测（取前若干段的多数票，复用 `SelectionLanguageDirection`），之后固定方向——**不要逐段自动判方向**（逐段判会在中英混排文档里来回翻转）。窗口里允许手改源/目标语言。

---

## 3. 总体架构

```
PeekTranCore (UI-free, 可单测)
  Document/
    DocumentFormat.swift        // enum: txt, markdown, (docx, pdf 后续)；按 UTType/扩展名识别
    DocumentParser protocol     // parse(Data/URL) -> DocumentModel ; DocumentWriter: write(model, translations) -> Data
    DocumentModel.swift         // [Segment]：id, kind(.text/.verbatim), sourceText, 结构位置（用于写回）
    MarkdownParser.swift / PlainTextParser.swift
    DocumentSegmenter.swift     // 在 SelectionTextChunker 之上：按预算打包 + 上下文窗口
    DocumentTranslationRunner.swift  // 调度：并发度、重试、失败策略、取消、进度回调（仿 TableTranslationRunner）
    DocumentJobStore.swift      // 任务/缓存持久化与续译
    DocumentGlossary.swift      // 术语一致性（见 4.4）
PeekTran (App 壳)
  Document/DocumentTranslationWindow.swift, DocumentTranslationController.swift, 菜单项、拖放、openFiles
```

- 后端永远只通过 `TextTranslator`（AGENTS.md 硬规定）；`DocumentTranslationRunner` 接收 `TextTranslator`，不知道具体后端。
- 能力差异（并发度、单请求上限、是否联网）用一个**小的能力描述**暴露，而不是 `if backend == …`：给 `TranslationBackendKind` 加 `documentProfile`（`maxCharactersPerRequest`、`maxConcurrency`、`sendsTextOffDevice`、`supportsContextPrefix`），文档层只读这个 profile。共享节点也是"自定义 API"，其 profile 在 Base URL 命中私网/共享节点预设时把并发降为 1。

---

## 4. 技术设计

### 4.1 解析与版式保留

**统一原则**：**结构不交给模型**。模型只看到"一段纯文本"，结构由解析器持有、翻译后原位写回——与表格翻译"每个单元格独立请求，结构不依赖后端"同一思路，对小模型最稳。

**Markdown / txt（第一版）**
- 块级扫描，不引入 Markdown 库：
  - YAML front matter：默认原样保留（可选择只译 `title`/`description`，第一版不译）。
  - 围栏代码块 ``` / ~~~、缩进代码块、HTML 块、分隔线：`verbatim`，不送模型。
  - 标题 `#`、引用 `>`、列表标记：标记作 `verbatim` 前缀（分段器已这样处理列表标记），正文送模型。
  - 表格（`| a | b |`）：按单元格翻译，复用表格 runner 的"不依赖后端回写结构"做法；分隔行 `---|---` 原样保留。
  - 行内：`` `code` ``、URL、路径由 `EntityMasker` 换占位符；链接 `[文本](url)` 与图片 `![alt](url)` 只译文本/alt，url 遮蔽；脚注/引用式链接定义原样保留。
- 译后校验：占位符个数/顺序是否完整还原，不完整则该段退回"整段原文 + 标橙"或带更强提示重试一次。
- 硬换行：沿用 `logicalLines` 的合并规则（译文不再硬换行）。

**docx（第二阶段，设计到可开工的程度）**
- `.docx` 是 ZIP，正文 `word/document.xml`，另有 `header*.xml`、`footer*.xml`、`footnotes.xml`、`comments.xml`。
- **推荐方案：在 OOXML 层改**，不走 `NSAttributedString`。理由：`NSAttributedString` 的 `.officeOpenXML` 文档类型确实存在（AppKit，macOS 10.5 起），但 Apple 工程师在论坛上说该格式未正式文档化且"仅维护"，第三方实现也说只支持属性子集，表格/修订/页眉页脚等保真度**没有官方依据、需自己测**——拿它做"读→译→写"会丢样式。
- OOXML 做法：遍历 `<w:p>` 段落，把同一段内多个 `<w:r>` run 的文字拼成一句送译，译完按"原 run 长度比例或标点边界"回填到原 run（保留首个 run 的 `rPr` 样式；加粗/斜体等行内样式在跨 run 的句子上会被合并到第一个 run——**这是已知损失，需在文档里说明**）。表格、列表编号、图片、页眉页脚、脚注逐元素访问，修订（`w:ins/w:del`）与批注第一版跳过或原样保留。
- ZIP 读写：Foundation 没有公开的 ZIP API。选项：①加 `ZIPFoundation`（MIT，唯一一个第三方 Swift 包）；②调用系统 `/usr/bin/ditto` 或 `/usr/bin/unzip`/`zip` 子进程（零依赖，应用未沙盒所以可行，但要小心路径/参数注入与不信任的压缩包——**docx 是不受信任输入**，要防 zip 炸弹与路径穿越）。见问题 5。
- 译文长度膨胀会改变分页，**不承诺**页数一致。

**PDF（第三阶段）**
- PDFKit 的 `PDFDocument`、`PDFPage.string`、`PDFSelection`（含 `attributedString`）可取得文字层及位置；PDF 内部没有段落概念，需要按 `selection(for: rect)` 与行距聚类重建段落——**这里是主要风险**，多栏、页眉页脚、脚注、公式都会错。
- 第一档承诺：抽文字 → 重建段落 → 翻译 → 输出 **Markdown/HTML 阅读版**（带页码锚点），不还原版式。
- 第二档（可选，更晚）：在原 PDF 上用 `PDFAnnotation`/覆盖层叠加译文——会遮挡原文、字号难配，价值存疑，需先做原型再决定。
- 扫描件：逐页渲染 → Vision 文字识别（已在截图翻译里使用）→ 同上；速度主要由 OCR 决定，需实测。

### 4.2 长文分段与上下文

- **预算**由 `documentProfile` 决定，而不是一刀切 800 字符：
  - 本地模型：保持 ≤ 800 字符/段（4096 上下文由提示与输出共用，且超预算直接拒绝）。**不要**为了"更多上下文"把段放大。
  - 自定义 API（云端大模型）：可以放大到 2–4 k 字符/段，并附上"前一段原文+译文"作上下文前缀；是否这样做受 `max_tokens = min(字符×3+256, 8192)` 约束，实现时复核。
  - 苹果翻译：整串进整串出，段不宜过长；批量 API 见下。
- **上下文前缀**（仅 `supportsContextPrefix` 的后端）：把上一段译文放入提示，用来保证代词/语气连续；**对 HY-MT3 不做**——模型卡建议的是"裸指令、无 system prompt"（代码注释里记录了加 system prompt 会让 1.8B 模型翻译提示本身），任何额外上下文都有污染风险，需先在 P0 实验验证再决定。
- **相同段只译一次**（表格 runner 已有）：页眉页脚、重复标题、"Yes/No" 之类。
- 长段切句沿用 `NLTokenizer(.sentence)`；单句超限硬切。

### 4.3 各后端的限制与速度

| 后端 | 单请求限制 | 并发 | 速度依据 |
|---|---|---|---|
| 本地模型 | `n_ctx` 4096（提示+输出），`maxNewTokens` 1024，超预算拒绝；段 ≤ 800 字符 | **1**（串行队列，`llama_context` 不能并发解码）；想要 2 路只能再加载一份模型（+≈1.7–2.3 GB），不值得 | **未实测，仓库内没有任何 tokens/s 数据**。仅作数量级推断（不是测量）：1.8B 模型的解码主要受内存带宽限制，上限约等于"带宽 ÷ 权重大小"，例如 100 GB/s 带宽、Q4_K_M 约 1.3 GB → 理论上限约 75 tok/s，实际通常只有一半左右，即**约 30–60 tok/s 量级**；外加每段的提示预填。按此，1 万英文词（译成中文约 1.5–2 万 token 输出）约 **5–10 分钟**，Q8_0 更慢。必须在阶段 0 在目标机器上实测后才能对外写"预计时间" |
| 自定义 API | `max_tokens` 上限 8192；默认空闲超时 30 s（长段/思考模型可能不够，文档任务应使超时按段长放宽）；服务商 RPM/TPM 限制各异 | 默认 **2**，用户可调到 4；遇 429 指数退避并自动降到 1 | 取决于服务商，未实测；云端模型一般显著快于本地，但长文要考虑费用（见下） |
| 共享节点（自定义 API 预设） | 请求体 ≤ 64 KB；节点上 `maxActive=1`、排队 ≤ 8、等待 ≤ 60 s，超出 429 | **1**（再多只会吃 429） | 同"本地模型"的速度，加局域网往返 |
| 苹果翻译 | 整串进整串出，无流式；需要明确源语言；语言包要预先装好 | 可用批量接口：`TranslationSession.translations(from:)` 接收 `Request` 数组，用 `clientIdentifier` 对应结果（Apple 文档核实，注意论坛有"状态显示 installed 但批量调用仍报 offline models not available"的反馈，需容错） | 未实测；不流式，进度按批/段更新 |

要点：
- 文档任务比划词任务**更需要**对"忙/超时/429"的耐心；因此文档 runner 自带重试与退避，不修改现有后端的行为。
- 云端后端**成本提示**：开始前按字符数粗估 token 并显示"约 N 万字符"，大文档（如 > 20 万字符）二次确认。
- 失败策略沿用表格 runner：段内失败保留原文、连续 3 段失败暂停。

### 4.4 术语一致性
- 第一版：**文档内一致性靠 3 件事**：①相同源段只译一次（缓存）；②专有名词/代码标识符由 `EntityMasker` 保护（不译）；③可选"术语表"文本文件（每行 `源词 = 译词`）：对自定义 API 注入到 system prompt（现有"额外指令"上限 500 字符，需为文档任务放宽或改为只注入出现在本段中的词条）；对本地模型**需先确认 HY-MT3 模型卡是否定义了术语干预的提示模板**（我没有核实，P0 查），若没有就只能用"译后按术语表做受控替换"，并接受误替换风险。
- 不做：自动从全文抽取术语并回头统一（需要两遍模型调用，收益不确定）。

### 4.5 缓存与断点续译
- 任务目录：`~/Library/Application Support/org.hdcola.peektran/DocumentJobs/<jobID>/`，内容：`manifest.json`（源文件路径、大小、mtime、内容哈希、格式、语言方向、后端 id、模型版本、段数、选项）+ `segments.jsonl`（每段：id、源文本哈希、译文、状态 ok/failed/skipped）。
- **缓存键** = SHA-256(源段文本 + 源/目标语言 + 后端种类 + 模型变体/API model 名 + 术语表版本 + 提示模板版本)。换后端/换模型/改术语表 → 自动失效，不会拿旧后端的译文冒充。
- **续译**：重新打开同一文件（路径+内容哈希匹配）→ 提示"上次译到 63%，继续？"。源文件被改过 → 按段哈希只重译变化段。
- **清理**：完成并导出后默认删除任务目录（与"不保存翻译历史"一致），保留策略见问题 3；"取消并保留进度"才留下。崩溃退出也留着，下次启动时提示或 7 天后清理。
- 落盘节奏：每完成 N 段或每 5 s 追加写一次（追加式 jsonl，崩溃只丢最后几段）。

### 4.6 并发
- 并发度来自 `documentProfile`（见 4.3）；runner 用有界并发（`TaskGroup` 控制窗口），结果按段 id 有序回写，不依赖完成顺序。
- 与现有翻译共享同一后端：**划词/截图翻译优先于文档任务**。本地模型是串行队列，文档任务在段与段之间让出——实现为"文档 runner 每段开始前检查是否有交互式翻译正在等"，有则等它先完成。避免用户划词翻译被一篇 1 万词文档卡住。
- 同一时刻只运行 1 个文档任务（本地资源有限）；多个任务排队。

### 4.7 隐私
- 本地模型 / 苹果翻译：文档内容**不离开本机**；任务缓存写在本机（见 4.5）。
- 自定义 API：**整篇文档会发往用户配置的服务**，量级远大于划词。因此：
  - 开始前**每个任务**显示一次确认："此文档将发送至 {Base URL 主机名}，约 N 字符"，可勾选"对该服务不再询问"（以 Base URL 主机为粒度记住）。本机/私网地址（Ollama、共享节点）仍显示但标"不出本地网络"。
  - 窗口里始终显示"联网/不联网"标记。
- 缓存与日志：不记录文档正文到日志（沿用现有日志约定，P1 加测试断言）；任务目录权限 `0700`。
- 与"翻译历史不保存"的关系：断点续译天然要落盘，是对该承诺的一个**有意例外**，需在 README Privacy 与 CHANGELOG 写明（问题 3）。

### 4.8 沙盒 / 签名 / 权限
- 应用**未沙盒**（无 entitlements，自签名），读写用户选择或拖入的文件无需新 entitlement。若将来走 App Store/沙盒化，需要 `com.apple.security.files.user-selected.read-write`（Apple 文档：对 Open/Save 面板选中的文件读写；论坛中 Apple 技术支持称拖放同样获得 sandbox extension；跨启动保留访问要用 security-scoped bookmark）。设计里文件访问集中在一个 `DocumentFileAccess` 小层，沙盒化时只改这里。
- **新增权限：无**。不需要新的隐私权限（不涉及屏幕录制/辅助功能）。苹果翻译与现有一样靠系统语言包。
- 签名：新增 `CFBundleDocumentTypes` 不影响签名；自签名/未公证状态不变；`Scripts/verify_package.sh` 增加"Info.plist 含文档类型"的检查。
- docx 是不受信任输入：解压到临时目录前校验路径（拒绝 `..`/绝对路径）、限制解压总大小与文件数。
- 若用子进程调 `unzip`/`zip`：用绝对路径 `/usr/bin/…`，参数用数组而非 shell 拼接。

### 4.9 新增依赖
- 阶段 1：**无**。
- 阶段 2（docx）：ZIP 读写——`ZIPFoundation`（MIT，需在 `NOTICE` 登记）**或** 系统 `ditto/unzip/zip` 子进程（零依赖）。推荐后者先行，理由：保持"无第三方 Swift 包"、未沙盒可行；缺点是子进程管理与错误处理稍多。见问题 5。XML 用 Foundation 自带 `XMLParser`/`XMLDocument`（macOS 可用）。
- 阶段 3（PDF）：PDFKit、Vision 均为系统框架，无新增依赖。
- 如需 Markdown 完整语法树（嵌套列表等）再评估 `swift-markdown`（Apache-2.0）；第一版的块扫描足够。

---

## 5. 分阶段实施计划与验证

每个阶段 = 一个 `feature/…` 分支 + 一个 PR；提交前 `swift build && swift test`（AGENTS.md）；用户可见变更写入 `CHANGELOG.md`，措辞按 GLOSSARY；GLOSSARY 增行；中英文本地化同步。

| 阶段 | 内容 | 验证 |
|---|---|---|
| **P0 摸底（不进主线，产出报告）** | ① 在 8 GB 与 16 GB+ 的 Apple Silicon 上实测 HY-MT3 Q4_K_M/Q8_0 的 tokens/s 与首 token 延迟（1 万词英文样本）；② 查 HY-MT3 模型卡是否有术语干预/上下文提示模板；③ 抽 20 份真实 md/docx/pdf 样本看解析难点；④ 验证"AppKit officeOpenXML 读写"与"OOXML 手改"在样本上的保真度差异 | 产出 `Docs/` 下的实测数据表；这些数字回填第 4.3 节，并决定 PDF/docx 的取舍 |
| **P1 引擎 + txt/md（Core，无 UI）** | `DocumentParser`/`Writer`（txt、md）、`DocumentSegmenter`、`DocumentTranslationRunner`（并发、重试、失败策略、取消）、`DocumentJobStore`、`documentProfile` | 单测（可用 fake `TextTranslator`）：①md 往返——不翻译时输出与输入逐字节相同；②代码块/front matter/链接 URL 零改动；③占位符丢失 → 该段退回原文；④取消后进度正确落盘，续译只重译未完成段；⑤缓存键随后端/模型/术语表变化而失效；⑥连续失败熔断；⑦并发下结果顺序正确；⑧日志不含正文。集成测试沿用 `LocalModelIntegrationTests` 的做法（有模型才跑） |
| **P2 UI 与入口** | 菜单项、拖到图标、`CFBundleDocumentTypes` + `application(_:open:)`、文档翻译窗口、进度/取消/暂停/错误、导出命名规则、云端确认对话框、快捷键行、本地化、README/CHANGELOG/GLOSSARY/What's New | 手动清单（在 `Docs/` 或 PR 里列出）：三后端各跑一遍；拖放/Finder 打开方式/菜单三种入口；取消、杀进程后续译；目标目录只读；重名不覆盖；断网时云端后端的报错；划词翻译在文档任务运行期间仍及时响应；`Scripts/verify_package.sh` 与 `test_install.sh` 通过；VoiceOver 可读进度 |
| **P3 docx** | ZIP 读写（按问题 5 的选择）、OOXML 段落/run 回填、表格与页眉页脚、不受信任输入防护 | 单测：往返不翻译时 XML 语义不变；run 样式回填；恶意 zip（路径穿越、zip 炸弹）被拒；手动：用 Word/Pages 打开输出文件无"已损坏"提示；样本对比表（保留/丢失了什么）写入文档 |
| **P4 PDF（阅读版）** | PDFKit 抽取 + 段落重建 + 输出 Markdown/HTML；扫描件走 Vision | 样本集上人工打分（段落正确率、页眉页脚去除率）；明确列出已知失败类型（多栏、公式）；性能：N 页文档内存/耗时曲线 |
| **P5 打磨** | 双栏对照预览、单段重译、术语表 UI、批量文件、（可选）PDF 覆盖层原型 | 视 P2–P4 的使用反馈再定 |

---

## 6. 风险

| 风险 | 缓解 |
|---|---|
| 小模型在长文上漏译/改写/合并段落 | 逐段独立请求（结构不依赖模型），占位符校验，失败段标橙可重译 |
| 本地模型太慢，用户以为卡死 | 实测数据 + "估计"进度 + 可暂停；首版文案明确"大文档建议用 API/共享节点" |
| 云端泄露整篇文档 | 每任务确认、始终显示联网标记、主机粒度记忆 |
| docx/PDF 版式预期过高 | 文档与 UI 如实写明"保留/不保留"清单；PDF 只承诺阅读版 |
| 文档任务拖慢交互式翻译 | 交互优先让出（4.6） |
| 缓存违背"不保存历史"承诺 | 默认完成即删，仅中断时保留；README 说明（问题 3） |

---

## 7. 主人已拍板的决定

| # | 问题 | 决定 |
|---|---|---|
| 1 | 第一版格式 | 只做 `.txt` 和 `.md`；不做 docx 和 PDF |
| 2 | PDF 预期 | 以后做**带页码的中文阅读版**，不还原排版 |
| 3 | 翻译进度是否存盘 | 存盘；**导出后删除，中断或崩溃保留 7 天**；README「不保存翻译历史」的说法已改清楚 |
| 4 | 云端 API 翻整篇文档前是否提醒 | **每个任务提醒一次**，可对该服务关闭（按服务主机名记住） |
| 5 | docx 解压方式（以后阶段） | 系统 `unzip`/`zip` |
| 6 | 输出位置与命名 | 原文件旁 `原名.zh-Hans.md`，重名加序号，不覆盖；**对照版默认关** |
| 7 | 本地模型速度 | 未实测前，界面**只显示进度，不显示预计时间**（原设计里窗口草图的“预计还需约 2 分钟”因此取消） |

## 8. 实现状态（第一阶段）

对照第 5 节的阶段表：

| 阶段 | 状态 | 说明 |
|---|---|---|
| P0 摸底（速度实测等） | **未做** | 需要在真机上跑本地模型；见问题 7，决定是先不显示时间 |
| P1 引擎 + txt/md | **已做** | `Sources/PeekTranCore/Document/`：`DocumentModel`、`DocumentParser`、`DocumentAssembler`、`DocumentSegmentTranslator`、`DocumentTranslationRunner`、`DocumentJobStore`、`DocumentOutput`、`DocumentPrivacy`、`DocumentTranslationJob`；测试 `Tests/PeekTranCoreTests/DocumentTranslationTests.swift` |
| P2 UI 与入口 | **已做（部分）** | 菜单栏「翻译文档…」、文档翻译窗口（选文件/拖进窗口）、Finder「打开方式」（`CFBundleDocumentTypes` + `application(_:open:)`）、进度/停止/继续/放弃进度/重试失败段、云端确认、另存为兜底、中英文本地化、README/CHANGELOG/GLOSSARY |
| P3 docx | **已做** | 见第 9 节 |
| P4 PDF（阅读版） | **已做**（文字层；扫描件只提示） | 见第 11 节 |
| P5 打磨 | 未做 | — |

与原设计的差异（实现时的取舍）：
- **拖到菜单栏图标上**没做（`MenuBarExtra` 的图标没有现成的拖放目标，需要另写 `NSStatusItem`）；用菜单、拖进窗口、Finder 打开方式代替。
- **快捷键行**没做（原设计里“可选”）。
- **`documentProfile` 简化为** `TranslationBackendConfiguration` 上的两个只读属性（`documentDestination`、`documentMaxConcurrency`）加 `documentBackendIdentity`；云端 API 并发 2，其余（本地模型、共享节点/本机/私网 API、苹果翻译）并发 1。苹果翻译暂未用批量接口。
- **上下文前缀、术语表**没做（P0 要先确认 HY-MT3 模型卡是否有术语干预模板）。
- **缓存**按“段文本 + 语言 + 后端/模型”的哈希存 `translations.jsonl`，文件夹名取“全文哈希 + 语言 + 后端”；换后端/模型不会复用。
- 任务**不单独做暂停按钮**：停止即保留进度，“继续”就是重新开始，已存的段不重译。
- **导出后删除**：全部段成功才删；有失败段时先写出文件（失败段保留原文）并保留进度，“重试失败段”会覆盖该文件，成功后再删。
- 划词/截图翻译优先：文档任务每段开始前，若交互式翻译正在进行就等它。
- Markdown 已知限制：同一段的硬换行会合并成一行；段内强制换行（行尾两个空格/反斜杠）不保留；以 `<` 开头的 HTML 块原样复制不翻译；译文里丢失链接或代码片段的段落重试一次，仍不行就保留原文。

## 附：资料来源（框架能力已核实）
- Translation 框架批量接口：`TranslationSession.translations(from:)`、`TranslationSession.Request`（`clientIdentifier`）——https://developer.apple.com/documentation/translation/translationsession/translations(from:) 、https://developer.apple.com/documentation/translation/translationsession/request
- `NSOfficeOpenXMLTextDocumentType`（AppKit）——https://developer.apple.com/documentation/appkit/nsofficeopenxmltextdocumenttype ；论坛中 Apple 工程师关于该格式"未正式文档化、仅维护"的说法：https://developer.apple.com/forums/thread/832991
- PDFKit：`PDFPage.string`、`PDFPage.selection(for:)`、`PDFSelection.attributedString`——https://developer.apple.com/documentation/pdfkit/pdfpage 、https://developer.apple.com/documentation/pdfkit/pdfselection
- 沙盒文件访问：`com.apple.security.files.user-selected.read-write`——https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.files.user-selected.read-write ；Accessing files from the macOS App Sandbox——https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox
- 未能核实/未实测（文中已标注）：HY-MT3 在 Apple Silicon 上的 tokens/s、HY-MT3 的术语干预提示模板、AppKit docx 读写的保真度、`TranslationSession` 批量接口在长文上的吞吐。

## 9. docx 实现（P3）

代码：`Sources/PeekTranCore/Document/` 下 `ZipArchive`、`SystemProcess`、`DocxPackage`；`DocumentTranslationJob` 对 `.docx` 走 `DocxPackage`；测试 `Tests/PeekTranCoreTests/DocxTests.swift`，真实后端的验证见 `LiveAPIDocxTests`（`LiveAPIDocumentTests.swift`）。

**做法**
- 在 OOXML 层改，不用 `NSAttributedString`；ZIP 用系统 `/usr/bin/unzip`、`/usr/bin/zip`（问题 5 的决定），不加依赖，XML 用 `XMLDocument`。
- 读：自己解析 ZIP 中央目录（不依赖 `unzip -Z` 的展示格式，它随 Word/python-docx/textutil/Info-ZIP 而不同）并校验每一条，无法理解的条目拒绝而不是跳过 → 由 `[Content_Types].xml` 找到正文、页眉、页脚、脚注、尾注 → 逐个 `unzip -p` 读出（单个部件上限 32 MB）。**不整包解压到磁盘。**
- 写：把改过的部件写进临时目录，复制原 docx，用 `zip -X` 把这几个部件换进副本；其余条目（图片、样式、批注……）一字节不动。输出走 `DocumentOutput.writeBeside`（原文件旁 `name.zh-Hans.docx`，重名加序号，不覆盖）。
- 切分：以段落 `w:p` 为单位（表格、文本框里的段落也各自处理）。同一段里相邻 run 的 `w:t` 连成一个**翻译单元**；遇到制表符、换行、图片、域、修订删除、`fldSimple` 等就断开。每个单元一个段落（`DocumentSegment`），进度存盘、去重、重试、失败计数都沿用文本格式的 runner。
- 回填：译文放进单元里第一个 `w:t`，同单元其余 `w:t` 清空；run 属性、段落属性、书签、批注范围、域代码等都不动。首尾空白保留，必要时加 `xml:space="preserve"`；XML 不允许的控制字符去掉。
- 超链接：只含一段纯文本的超链接留在句子里。整句以 `See [the project page](link-1) for details.` 发送，后端按自己的语序保留链接；回填时链接文字放回对应的 `w:hyperlink`，前后文字放回原来的 run（沿用第一阶段"整段先试，失败再切开"的做法）。后端丢了链接时，整句放进第一个文字 run，链接保留原目标与原文字。
- 短格子、单个字母、回显：沿用第一阶段的处理（单字母不发送；小写单词回显/解释时换大写、表格单元格形式重试；仍不行计入失败段）。大写开头的长单词（如 "Confidential"）原样返回时三种问法都问一遍才信是专有名词。

**对照版**：最初没做（理由：译文放在原段落旁会改变版式与分页），现已做，见第 12 节。

**不受信任输入**
| 风险 | 处理 |
|---|---|
| 路径穿越、绝对路径、反斜杠、控制字符、`//` | 条目名校验，任何一条不合格则整个文件拒绝（`DocumentError.unsafeDocument`）；也因为从不整包解压，名字不会变成磁盘路径 |
| 符号链接条目 | 拒绝 |
| 条目过多 / 声明的总大小过大 | 超过 10 000 条或声明 512 MB 拒绝 |
| 压缩炸弹 | 文件上限 50 MB；单个部件声明大小与实际读出都不超过 32 MB（读取中途超过就终止子进程）；子进程有超时 |
| XML 实体/外部实体 | 含 `<!DOCTYPE` 或 `<!ENTITY` 的部件拒绝 |
| 条目名当成 `unzip` 通配符 | 读取前转义 `[ ] * ? \\` |
| 重名条目、ZIP64 | 拒绝 |
| 加密/损坏/非 zip | 分别提示：有密码（含 OLE 容器/旧 .doc）、"不是可读取的 Word 文件"；不再显示"当作文本读取" |

**保留 / 丢失清单**
| 内容 | 结果 |
|---|---|
| 段落样式、编号、表格结构、图片、页眉页脚、脚注尾注、分节、书签、批注范围 | 保留 |
| 单个 run 的字体/加粗/斜体/颜色 | 保留 |
| 一句话里多个 run 的不同格式（句中加粗某个词） | **合并成第一个 run 的格式**（已知损失） |
| 超链接 | 保留目标；链接文字单独回填 |
| 批注内容、修订里被删除的文字、域代码、目录页码、图表/SmartArt/非文本框形状里的文字、文档属性 | 不翻译，原样保留 |
| 分页 | 不承诺一致（译文长度不同） |

**验证**：单测覆盖单元切分、往返、字节级保留其他条目、链接回填与丢链接、恶意 zip（`../`、绝对路径、反斜杠、符号链接、声明过大、条目过多、实际过大、DTD）、`Job` 写到原文件旁且不覆盖。真实 qwen（样本含表格短格子、单字母、带链接的句子、页眉、脚注）5 次全部 0 失败；用系统 `textutil` 读取输出确认文件可打开。未能在本机用 Word/Pages 打开核对版式，列入功能测试清单。

## 10. 翻译窗口流程改进（在 P1–P3 之上）

主人的三项改动，取代第 7 节里的相关决定（第 6 项"输出位置与命名"的`.zh-Hans.md`、对照版默认关、导出后删除进度）。

**1. 先开窗口，再开始**：菜单栏「翻译文档…」只打开窗口（拖放区 + 「选择文件…」）。拖入、选择、Finder「打开方式」都只是**载入**文件（`DocumentTranslationJob` 读文件、识别语言，不翻译、不写文件），窗口显示文件名、方向、段数，点「开始翻译」才开始；云端确认也挪到这一步。

**2. 窗口里选方向**：源语言默认自动识别（也可手选），目标语言可选；只影响这一份文档，不改设置里的语言。默认目标（`DocumentLanguages.defaultTarget`）：外语文档 → 用户的语言；用户语言写的文档 → 上次文档翻译用的语言（`UserDefaults` 键 `org.hdcola.peektran.document.lastTarget`，开始翻译时写入），第一次是英语；用户语言本身是英语时退到设置里的第二语言。源=目标时「开始翻译」不可点并提示。输出名跟目标语言：`说明.en.md`、`说明.zh-Hans.md`、`说明.zh-Hant.md`，其余语言取语言主码（`en-US` → `en`）。进度存盘的键本来就含源/目标语言，所以换目标语言不会沿用别的方向的译文；换回去时能找到那个方向的进度。

**3. 译完不自动写，两个保存按钮**：`Phase` 为 `idle`（已载入）/`translating`/`translated(failed:)`/`stopped`/`failed`，不再有"已写入"的阶段；已保存的文件记在 `saved[kind]`。
- 「保存纯译文」「保存对照版」始终都能点，互不影响，也不重新翻译（对照版由同一份译文和原文段落组成）。对照版名 `说明.en.对照.md`（英文界面 `.bilingual`）；重名加序号，不覆盖纯译文、对照版和原文件；原文件夹不可写时抛 `cannotWrite`，界面弹存储面板（`export(_:to:)`）。docx 的对照版见第 12 节。
- **未保存就离开要提醒**：关窗口、换文件时，翻译在跑或有未保存的译文，先问（取消 / 关闭）；进度保留 7 天。
- **进度存盘逻辑**：保存**不再**删除进度。离开文档（`finish()`：关窗口或换文件）时，若已保存过、没有失败段且全部译完，才删除；其他情况保留到 7 天（`purgeExpired`）。再次放入同一个文件（同方向、同后端）：进度齐全时直接处于 `translated`，可不重新翻译而保存；不齐全时显示"已有 N 段"，点开始会继续。重试失败段会清掉"已保存"标记（文件内容已过时，再保存得到新序号的文件）。
- README 隐私说明、CHANGELOG、中英文文案同步。

**没做**：窗口里不列历史/恢复未保存的文档列表（靠"再次放入同一文件"）；退出 App 时不额外提醒未保存的译文（进度仍保留 7 天）。

## 11. PDF 实现（P4，阅读版）

代码：`Sources/PeekTranCore/Document/PDFTextReader.swift`（`PDFTextReader` 读文件，`PDFParagraphBuilder` 是纯几何规则，可不读 PDF 单测）；`DocumentTranslationJob` 对 `.pdf` 走 `PDFTextReader`；测试 `Tests/PeekTranCoreTests/PDFTests.swift`；样本与生成脚本 `Tests/PeekTranCoreTests/Fixtures/PDF/`、`Scripts/make_pdf_fixtures.sh`、`Scripts/make_pdf_fixtures.swift`。

**承诺**：只承诺**阅读版**，不还原版式。输出是 Markdown（`说明.zh-Hans.md`；对照版 `说明.zh-Hans.对照.md`），不是 PDF。窗口、方向选择、先开窗口再开始、译完再保存、续存进度、云端发送确认、菜单栏/拖放/Finder「打开方式」（`CFBundleDocumentTypes` 增加 `com.adobe.pdf`）全部沿用，没有新增流程。

**做法**
- PDFKit：`page.selection(for: cropBox).selectionsByLine()` 取每行文字和外框（系统框架，无新依赖）。实测 PDFKit 在字体变化处会把一行拆成几块（中文混排很常见），先把同一基线上相邻、间隙小于一个行高的块合并回一行；间隙更大的当作另一栏。
- 段落重建（`PDFParagraphBuilder`）：下一行不在上一行之下（换栏）、字号变化（>20%）、行距超过本页典型行距的 1.45 倍、下一行以列表标记开头、首行缩进（上一行不是列表项时）、上一行以句末标点结束且明显短于本栏宽度（<85%）→ 新段落。
- 去页眉页脚页码：只看上下各 9% 的边距。纯页码（`3`、`- 3 -`、`Page 3`、`3 / 10`、罗马数字）总是去掉；其余文字，去掉数字后在**至少一半且至少两页**的边距里重复出现才去掉（所以只有一页的 PDF 会保留页眉页脚，例如浏览器打印出来的日期和网址）。
- 标题：用 PDFKit 报告的**字号**（不是行外框高度：上标会撑高外框）；全文最常见的字号当正文；段落不超过 3 行且字号 ≥ 1.2 倍正文 → `## `，≥ 1.6 倍 → `# `。竖排的边距文字（外框高 > 2 倍宽，如 arXiv 左边的编号戳）直接丢弃。项目符号若是单独的文字块，与后面的文字并成一行（Chrome 生成的 PDF 里符号常是画出来的图形，没有文字，这种读不到，只能当普通段落）。列表：`•`、`-` 等 → `- `；`1.`、`(a)`、`a)` 原样当前缀。
- 连字符：行尾 `-` 加下一行小写字母 → 合并去掉连字符；词里已有连字符（`state-of-the-` + `art`），或下一行第一个词带连字符（`English-` + `to-German`）→ 保留；软连字符去掉；中日文行间不加空格。
- 跨栏/跨页：前一段没有句末标点、后一段以小写字母开头 → 当作同一段（合并后放在前一段所在页）。
- 页码标记：每页一个 `<a id="page-N"></a>` 和 `**— N —**`（语言中立，不翻译；N 是文件里的页序，不是印在页上的页码）。没有文字的页不出标记。
- 输出转义：PDF 文字是纯文本，写进 Markdown 时原文和译文都转义反斜杠、反引号、`*`、`<`、`[`、`]`、词外的 `_`、行首的 `#`、`>`、`- `，译文读起来和 PDF 一致（`DocumentSegment.escapesMarkdown`、`MarkdownEscaping`）。
- 译文进度存盘、去重（每页重复的段落只译一次）、失败重试与其他格式相同；对照版可用（输出是 Markdown）。

**提示（各有独立文案，中英文都有）**
| 情况 | 判定 | 提示 |
|---|---|---|
| 扫描件 | 所有页都没有可翻译的文字（去掉页码、页眉后） | "这个 PDF 里没有文字：它看起来是扫描件……暂时还不能识别图片里的字" |
| 有密码 | `PDFDocument.isLocked` | "有密码保护……请先另存一份没有密码的副本" |
| 禁止复制 | 已加密且 `allowsCopying == false`（空密码可打开，但所有者不允许复制文字） | "所有者不允许复制其中的文字，所以 PeekTran 不会读取它" |
| 损坏 / 不是 PDF | 前 1 KB 内没有 `%PDF-`、PDFKit 打不开、0 页 | "不是可以读取的 PDF 文件" |
| 太长 | > 2000 页（PDF 不限文件大小） | "超过 N 页" |

**不受信任输入**：PDF 只经 PDFKit 解析、不渲染、不执行脚本；2000 页上限，**不限文件大小**（原有 100 MB 上限是没有实测依据的保守值，已删除：PDFKit 按需读取对象，打开和读取 497 MB 的文件内存占用仍在 20 MB 上下）；阅读版不写临时文件；不用子进程。

**验证**：样本全部由真实工具生成，而不是手写 PDF 语法——Google Chrome（Skia，`chrome-paper.pdf`：标题、两栏、列表、浏览器页眉页脚；`chrome-chinese.pdf`：中文、两种字体、首行缩进）、CUPS（`cups-text.pdf`；`cups-scan.pdf`：`imagetopdf` 把文字截图变成没有文字层的页）、macOS Core Graphics（`quartz-report.pdf`：页眉、页码、项目符号；`quartz-columns.pdf`：两栏与行尾连字符；`quartz-locked.pdf`、`quartz-no-copying.pdf`：PDFKit 写出的真实加密文件）。另测截断文件、随机字节、只有文件头、空文件、改了扩展名的文本；几何规则用合成行单测。189 页的 Chrome 文件读取约 1.4 秒（debug 构建，其中 PDFKit 不到 1 秒）。**没有**用 Preview、Acrobat、LaTeX 论文、带公式/表格/脚注的真实文档、真实扫描件测过，也没有用真实翻译后端跑过 PDF（`LiveAPIDocumentTests` 未加 PDF），这些列入功能测试。

**已知限制**
- 多栏只能依赖 PDFKit 报告的顺序；栏与栏交错、跨栏的图注、侧栏可能错位。
- 表格被拆成逐行文字，公式和脚注就是它们被抽出来的样子（脚注会混在正文里，上标数字会粘在词后）。
- 标题只凭字号判断，大号的非标题文字（封面、引言大字）也会被当成标题；同字号的小标题不会。
- 只有一页的 PDF 不去页眉页脚；跨页重复但不在边距里的文字（水印文字除外）不处理。
- 段落不跨页合并，除非前一段没有句末标点且下一段以小写字母开头。
- 读取在主线程同步进行（和 docx 相同），几百页的文件会让窗口短暂无响应。
- 扫描件只提示，不做 OCR：Vision 已在截图翻译里使用，但整本书的逐页渲染 + 识别速度与准确度没有实测，留给以后；带文字层的"可检索扫描件"可以正常翻译，但错字会原样进入译文。
- 默认取舍见本节：输出 Markdown 而非 PDF；禁止复制的 PDF 拒绝而不是绕过；页码标记用中立的 `— N —`。

## 12. docx 对照版

代码：`DocxPackage.render(translations:bilingual:)`（`addTranslatedCopies`、`makeSafeCopy`）；`DocumentTranslationJob.outputData` 对 `.bilingual` 传 `bilingual: true`，`supports(_:)` 对 Word 也返回 true，窗口里两个保存按钮对 Word 与其他格式一样；文件名沿用 `DocumentOutput`（`合同.zh-Hans.对照.docx`，英文界面 `.bilingual`，重名加序号）。测试 `Tests/PeekTranCoreTests/DocxBilingualTests.swift`，样本 `Tests/PeekTranCoreTests/Fixtures/Docx/`（`Scripts/make_docx_fixtures.sh` 重新生成）。

**做法**：输出仍是 docx。每个有译文的段落 `w:p` 后面紧跟它自己的一份拷贝（深拷贝，所以样式 `pStyle`、对齐、缩进、run 格式、超链接都在），拷贝里的文字换成译文（沿用纯译文版的回填，含带链接的句子）；**原段落一个字都不改**。表格单元格里、页眉页脚里、脚注尾注里的段落都在原处后面插拷贝，所以"原文在上、译文在下"落在同一个单元格/同一条脚注里。纯译文和对照版从同一份译文生成，互相独立，不重新翻译；原文件不改。

**拷贝里要去掉/改掉的（否则 Word 会报"无法读取的内容"或编号、页码、脚注翻倍）**
| 内容 | 拷贝里的处理 |
|---|---|
| 书签 `bookmarkStart/End`、批注范围与批注引用、`permStart/End` | 去掉（id/名字在文件里必须唯一） |
| 脚注/尾注引用（`footnoteReference`、`endnoteReference`），脚注开头的编号标记 `footnoteRef` | 去掉（否则同一条脚注被引用两次，或脚注里出现第二个编号） |
| 图片、图形、文本框、对象（`drawing`/`pict`/`object`/`AlternateContent`） | 去掉（只有图的段落本来就没有文字，不拷贝；文本框里的段落自己在框内拷贝，宿主段落的拷贝不带框） |
| 列表编号（`numPr`，含样式带来的编号，标题编号也算） | 拷贝里改成 `numId=0`（取消编号；放在 `pPr` 里符合 schema 的位置），所以 1. 2. 3. 不会变成 1. 1. 2. 2. 3. 3.；代价：拷贝没有列表缩进，顶格 |
| 分页符/分栏符 `br type=page/column`、`pageBreakBefore`、`lastRenderedPageBreak` | 去掉（不会多出一页） |
| 分节符 `sectPr`（段落 `pPr` 里） | 分节符随拷贝走，原段落的去掉：译文成为这一节的最后一段，下一节的版式不变 |
| 修订：`del`/`moveFrom`、`pPrChange`/`rPrChange` 去掉；`ins`/`moveTo` 只留内容；内容控件 `sdt` 只留内容 | 这些带 id，不能重复 |
| 域：同一段里 begin/end 成对的（`PAGE`、`REF`…）保留；跨段的（begin 在一段、end 在另一段）去掉域字符，只留结果文字 | 避免拷贝里出现没配对的域 |
| Word 的 `w14:paraId` / `textId` | 去掉（要求唯一） |

**不拷贝的**：没有译文的段落（包括不该翻的：纯数字、单个字母、失败段落保留原文的）、译文与原文完全相同的段落（如专有名词）、目录（样式 `TOC*`/`tableof*` 或含 `TOC` 域的段落；目录行留原文，页码域照常更新）。只有一部分单元有译文的段落：拷贝里有译文的换成译文，其余单元保持原文。

**默认取舍（设计里没定、先这样做，可改）**
1. 译文段落用和原文**完全相同的样式**，不加颜色/斜体区分（避免改动样式表；用户可在 Word 里自行批量改）。
2. 页眉页脚**也**做成"原文 + 译文"两段（页眉会变高，可能挤占正文）；备选是只保留原页眉页脚。
3. 脚注/尾注：译文作为同一条脚注里的第二个段落，没有第二个编号。
4. 列表、标题的译文**不带编号**也不带列表缩进（编号基于 `numbering.xml`/样式的缩进没有去解析）。
5. 目录不重复；书签、超链接目标、批注只挂在原文上。
6. 译文段落里的图片、文本框不重复；域结果（页码、交叉引用）保留。
7. 手敲的列表标号（如 textutil 导出的 `1<Tab>`）是普通文字，会在拷贝里原样出现在译文前。
8. 段落内被脚注引用、域、制表符切成几个单元的，译文在拷贝里仍按单元分开放（和纯译文版一致）。

**验证**：样本由真实工具生成，不是手写 XML——python-docx（默认模板：标题样式、样式带编号的列表、表格、分节、页眉页脚、超链接、书签、分页符）、macOS `textutil`（HTML→docx）、pandoc（脚注、书签、超链接、编号列表、表格、标题）。确认：三份真实样本都能被 `DocxPackage` 打开并翻译（之前的 docx 测试只有合成样本）；输出的段落顺序是"原段落、译文段落"；书签/脚注引用/分节符/图片数量与原文件相同、无重复书签 id 与 paraId；列表编号项数不变；系统 `textutil` 与 pandoc 能读出输出并看到原文和译文；再用 python-docx 读取输出无错误（手工，未入测试）。另有手工构造的单测覆盖上表每一行。**没有**用 Word、Pages 或 LibreOffice 的图形界面打开核对（本机没有 Word/LibreOffice，Pages 脚本化打开未成功），列入功能测试清单：请重点看编号、页眉高度、分节和脚注。

## 13. EPUB（已实现）

- 读取：`META-INF/container.xml` → OPF → manifest/spine。翻译 spine 里的 XHTML 章节，再加 manifest 里其余的 XHTML（导航文档 nav）和 NCX 目录；不翻译 OPF 元数据（书名、作者）、`<head>`、`<pre>`、行内 `<code>`、脚本、SVG、MathML。
- 写回：`EpubPackage.render` 只替换改过的 XHTML/NCX 条目，其余条目（图片、字体、样式、`mimetype`）由 `zip` 原样保留，`mimetype` 仍在最前且不压缩。
- 切分与写入沿用 docx 的办法：按块（p、h1–h6、li、td …）取文字，行内元素里的多个文本节点合成一句，译文写进第一个文本节点，其余清空（所以一句里的强调只保留第一段的格式）；含链接的句子用 `[文字](link-n)` 整句翻译。
- 对照版：叶子块后面插入译文副本（去掉 id/name）；表格单元格、列表项、图注、caption 里则放在同一元素内、原文下面（`<br />` 分隔），以免多出列、列表编号翻倍或一个 figure 两个 figcaption；目录（nav 和 NCX）保持原文不变、不重复；内部还有块的块（`<li>` 里嵌套列表）不重复。译文写入后被清空的行内元素（`<em></em>`）会删除（带属性的保留）。
- DRM：`encryption.xml` 里出现字体混淆（`idpf.org/2008/embedding`、`adobe.com/pdf/enc#RC`）以外的算法、存在 `rights.xml`/`sinf.xml`、ZIP 条目加密，都报 `encryptedEpub`。
- 安全：沿用 `ZipArchive` 的检查（路径穿越、链接、ZIP64、条目数/大小）；内容文档里出现 `<!ENTITY` 拒绝；DOCTYPE 允许（EPUB 2 的 XHTML 1.1），但不加载外部 DTD，常见的 `&nbsp;` 等命名实体先换成数字引用。解析失败的章节原样保留。
- 取舍：不翻译书名元数据（阅读器书库里仍是原书名）；上限 100 MB。
