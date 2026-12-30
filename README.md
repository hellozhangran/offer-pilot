<div align="center">
  <img src="app/OfferPilot/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="112" alt="OfferPilot">
  <h1>OfferPilot</h1>
  <p>给找海外工作的中文用户做的 macOS 求职助手：聊天就能记投递，面试时有实时中文字幕，面完还能复盘。</p>
  <p><b>简体中文</b> · <a href="README.en.md">English</a></p>
</div>

![对话](docs/images/chat.png)

## 能做什么

**聊着天就把投递记了。** 说一句「昨天投了 Google」「Meta 约我一面了」，AI 会自动更新看板。记错了可以撤销，说得不清楚它会先问你。

**一块看板看全部进度。** 从待投、已投、OA、一面、二面到 Offer 或被拒，所有对话共用同一份，也可以直接拖动卡片。

![看板](docs/images/board.png)

**面试实时字幕。** 识别会议里的英文，边说边翻成中文，显示在一个置顶的悬浮窗里。Zoom、Meet、Teams 和浏览器会议都能用，不用装虚拟声卡。

<img src="docs/images/subtitles.png" width="680" alt="实时字幕">

**面试记录与复盘。** 不需要翻译时选「只记录」，屏幕上只留一个小浮条。结束后得到一份分清「面试官」和「我」的文稿，点任意一句就能回听。再点「复盘」，AI 会指出哪些回答可以更好，每条意见都附上你的原话和时间。

**直接用你电脑上的 AI。** 对话由你本机的 Codex 或 Claude Code 完成，App 会自动识别它们在你终端里的用法，不用再填一遍账号或密钥。

<sub>截图中的公司和进度都是示例数据。</sub>

## 开始使用

需要：

- macOS 14.2 或更高版本，Apple 芯片和 Intel 芯片都可以
- [Codex CLI](https://github.com/openai/codex) 或 [Claude Code](https://github.com/anthropics/claude-code) 任选一个，并且在终端里能正常使用

### 安装

到 [Releases](https://github.com/hellozhangran/offer-pilot/releases/latest) 下载 dmg，打开后把 OfferPilot 拖进「应用程序」。

安装包没有经过 Apple 公证，第一次打开会被系统拦下：

- **macOS 15 或更高版本**：先双击打开一次并关掉提示，再到「系统设置 › 隐私与安全性」，在底部点「仍要打开」。
- **macOS 14**：在「应用程序」里右键点 OfferPilot，选「打开」，再确认一次。

### 自己编译

需要 Xcode 16 或更高版本：

```bash
git clone https://github.com/hellozhangran/offer-pilot.git
cd offer-pilot/app
xcodebuild -project OfferPilot.xcodeproj -scheme OfferPilot -configuration Release -derivedDataPath build build
open build/Build/Products/Release/OfferPilot.app
```

也可以用 Xcode 打开 `app/OfferPilot.xcodeproj` 直接运行。

### 配置面试记录和字幕

在 App 的「设置」里填写：

| 服务 | 用途 | 不填会怎样 |
|---|---|---|
| [DeepSeek](https://platform.deepseek.com) | 把英文翻成中文 | 只显示英文 |
| [Deepgram](https://console.deepgram.com) | 云端英文识别，更准、断句更好 | 改用 Apple 本地识别，准确率一般 |

第一次开始时，按提示允许语音识别、麦克风和系统录音。用 `⌃⌥S` 随时显示或隐藏字幕窗，只记录时是展开或收起浮条。

建议戴耳机。外放时麦克风会录到面试官的声音，App 会尽量去掉，但不能保证每次都分得清。

## 使用前请了解

> [!WARNING]
> **AI 没有权限限制，也不会逐条确认。** App 以跳过权限确认的方式运行 Codex 和 Claude Code，它们能读写你的文件、执行命令、使用你配好的工具。请只在你信任的电脑上使用，不要让它处理来路不明的内容。

- **面试录音**：开始后会录下会议声音和你的麦克风。请先确认当地法律和对方公司的规定，需要时征得对方同意。
- **共享屏幕**：不要指望字幕窗和浮条在共享屏幕时一定不可见。

## 数据去了哪里

OfferPilot 没有自己的服务器。

| 内容 | 存在本机哪里 | 会发给谁 |
|---|---|---|
| 对话和看板 | `~/Library/Application Support/default.store` | 你的 Codex 或 Claude Code 所连的服务 |
| 录音和文稿 | `~/Library/Application Support/OfferPilot/Recordings/` | 双方的声音只在填了 Deepgram 密钥时发给 Deepgram；面试官的英文只在用实时字幕且填了 DeepSeek 密钥时发给 DeepSeek；文稿只在你点「复盘」后发给你的 Codex 或 Claude Code 所连的服务 |
| API Key | `~/Library/Application Support/OfferPilot/config.json`，仅本人可读写 | 只用于访问对应的服务 |

Codex 和 Claude Code 也会按自己的方式在本机保存会话记录。

## 常见问题

**会议声音一直没有电平？**
打开「系统设置 › 隐私与安全性 › 录屏与系统录音」，把 OfferPilot 关掉再打开。重新编译后也可能需要这样做一次。

**找不到 Codex 或 Claude Code？**
先确认在终端里输入 `codex` 或 `claude` 能正常对话，再点输入框左下角的 AI 名称，选「重新检测」。

## 参与开发

项目用 Swift、SwiftUI 和 SwiftData 编写，没有第三方依赖。

```text
app/OfferPilot/
├── Agent/         识别并调用 Codex、Claude Code
├── Chat/          对话界面，以及把回复变成看板改动
├── Board/         投递看板
├── Interview/     面试记录、文稿、回听和复盘
├── Audio/         采集会议声音和麦克风
├── Speech/        语音识别（Deepgram、Apple）
├── Translation/   字幕翻译（DeepSeek）
└── Subtitles/     悬浮字幕窗
```

新增或删除源文件后，用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 重新生成工程：

```bash
cd app && xcodegen generate
```

## 致谢

Codex 和 Claude Code 图标来自 [Lobe Icons](https://github.com/lobehub/lobe-icons)（MIT）。相关名称和商标归各自所有者，本项目与它们没有隶属关系。

## 许可证

[MIT](LICENSE)，可以随意使用、修改和商用，分发时请保留版权声明。

如果你用了 OfferPilot，欢迎在项目里注明并附上[本仓库链接](https://github.com/hellozhangran/offer-pilot)，也欢迎点个 Star。
