# PeekTran

[English](README.md) · **简体中文**

一款 macOS 菜单栏翻译工具：划词、框选截图、或刚复制的内容，都能在工作旁边的小面板里翻译。
可以用在你这台 Mac 上运行的本地模型，可以用 macOS 内置的翻译，也可以用任何兼容 OpenAI 的 API。界面支持 English / 简体中文。

> **状态：** 早期版本（0.x）。PeekTran 使用自签名证书、未经公证，所以 macOS 会要求你手动允许一次（见[安装](#安装)）。

<p align="center">
  <img src="Docs/images/zh/panel.png" width="440" alt="翻译面板：把一句法语翻译成中文">
</p>

## 功能

- **划词翻译** —— 在任意 App 中选中文字，按 **⌃⌥A**，翻译面板会同时显示原文和译文。
- **连按两次 ⌘C 翻译** —— 快速连按两次 ⌘C，翻译刚复制的内容。默认关闭，需要“输入监控”权限。
- **截图翻译** —— 按 **⌃⌥S**，拖动框选屏幕上的文字（Esc 取消），PeekTran 用 Apple Vision 识别文字后翻译。
  适合图片、PDF 以及无法选中文字的 App。框选的是表格时，会按单元格翻译并以表格显示，「复制译文」后可直接粘贴到 Excel 或 Numbers。
- **自定义快捷键** —— 在「设置 → 通用」中重新绑定。macOS 无法告知某个快捷键是否已被其他 App 占用；
  如果某个快捷键没反应，请换一个。
- **三种可互换的翻译后端，同一时间只用一个**
  - **本地模型** —— 腾讯 Hy-MT3 1.8B 通过 llama.cpp 在进程内运行。在「设置 → 模型库」下载 Q4_K_M 或 Q8_0
    （约 1–2 GB），之后可离线翻译。
  - **自定义 API** —— 任何兼容 OpenAI 的服务（内置 OpenAI、DeepSeek、智谱、Ollama 预设，也可自定义）：
    填写 Base URL、模型和 API Key，然后点“测试”。API Key 保存在钥匙串中。
  - **苹果翻译** —— macOS 26 内置的 Translation 框架，在这台 Mac 上运行。除系统语言包外无需设置：
    「设置」会显示你的两种语言的语言包是否已安装，并通过系统自带的窗口下载。它在翻译完成后一次性显示完整译文
    （无法边翻译边显示）；苹果不提供的语言（如粤语）会给出明确提示。它不通过「模型共享」提供给其他设备。
- **边翻译边显示** —— 本地模型、自定义 API 和共享节点都会在译文生成的同时逐步显示在面板里。默认开启，
  可在「设置 → 翻译后端」关闭。点“停止”会提前结束，并在底部提示“已停止 · 译文不完整”。
- **模型共享与配对** —— 装有本地模型的 Mac 可以把模型共享给你的其他设备（「设置 → 模型共享」）。
  同一网络中的其他 PeekTran 会自动发现它，并通过 6 位配对码确认后完成配对，见[下文](#把模型共享给其他设备)。
- **面板位置记忆** —— 翻译面板记住你拖到的位置，关闭或重启后依然保留，多显示器下也一样。
  菜单栏弹出窗口里的“重置面板位置”可恢复默认位置。
- **我的语言 / 外语** —— 选好自己的语言和常读的外语，方向自动判断；第三种语言会被翻译成你的语言。
- 仅菜单栏（没有 Dock 图标，也没有主窗口），首次使用有新手引导帮你设置权限，更新后会弹出一次“新功能”窗口
  （「设置 → 关于 → 查看新功能」可随时再看）。
- 不保存翻译历史。PeekTran 不会自动检查更新。

<table>
  <tr>
    <td><img src="Docs/images/zh/screenshot_translate_process.png" alt="截图翻译：拖动框选文字，提示“拖动框选要翻译的文字 · Esc 取消”"></td>
    <td><img src="Docs/images/zh/screenshot_translate_result.png" alt="截图翻译结果：面板中显示识别出的原文和译文"></td>
    <td><img src="Docs/images/zh/menu_bar.png" alt="菜单栏弹出窗口"></td>
  </tr>
  <tr>
    <td align="center">截图翻译：拖动框选文字</td>
    <td align="center">截图翻译：翻译结果</td>
    <td align="center">菜单栏</td>
  </tr>
</table>

## 设置

<table>
  <tr>
    <td><img src="Docs/images/zh/settings_general.png" alt="设置：通用（语言、快捷键、连按两次 ⌘C、权限）"></td>
    <td><img src="Docs/images/zh/settings_backend.png" alt="设置：翻译后端（本地模型、自定义 API 或苹果翻译）"></td>
  </tr>
  <tr>
    <td align="center">通用：语言、快捷键、权限</td>
    <td align="center">翻译后端</td>
  </tr>
  <tr>
    <td><img src="Docs/images/zh/settings_model_library.png" alt="设置：模型库（下载 HY-MT3 Q4_K_M 或 Q8_0）"></td>
    <td><img src="Docs/images/zh/settings_sharing.png" alt="设置：模型共享"></td>
  </tr>
  <tr>
    <td align="center">模型库</td>
    <td align="center">模型共享</td>
  </tr>
</table>

## 系统要求

- macOS 26（Tahoe）或更高版本。
- 使用本地模型：需要约 1–2 GB 磁盘空间用于下载，以及足够运行模型的内存（Q4_K_M 版本更小）。
- 使用自定义 API：一个兼容 OpenAI 的接口，通常还需要 API Key。

## 权限

都是可选的：第一次使用对应功能时系统会询问，设置页和新手引导里也会显示并引导你开启。
位置：「系统设置 → 隐私与安全性」。

| 权限 | 用途 |
|---|---|
| 屏幕录制 | 截图翻译。授权后请退出并重新打开 PeekTran，macOS 只对新进程生效。 |
| 辅助功能 | 读取所选文字（划词翻译）。 |
| 输入监控 | 连按两次 ⌘C 翻译。 |
| 本地网络 | 模型共享：公布和发现共享节点。 |

<p align="center">
  <img src="Docs/images/zh/onboarding.png" width="420" alt="新手引导：权限、翻译后端、快捷键">
</p>

## 隐私

- **本地模型：** 文字不会离开你的 Mac。
- **苹果翻译：** 由 macOS 在你的 Mac 上翻译；语言包由系统下载。
- **自定义 API：** 文字只会发送到你自己配置的 API。
- 不保存翻译历史。API Key 和共享令牌保存在 macOS 钥匙串中。
- **明文 `http`** 只允许用于本机和私有网络：局域网、Tailscale（`100.64.0.0/10`、`*.ts.net`）和 `*.local`。
  其他地址必须使用 `https`，否则 PeekTran 会拒绝，服务器重定向到这类地址时同样拒绝。

## 安装

```bash
brew tap hdcola/tap && brew trust hdcola/tap
brew install --cask peektran
```

或从 [Releases](https://github.com/hdcola/PeekTran/releases) 下载 DMG。PeekTran 使用自签名证书、未经公证，所以 macOS 会要求你手动允许一次；
这一步、权限以及卸载方法见 [Docs/INSTALL.md](Docs/INSTALL.md)（英文）。发版流程见 [Docs/RELEASING.md](Docs/RELEASING.md)。

## 使用

1. 「设置 → 翻译后端」：选择**本地模型**（先在「设置 → 模型库」下载 HY-MT3 Q4_K_M 或 Q8_0，之后在这台 Mac 上离线运行）、
   **苹果翻译**（macOS 内置，系统会为你的两种语言下载语言包）或**自定义 API**（OpenAI、DeepSeek、智谱、Ollama 或自定义：填写 Base URL / 模型 / API Key，点“测试”）。同一时间只使用其中一个。
2. ⌃⌥A 划词翻译，⌃⌥S 截图翻译，连按两次 ⌘C 翻译刚复制的内容（需手动开启）。可在「设置 → 通用」中重新绑定。
3. 按需授予权限（见[权限](#权限)）。

### 把模型共享给其他设备

<p align="center">
  <img src="Docs/images/zh/pairing.png" width="520" alt="配对：两边屏幕显示相同的 6 位配对码">
</p>

在装有模型的 Mac 上：「设置 → **模型共享**」→ 打开**共享这台 Mac 的模型**，再为每个人或设备点**添加客户端**。
令牌只显示一次，请复制保存。共享节点是一个兼容 OpenAI 的接口（`/v1/chat/completions`、`/v1/models`、`/health`）。

**自动（同一网络）。** 在另一台设备上：「设置 → 翻译后端 → **自定义 API** → 服务 **PeekTran 共享节点**」。
正在共享的 Mac 会出现在**附近的共享节点**里，点**配对…**。共享的那台 Mac 会打开「设置 → 模型共享」，
显示一条**配对请求**和一个 6 位配对码；另一台设备的屏幕上显示同样的配对码。两边一致就点**配对码一致，批准**。
之后对方设备拥有自己的令牌（保存在钥匙串中，共享的 Mac 可以**撤销**），Base URL / API Key 会自动填好，点“测试”即可。
第一次配对会请求 macOS 的“本地网络”权限，允许之前不会公布也找不到节点（几秒后 App 会提示；
请在「系统设置 → 隐私与安全性 → 本地网络」中允许 PeekTran）。如果节点的地址变了（换了网络），请重新配对。

**手动（Tailscale，或无法自动发现）。** 在另一台设备的同一位置，把节点地址
（`http://192.168.x.y:47821/v1`，或它的 Tailscale 地址）填到 Base URL，令牌填到 API Key，点“测试”。
对于不在同一网络的设备，请在两边都安装 [Tailscale](https://tailscale.com)，并使用节点的 `100.x.y.z` / `*.ts.net` 地址；
PeekTran 绝不会向互联网开放端口。

- 默认关闭；每个客户端一个令牌，可撤销；只保存令牌的哈希。只有在共享开启时，节点才会在网络上公布自己（Bonjour `_peektran._tcp`）。
- 配对：主人批准之前不会发放任何东西；无人响应的请求 2 分钟后失效；每个地址同时只能有 1 个等待中的请求，总共 3 个，每个地址每分钟 5 次请求。
  令牌用请求方的一次性密钥加密后发送，两边一致的配对码说明途中没有人替换密钥。
- 明文 `http`：只接受来自本机、局域网和 Tailscale 的连接（节点拒绝公网来源地址，客户端拒绝公网 `http` 地址）。
- 同一时间只运行一个翻译，最多 8 个排队（超出返回 HTTP 429 “busy”）；请求体上限 64 KB；同一地址反复使用错误令牌会被封锁一分钟。
- 日志（`org.hdcola.peektran`，类别 `share`）和状态页只记录时间、客户端名称、路径和结果，绝不记录文字内容。
- 连不上节点时，客户端会明确提示（这台 Mac 开着、没睡眠、在共享、且在同一网络 / Tailscale 里吗？）。
- 需要节点那台 Mac 已下载本地模型（模型库）。

## 本地模型

腾讯 Hy-MT3 1.8B 使用 [Apache-2.0](https://huggingface.co/tencent/Hy-MT3-1.8B-GGUF/blob/main/LICENSE.txt) 许可，没有额外限制。
模型不包含在 App 内，需要时才从 Hugging Face 下载。从使用 HY-MT1.5 的旧版本升级：请在「设置 → 模型库」下载一个 HY-MT3 模型；
旧的 HY-MT1.5 文件会保留（并列在模型库中），直到你自己删除。

## 构建

```bash
./Scripts/setup_third_party.sh   # 只需一次：克隆并编译 llama.cpp 到 third_party/（不入库；需要 cmake）
swift build
swift test
./Scripts/build_app.sh   # build/PeekTran.app，已打包 llama.cpp 动态库和许可证（没有证书时为 ad-hoc 签名）
open build/PeekTran.app
./Scripts/build_dmg.sh   # build/PeekTran-<version>.dmg
./Scripts/verify_package.sh build/PeekTran-*.dmg
```

在运行 `setup_third_party.sh` 之前 `swift build` 会失败：SwiftPM 没有“可选”的原生依赖，
而 `PeekTranCore` 要链接 `third_party/llama.cpp/build/bin`。

真实下载 + 推理测试（约 1–2 GB，默认关闭）：
`PEEKTRAN_RUN_MODEL_TESTS=1 swift test --filter LocalModelIntegrationTests`
（用 `PEEKTRAN_TEST_CACHE_DIR` 复用已下载的文件，用 `PEEKTRAN_TEST_VARIANT` 选择 Q8_0）。

## 目录结构

- `Sources/PeekTranCore` —— 不含 UI：`TextTranslator` 协议、各翻译后端（`OpenAICompatibleTranslator`、`LocalModelTranslator`）、
  共享节点（`Sharing/`：HTTP 服务、令牌、请求队列、Bonjour 发现、配对）、`ModelDownloadManager`、`LocalModelCatalog`、设置、语言/方向逻辑。
- `Sources/PeekTran` —— 菜单栏 App：快捷键、截图/OCR、面板、设置、新手引导。
- `Sources/CLlamaCpp` —— 对 `third_party/llama.cpp` 的纯头文件封装（由 `Scripts/setup_third_party.sh` 构建）。
- `Docs/` —— [INSTALL](Docs/INSTALL.md)、[RELEASING](Docs/RELEASING.md)、[GLOSSARY](Docs/GLOSSARY.md)、[SPLIT_REPORT](Docs/SPLIT_REPORT.md)（路线图）。

贡献请遵循 [AGENTS.md](AGENTS.md)。改编自 Cida 的代码（Apache-2.0）见 [NOTICE](NOTICE)。

## 许可

本项目采用 [MIT + No Capture License (MITNC-1.1)](LICENSE)（`LicenseRef-MITNC-1.1`）。
改编自 Cida 的文件仍为 Apache-2.0（全文见 `LICENSES/Apache-2.0.txt`），第三方组件沿用各自的许可证，详见 [NOTICE](NOTICE)。
