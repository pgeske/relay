# Relay — iPhone app

Native SwiftUI iPhone app (iOS 18+, Swift 6) for [Relay](../README.md).

## What's inside

- **Tasks** — Reminders-style agent to-do list grouped by workstreams, with **Needs you** / **To bump** filters, **Plan** review & approval, **Ship It** / **Not Yet** delivery review, dependencies, untracked sessions, and **+ New Task** with on-device voice dictation, screenshot attachments, and model/thinking picker.
- **Pull Requests** — Every PR lane from Draft to Ready to merge, inline **Fix CI**, Markdown review/CI detail sheets, Slack ask links, one-tap step buttons, and instant jump to the owning agent's chat.
- **Sessions & Chat** — Live SSE chat streaming, Markdown rendering, collapsible thinking & tool calls, interactive `ask` question panels, camera/photo attachments, model switching, on-device Parakeet dictation (`FluidAudio`), and Mac-backed Live Voice calls (`relay voice on`).
- **Multi-host switcher** — Switch cleanly between paired hosts (e.g. Work Mac, Home Lab) like Twitter/Slack accounts. Tasks, PRs, and sessions stay completely separate per host.
- **14 themes** — System, Catppuccin (Frappé, Mocha, Macchiato, Latte), Tokyo Night, Dracula, Nord, Gruvbox Dark/Light, Rosé Pine/Dawn, One Dark, and Solarized Light.

## Build and run

Requires **Xcode** (16+) and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

Generate the Xcode project (gitignored) and build for the iOS Simulator:

```sh
cd ios
xcodegen generate
xcodebuild -project Relay.xcodeproj -scheme Relay \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO build
```

To build, install, and launch on a paired physical iPhone in one command (requires your Apple ID signed in under **Xcode → Settings → Accounts**):

```sh
cd ios
./scripts/deploy.sh
```

The bundle identifier (`com.pgeske.ompremote`) is kept stable so existing installs upgrade in place and preserve paired hosts and settings.

## Regenerating the app icon

The 1024×1024 app icon (`Relay/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png`) is shared with the macOS app and README. Regenerate it anytime with:

```sh
swift ios/scripts/generate-icon.swift
```

## Pairing computers

1. On each computer, install and start the background server:

   ```sh
   relay server install
   ```

2. Run `relay pair` to show a QR code.
3. Scan it using Relay's built-in **Pair via QR Code** scanner (or the iPhone Camera app). Relay adds the host and switches straight to it. Re-pairing the same URL updates its name and token in place.

The QR code encodes:

```
relay://pair?url=<server URL>&token=<token>&name=<host name>
```

Hosts can also be added, edited, tested, and removed manually in **Settings → Hosts**.
