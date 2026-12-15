# Perch

**A Dynamic Island for your Mac's notch.** Pin apps like Claude and ChatGPT to the notch, watch your AI coding agents work in real time, control music, park files, join meetings and paste from your clipboard history, all from the top of your screen.

Macs without a notch get a virtual one.

![Home](docs/screenshots/home.png)

## Install

1. Download **Perch-x.y.z.dmg** from the [latest release](https://github.com/KhubaibKhan4/Perch/releases/latest).
2. Open it and drag **Perch** onto **Applications**.
3. Open Perch from Applications. It lives in the notch; press **⌃⌥Space** to open it.

This early build isn't notarized by Apple yet, so the first time macOS may say it can't check Perch for malware. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Perch, then open it again. Or run this once in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/Perch.app
```

Needs macOS 14 or later, on Apple Silicon or Intel.

## Features

### Apps in the notch
- Pin any website (Claude, ChatGPT, Gemini, Perplexity, WhatsApp, Gmail, Notion, YouTube Music, or your own URL) and open it in a panel that drops out of the notch.
- If the Mac app is installed (e.g. the Claude app), Perch opens the real app instead. You can switch per app with a right-click.
- Optional: **drop the real app window down from the notch**. The Claude app slides in under the notch and tucks away on the next click (needs Accessibility permission).
- Pinned app icons sit beside the notch for one-click access.
- **Unread badges**: red counts on WhatsApp, Gmail and other web apps, read from the page title, plus a pop-up when a new message arrives.
- **Quick-ask bar**: type a question on the home screen and it opens in Claude or ChatGPT.

### AI agent activity, live
Perch finds Claude Code, Codex, Gemini CLI, Cursor Agent, OpenCode and Aider running on your Mac.

| Working | Needs you |
|---|---|
| ![Claude working](docs/screenshots/island-claude-live.png) | ![Claude waiting](docs/screenshots/island-claude-waiting.png) |

- Shows the **session's real name**, **what it's doing right now** ("Editing Shelf.swift", "Run the tests") and **task progress** (2/5) beside the notch.
- Bounces when an agent finishes or needs your approval; click to jump to its terminal.
- Claude Code status is read from its own session logs in `~/.claude/projects`, locally and read-only.
![Agents](docs/screenshots/agents.png)

### Approve, answer and reply to Claude from the notch
Turn it on once in the Agents tab (**Turn On**), and Claude Code stops interrupting you in the terminal:

- **Allow / Deny**: when Claude wants to run a command, edit a file or use a tool, the island drops down with exactly what it will do. Choose **Allow** (⌘↩), **Always** (adds Claude's suggested rule, so it won't ask again), **Deny**, or type what to do instead. The ✓ and ✕ are also right beside the notch.
- **Questions**: when Claude asks a multiple-choice question, pick an answer (⌘1–9) or type your own.
- **Reply**: when Claude finishes, read its last message and send a follow-up so it keeps going.
- If you don't answer in time (30 s, 1 min or 5 min), Claude asks in its own window as usual, and the same happens if Perch isn't running.
- Answer wherever is closest: if you approve in the terminal or the Claude app instead (or auto mode decides), the card closes by itself. Requests that settle within a second never show a card at all.
- Works with Claude Code in the terminal and in the Claude desktop app's Code tab. A log of cards opening and closing is kept in `~/Library/Application Support/Perch/activity.log`.

| Allow / Deny | Beside the notch |
|---|---|
| ![Approve](docs/screenshots/approve.png) | ![Approve beside the notch](docs/screenshots/island-approve.png) |

| Question | Reply |
|---|---|
| ![Question](docs/screenshots/question.png) | ![Reply](docs/screenshots/reply.png) |

**How it works:** **Turn On** adds hooks to `~/.claude/settings.json` (`PermissionRequest`, `PreToolUse` for `AskUserQuestion`, `Stop`, `UserPromptSubmit`, `Notification`), saving a backup first and keeping your own hooks. Each hook runs `Perch --hook <event>`, a ~10 ms helper that passes the request to the app over a Unix socket only your user can open (`~/Library/Application Support/Perch/hooks.sock`) and prints Perch's answer. **Remove** takes the hooks out again.

Note: the reply box holds Claude's turn open while it's visible (12 s by default; set it to Off in Settings).

### Live activities
- **Now playing** (Apple Music & Spotify): artwork, waveform, seek bar, controls.
- **Timer** with presets and a ring countdown.
- **Upcoming meeting**: "in 4m" beside the notch with a **Join** button for Zoom, Meet, Teams, Webex and FaceTime links (Calendar permission).
- **Volume & brightness** levels, charging and battery alerts.

| Music | Meeting | Volume |
|---|---|---|
| ![Music](docs/screenshots/island-music.png) | ![Meeting](docs/screenshots/island-meeting.png) | ![Volume](docs/screenshots/island-volume.png) |

### Clipboard history (⌃⌥V)
The last 60 things you copied (text, links, images, files), with search, pins and ⌘1–9 to paste. Items marked as passwords by password managers are never recorded, and history is kept in memory only.

![Clipboard](docs/screenshots/clipboard.png)

### File shelf
Drag files onto the notch to park them, then drag them out into any app or AirDrop them. Perch only keeps references; it never moves or copies your files.

![Shelf](docs/screenshots/shelf.png)

## Controls

| Action | How |
|---|---|
| Open | Hover over the notch, click it, or press **⌃⌥Space** |
| Clipboard history | **⌃⌥V** |
| Switch pages | Swipe sideways on the trackpad, or use the tabs |
| Close | **Esc**, click outside, or move the pointer away from a peek |
| Settings | Gear icon on the home screen, or the menu bar icon |

## Requirements
- macOS 14 Sonoma or later (Apple Silicon or Intel)
- Xcode 15+ command line tools to build

## Build & run

```bash
./Scripts/build.sh          # universal release build → build/Perch.app
./Scripts/make-dmg.sh       # build + pack an installer → build/Perch-<version>.dmg
.build/out/Products/Release/Perch --promo build/promo [--voice vo.mp3]   # promo video: square, vertical, 16:9 (needs ffmpeg); --thumbnails for YouTube
open build/Perch.app
```

For development:

```bash
swift build
.build/out/Products/Debug/Perch                     # run
.build/out/Products/Debug/Perch --snapshot /tmp/p   # render every UI state to PNGs
.build/out/Products/Debug/Perch --selftest          # parsing, settings and end-to-end hook tests
.build/out/Products/Debug/Perch --claude-status     # what Perch reads from recent Claude Code sessions
build/Perch.app/Contents/MacOS/Perch --install-hooks  # same as Turn On in the Agents tab (--remove-hooks undoes it)
```

`--selftest` edits a Claude settings file only when `PERCH_CLAUDE_SETTINGS` points at a scratch file; it never touches your real one.

The app icon is generated with `swift Scripts/make-icon.swift`.

## Permissions
Perch asks only when you turn a feature on:

| Permission | Used for |
|---|---|
| Automation (Music / Spotify) | Now-playing controls and artwork |
| Calendar | Upcoming meetings |
| Accessibility | Dropping app windows from the notch, auto-paste from clipboard history |
| Microphone / Camera | Only if a web app you pinned (e.g. a call) asks for it |

The global shortcuts use Carbon hot keys and need no permission.

## Project layout

```
Sources/Perch/
  main.swift, AppDelegate.swift     app entry, menu bar item, shortcuts, perch:// links
  NotchController.swift             the notch panel: hover, clicks, sizing, animation
  NotchModel.swift                  pages, sizes, preferences
  NotchRootView.swift               island shape and page switching
  HomeView.swift, AppPageView.swift, AddAppView.swift, SettingsView.swift
  LiveViews.swift                   compact island views, music, timer, tabs
  FeatureViews.swift                agents, shelf, calendar, quick-ask
  ActivityCenter.swift              decides what the closed island shows
  AgentMonitor.swift                finds AI agents, installs Claude Code hooks
  HookBridge.swift                  hook helper (--hook) and the app's Unix-socket server
  AgentRequests.swift, ApprovalViews.swift   Allow/Deny, questions and replies
  ClaudeTranscript.swift            reads Claude Code session logs incrementally
  ClipboardHistory.swift, Shelf.swift, CalendarWatcher.swift
  SystemHUD.swift                   volume & brightness
  WindowDocker.swift                drop-down Mac app windows (Accessibility)
  WebPool.swift, AppStore.swift     web views, pinned apps, icons
  Snapshot.swift, SelfTest.swift    developer tools
Resources/                          Info.plist, AppIcon.icns
Scripts/                            build.sh, make-dmg.sh, make-icon.swift
```

## Known limits
- Built ad-hoc signed and not notarized yet; macOS may ask for Accessibility again after each rebuild.
- "Sign in with Google" can be blocked inside embedded web views; signing in with email works.
- Browser audio isn't shown as now playing (macOS 15.4+ restricts the system media API).
- Launch at login works when the app is in `/Applications`.

## Roadmap
- Trial + license keys, auto-updates (Sparkle), notarized DMG
- More agents' live progress (Codex, Gemini CLI session logs)
- Reply to an idle Claude session at any time (not only right after it finishes)
- Claude plan usage meter

## License
Copyright © 2026 Muhammad Khubaib Imtiaz. **All rights reserved.**

You're welcome to download the official builds from [Releases](https://github.com/KhubaibKhan4/Perch/releases) and use them on your own Macs, and to read the source here. Copying, modifying, redistributing or selling Perch or its code needs written permission. See [LICENSE](LICENSE) for the full terms.
