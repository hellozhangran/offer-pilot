<div align="center">
  <img src="app/OfferPilot/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="112" alt="OfferPilot">
  <h1>OfferPilot</h1>
  <p>A macOS job-search assistant for Chinese speakers applying overseas: track applications by chatting, get live Chinese subtitles in interviews, and review them afterwards.</p>
  <p><a href="README.md">简体中文</a> · <b>English</b></p>
</div>

![Chat](docs/images/chat.png)

## What it does

**Track applications by chatting.** Say "I applied to Google yesterday" or "Meta invited me to a first interview" and the AI updates your board. You can undo any change, and it asks when something is unclear.

**See every application on one board.** Cards move from wishlist, applied, and online assessment through interviews to offer or rejection. All chats share the same board, and you can drag cards yourself.

![Board](docs/images/board.png)

**Live interview subtitles.** OfferPilot transcribes the English in your meeting and translates it into Chinese as people speak, in a floating window that stays on top. It works with Zoom, Meet, Teams, and browser meetings, with no virtual audio driver.

<img src="docs/images/subtitles.png" width="680" alt="Live subtitles">

**Interview transcripts and reviews.** If you don't need translation, choose record-only mode (只记录) and only a small bar stays on screen. Afterwards you get a transcript that separates the interviewer from you, and you can click any line to hear it again. Click 复盘 (Review) and the AI points out which answers could be better, quoting your own words with timestamps.

**Uses the AI already on your Mac.** Chats run through your local Codex or Claude Code. The app detects how each one is set up in your terminal, so you don't enter accounts or keys again.

The interface is currently in Chinese only.

<sub>Companies and statuses in the screenshots are sample data.</sub>

## Getting started

You need:

- macOS 14.2 or later, on Apple silicon or Intel
- Either [Codex CLI](https://github.com/openai/codex) or [Claude Code](https://github.com/anthropics/claude-code), already working in your terminal

### Install

Download the dmg from [Releases](https://github.com/hellozhangran/offer-pilot/releases/latest), open it, and drag OfferPilot into Applications.

The app is not notarized by Apple, so macOS blocks the first launch:

- **macOS 15 or later:** Try to open the app once and dismiss the warning. Then go to System Settings › Privacy & Security, scroll down, and click **Open Anyway**.
- **macOS 14:** Right-click OfferPilot in Applications, choose **Open**, and confirm.

### Build from source

You need Xcode 16 or later:

```bash
git clone https://github.com/hellozhangran/offer-pilot.git
cd offer-pilot/app
xcodebuild -project OfferPilot.xcodeproj -scheme OfferPilot -configuration Release -derivedDataPath build build
open build/Build/Products/Release/OfferPilot.app
```

You can also open `app/OfferPilot.xcodeproj` in Xcode and run it from there.

### Set up interview recording and subtitles

Add your keys in the app's settings (设置):

| Service | Used for | Without a key |
|---|---|---|
| [DeepSeek](https://platform.deepseek.com) | Translating English into Chinese | Subtitles show English only |
| [Deepgram](https://console.deepgram.com) | Cloud speech recognition, with better accuracy and sentence breaks | Falls back to Apple's on-device recognition, which is less accurate |

The first time you start, allow speech recognition, microphone, and system audio recording when prompted. Press `⌃⌥S` at any time to show or hide the subtitle window. In record-only mode it expands or collapses the bar.

Headphones are recommended. On speakers, your microphone also picks up the interviewer. OfferPilot removes most of that, but it can't always tell the two voices apart.

## Before you use it

> [!WARNING]
> **The AI runs without permission limits and does not ask before each action.** OfferPilot starts Codex and Claude Code with permission prompts skipped. They can read and write your files, run commands, and use any tools you have configured. Use it only on a computer you trust, and don't give it content from sources you don't trust.

- **Recording interviews:** Starting a session records the meeting audio and your microphone. Check local law and the company's rules first, and get consent where required.
- **Screen sharing:** Don't rely on the subtitle window or the bar being hidden while you share your screen.

## Where your data goes

OfferPilot has no server of its own.

| Data | Stored on your Mac | Sent to |
|---|---|---|
| Chats and board | `~/Library/Application Support/default.store` | Whichever service your Codex or Claude Code connects to |
| Recordings and transcripts | `~/Library/Application Support/OfferPilot/Recordings/` | Audio from both sides goes to Deepgram only if you add a Deepgram key. The interviewer's English goes to DeepSeek only if you use live subtitles and add a DeepSeek key. Transcripts go to the service behind your Codex or Claude Code only after you click 复盘 (Review) |
| API keys | `~/Library/Application Support/OfferPilot/config.json`, readable and writable only by you | Only the matching service |

Codex and Claude Code also keep their own session history on your Mac.

## Troubleshooting

**The meeting audio level never moves**
Open System Settings › Privacy & Security › Screen & System Audio Recording, then turn OfferPilot off and on again. You may need to do this after rebuilding the app.

**Codex or Claude Code isn't found**
Check that `codex` or `claude` can hold a conversation in your terminal. Then click the AI name at the bottom left of the message box and choose 重新检测 (Detect again).

## Development

OfferPilot is written in Swift with SwiftUI and SwiftData, and has no third-party dependencies.

```text
app/OfferPilot/
├── Agent/         Detects and runs Codex and Claude Code
├── Chat/          Chat interface, and turning replies into board changes
├── Board/         Application board
├── Interview/     Interview recording, transcripts, playback, and reviews
├── Audio/         Captures meeting audio and microphone
├── Speech/        Speech recognition (Deepgram, Apple)
├── Translation/   Subtitle translation (DeepSeek)
└── Subtitles/     Floating subtitle window
```

After adding or removing source files, regenerate the project with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
cd app && xcodegen generate
```

## Credits

The Codex and Claude Code icons come from [Lobe Icons](https://github.com/lobehub/lobe-icons) (MIT). Names and trademarks belong to their respective owners. OfferPilot is not affiliated with them.

## License

[MIT](LICENSE). You can use, modify, and sell it freely. Keep the copyright notice when you distribute it.

If you use OfferPilot, a mention in your project with a [link to this repository](https://github.com/hellozhangran/offer-pilot) is appreciated, and so is a star.
