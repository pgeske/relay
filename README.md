<p align="center">
  <img src="ios/Relay/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="112" alt="Relay">
</p>

<h1 align="center">Relay</h1>

<p align="center">
  <b>An agent-driven to-do list and PR command center for your coding agents — on Mac, terminal, and iPhone.</b>
</p>

<p align="center">
  Tasks that agents keep up to date · Pull requests lined up to merge · Native Mac &amp; iPhone apps · Multi-host switching
</p>

---

Running five coding agents at once is easy. Remembering which one finished, which one is waiting on your answer, and which PR is ready to merge is not.

**Relay** turns your [omp](https://github.com/can1357/oh-my-pi) sessions into a calm, agent-driven task manager across your computer and your phone—always showing **what's moving, what's stuck, and what needs you**.

| | |
|---|---|
| ✅ **[Tasks](#-tasks)** | An agent-driven to-do list grouped automatically into projects. Agents update status, submit plans for approval, and deliver finished work for you to ship. |
| 🔀 **[Pull requests](#-pull-requests)** | Every open PR lined up from draft to ready-to-merge, with one-tap agent reviews, CI fixes, feedback follow-ups, and Slack approval drafts. |
| 📱 **[iPhone app](#-iphone-app)** | Full Tasks, PRs, and live agent Chat from anywhere on Tailscale or LAN—with Twitter-style multi-host switching, voice dictation, and live voice calls. |
| 🖥️ **[Terminal & Mac app](#️-terminal--mac-app)** | Isolated tmux tabs (`relay`) plus a native macOS app (`Relay.app`) with an embedded Ghostty terminal and 14 color themes. |

```mermaid
flowchart TB
  you(("🙂 You"))
  mac["💻 Relay Mac App<br/>Tasks · PRs · Embedded Terminal"]
  phone["📱 Relay iPhone App<br/>Switch between Mac / Home Lab hosts"]
  server["⚡ relay server<br/>Live SSE board · Session API · Voice"]
  tabs["🖥️ omp agent tabs<br/>isolated tmux server"]
  gh[("GitHub")]

  you --> mac
  you --> phone
  mac --> server
  phone -- "Tailscale / LAN + Bearer token" --> server
  server <--> tabs
  server <--> gh
```

---

## 🚀 Quick start

```sh
curl -fsSL https://raw.githubusercontent.com/pgeske/relay/main/install.sh | sh
relay                   # start your agents (creates the relay tmux session)
relay server install    # run the background server for Mac + iPhone
relay board             # open Relay.app on macOS (or prefix B inside relay)
relay pair              # show a QR code to pair your iPhone
```

Requires [tmux](https://github.com/tmux/tmux) and `omp` on your `PATH`. The CLI and server run on macOS and Linux (Apple Silicon / Intel, arm64 / x64). The native Mac app requires macOS 26+.

---

## ✅ Tasks

A **task** is one outcome you want done—a feature, bug fix, rollout, investigation, or follow-up—spanning as many agent sessions and pull requests as it takes.

- **Calm, Reminders-style list.** Open tasks automatically group into projects and sub-projects (workstreams), sorted with anything waiting on you at the top. Filter pills (**All**, **Needs you**, **To bump**) appear whenever action is needed.
- **Agents keep cards current.** Relay reads active and finished sessions with a fast model (`@smol`) so cards never go stale. Agents report directly at key handoffs: starting a task, submitting a plan, waiting on you or others, and delivering finished work.
- **Plans & Ship It.** Tasks can pause for your **Approve Plan** before execution, and finished work waits in **Ready to ship** until you review what was done and tap **Ship It** (or **Not Yet** to jump straight back into the session).
- **Dependencies & prioritization.** Link prerequisite tasks (**Waits on** / **Blocks**); tasks that unblock other work automatically surface first in **Needs you**.
- **Dictate & attach screenshots.** Jot down a task by typing, dictating, or pasting/attaching screenshots—Relay titles it automatically and starts an agent on your chosen model and thinking level.

```mermaid
flowchart LR
  idea["💡 New task"] --> work["🔎 Agent researches<br/>and plans"]
  work --> plan(["✅ You approve<br/>the plan"])
  plan --> doing["🛠️ Agent executes<br/>and opens PRs"]
  doing --> ship(["🎁 Ready to ship"])
  ship -- "Not yet" --> doing
  ship -- "Ship it" --> done["🚀 Shipped"]
```

---

## 🔀 Pull requests

Open pull requests line up by how close they are to shipping:

| Lane | Meaning | Next step |
|---|---|---|
| **Draft** | Still in progress | — |
| **Agent review** | Ready, awaiting an automated reviewer pass | **Review** |
| **Changes requested** | Unanswered reviewer comments or change requests | **Address Feedback** |
| **Human review** | Waiting on teammate approvals | **Ask for Approval** → **Bump** |
| **Approved · blocked** | Approved, waiting on CI, merge gates, or branch freeze | **Fix CI** / resolve blocker |
| **Ready to merge** | Approved and green | **Merge** |

Every action routes to the omp session that owns the PR so context stays intact. Red CI offers **Fix CI** in any lane. Slack asks, bumps, and GitHub replies are always **drafted** for you to review and send. Proactive automation (`autoPr` in `~/.config/relay/board.json`) can automatically run reviewer agents, fix findings, retry/fix failing CI, and address new feedback.

---

## 📱 iPhone app

The native SwiftUI iPhone app (`ios/`) brings the full Relay workflow to your pocket over Tailscale or your local network:

- **Tasks, Pull Requests, and Sessions tabs** with live Server-Sent Events streaming, badges for everything waiting on you, and one-tap jumps from any task or PR directly into its agent chat (automatically reopening closed sessions when needed).
- **Twitter-style multi-host switcher.** Pair your work Mac, personal laptop, and home lab (`relay pair` + in-app QR scanner or Camera app). Each host stays completely separate—tap the host pill in the top corner to switch cleanly between computers without mixing tasks or PRs.
- **Rich agent chat.** Live streaming Markdown, collapsible thinking blocks and tool calls, interactive `ask` question cards, camera & photo attachments, model & thinking-level switching, on-device voice dictation (Parakeet via FluidAudio), and Mac-backed **live voice calls** (`relay voice on`).
- **14 themes** matching the Mac app (System, Catppuccin Frappé/Mocha/Macchiato/Latte, Tokyo Night, Dracula, Nord, Gruvbox Dark/Light, Rosé Pine/Dawn, One Dark, Solarized Light).

See [`ios/README.md`](ios/README.md) to build and install with Xcode, and [`docs/iphone.md`](docs/iphone.md) for server, pairing, and voice details.

---

## 🖥️ Terminal & Mac app

Running `relay` opens an isolated tmux server (`tmux -L relay`) with Relay's bundled config—never touching your `~/.tmux.conf` or existing tmux sessions. Each tab runs an omp agent with a live status indicator.

| Keys | Action |
|---|---|
| `Ctrl+N` | New agent tab in the current directory |
| `Ctrl+K` | Fuzzy-pick a tab with live status |
| `Ctrl+Shift+K` | Close all idle agent tabs |
| `Alt+Shift+[` / `]` | Previous / next tab |
| `Ctrl+]` | Zoom the current pane |
| `Ctrl+B` or `Ctrl+A` | tmux prefix (`d` detach, `&` close tab, `B` open Relay.app) |

`relay board` opens **Relay.app** on macOS (built with SwiftUI + embedded libghostty terminal, installed to `~/Applications`). Full Mac app reference: [`docs/board.md`](docs/board.md).

---

## 🤖 Agent CLI & skill

Relay installs an `omp` skill (`~/.omp/agent/skills/relay`) so agents automatically track tasks and PR milestones:

```sh
relay task new "Roll out the cache"          # register a task for this session
relay task plan --summary - < plan.md        # submit plan for approval
relay task update --blocked-on me --reason "Which region goes first?"
relay task done --summary - < done.md        # mark ready to ship
relay task --json                            # machine-readable task board
relay board --json                           # machine-readable PR board
```

---

## 📋 Commands

```
relay                    Open relay terminal multiplexer
relay board              Open Relay.app on macOS (relay board --help)
relay task               Inspect or update tasks (relay task --help)
relay pair [address]     Print a QR code to pair this computer with the iPhone app
relay server             Run the server in the foreground
relay server install     Install & start the background server at login
relay server uninstall   Stop and remove the background server
relay server status      Check background server status
relay voice [on|off]     Enable or disable Mac live voice calls (off by default)
relay close-idle         Close idle agent tabs
relay update             Upgrade relay and Relay.app to the latest release
relay reload             Re-apply relay's tmux config to the running session
relay version            Print the installed version
```

---

## 🧑‍💻 Development

Relay's CLI and server are TypeScript compiled into a standalone binary with [Bun](https://bun.sh):

```sh
bun install
bun run dev                  # run from source
bun run typecheck
bun test
bun run build                # dist/relay
macos/scripts/build.sh       # build & install ~/Applications/Relay.app (macOS 26+ CLT)
swift ios/scripts/generate-icon.swift   # regenerate the 1024px AppIcon.png
```

`RELAY_TMUX_SOCKET` and `RELAY_PORT` isolate a development instance beside your live Relay.

To build the iPhone app, see [`ios/README.md`](ios/README.md). To cut a release, bump `version` in `package.json`, commit, and push a matching `vX.Y.Z` tag.

## License

MIT
