# Perch

**A Dynamic Island for your Mac's notch.** Pin apps like Claude and ChatGPT to the notch, watch your AI coding agents work in real time, control music, park files, join meetings and paste from your clipboard history, all from the top of your screen.

Macs without a notch get a virtual one.

![Home](docs/screenshots/home.png)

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
- Optional one-click Claude Code hooks for instant "needs your approval" alerts. These are added to `~/.claude/settings.json` with a backup saved first, and can be removed from the same screen.

![Agents](docs/screenshots/agents.png)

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
open build/Perch.app
```

For development:

```bash
swift build
.build/out/Products/Debug/Perch                     # run
.build/out/Products/Debug/Perch --snapshot /tmp/p   # render every UI state to PNGs
.build/out/Products/Debug/Perch --selftest          # parsing / settings tests
.build/out/Products/Debug/Perch --claude-status     # what Perch reads from recent Claude Code sessions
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
  AgentMonitor.swift                finds AI agents, Claude Code hooks
  ClaudeTranscript.swift            reads Claude Code session logs incrementally
  ClipboardHistory.swift, Shelf.swift, CalendarWatcher.swift
  SystemHUD.swift                   volume & brightness
  WindowDocker.swift                drop-down Mac app windows (Accessibility)
  WebPool.swift, AppStore.swift     web views, pinned apps, icons
  Snapshot.swift, SelfTest.swift    developer tools
Resources/                          Info.plist, AppIcon.icns
Scripts/                            build.sh, make-icon.swift
```

## Known limits
- Built ad-hoc signed and not notarized yet; macOS may ask for Accessibility again after each rebuild.
- "Sign in with Google" can be blocked inside embedded web views; signing in with email works.
- Browser audio isn't shown as now playing (macOS 15.4+ restricts the system media API).
- Launch at login works when the app is in `/Applications`.

## Roadmap
- Trial + license keys, auto-updates (Sparkle), notarized DMG
- More agents' live progress (Codex, Gemini CLI session logs)
