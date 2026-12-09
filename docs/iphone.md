# iPhone app

Reference for the **Relay iPhone app** and the server behind it. For the short overview see [`README.md`](../README.md); for Xcode build steps see [`ios/README.md`](../ios/README.md).

## Multi-host setup & pairing

Relay supports pairing as many computers as you like—for example a work Mac, a personal laptop, and a Linux home lab. The iPhone app keeps each host isolated: tap the host pill in the top-left corner of any tab to switch between hosts cleanly, without mixing tasks, PRs, or sessions.

1. On each computer, start the background server (starts at login and restarts automatically):

   ```sh
   relay server install
   ```

2. Run `relay pair` and scan the QR code either with Relay's built-in **Scan Pairing QR Code** camera or the iPhone Camera app.

The server listens on port `7878` (`RELAY_PORT` to override), accepts connections only from loopback, private LAN, and Tailscale addresses, and requires the bearer token in `~/.config/relay/token` for every API call (including Tasks, Pull Requests, Sessions, and Live Voice). `relay pair` automatically prefers the machine's Tailscale address so your phone can reach it away from home.

### Login shell environment

Because the background server starts outside an interactive terminal, on startup it asks your login shell (`$SHELL -l -i`) for its environment and applies it to tmux's global environment so agent tabs see exports from `~/.zshenv`, `~/.zprofile`, `~/.zshrc`, etc. While resolving, `RELAY_RESOLVING_ENVIRONMENT=1` is set so shell startup scripts can skip slow interactive steps. Run `relay server install` again after changing shell startup files.

## What works from iPhone

- **Tasks:** Full workstream view, **Needs you** / **To bump** filters, plan review & approval, **Ship It** / **Not Yet**, task creation with voice dictation & screenshots, rename, dependencies, block/unblock, and untracked session tracking.
- **Pull Requests:** All PR lanes with lane filters, status rows, inline **Fix CI**, clickable Markdown write-ups for agent reviews & CI fixes, Slack ask links, and one-tap next-step buttons.
- **Sessions & Chat:** Live SSE conversation streaming, Markdown, thinking/tool call inspection, `ask` interactive choice panels, photo/camera attachments, model & thinking-level switching, and on-device Parakeet dictation.
- **Seamless session handoff:** Tapping any task's or PR's chat opens its live session right inside the iPhone app—or automatically reopens a closed session on the host and jumps straight into chat without stealing focus on the Mac's desktop terminal.

## Live voice (Mac only)

Live voice calls are an optional, Mac-only feature that is **off by default**. Enable it with `relay voice on` (disable with `relay voice off`); when off, the phone hides the call button for that host.

When enabled, tapping the waveform button in an empty chat composer starts a live audio call backed by omp's `/live` mode. During a call, Relay temporarily routes macOS default audio through two [BlackHole](https://existential.audio/blackhole/) loopback devices and streams 24 kHz PCM over WebSocket, restoring your devices automatically when you hang up or disconnect.

One-time Mac setup:

```sh
brew install ffmpeg sox switchaudio-osx
brew install --cask blackhole-2ch blackhole-16ch   # then: sudo killall coreaudiod
```

The first call prompts macOS for microphone access for `relay`; click Allow. `omp` also needs a ChatGPT (Codex) sign-in for `/live`.
