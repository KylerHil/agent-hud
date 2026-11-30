# Agent HUD

A tiny native macOS floating panel that shows every running Claude Code and Codex session, in
terminals, editors, the Claude desktop app and the ChatGPT desktop app, what state it's in, and
pings you when one is waiting on you. Quick Answers gathers questions from coding chats and Markdown
plans so you can prepare one reply, copy it, and open the agent to paste and send it.

```
┌ 👁 Agent HUD                       ⌕  ▥  ⚙  ⌃ ┐
│ [ All 6 ][ ● You 2 ][ ● Busy 2 ][ ● Idle 2 ]   │
│ NEEDS YOU 2                                    │
│ ● Claude  web-app  Terminal         waiting 42s│
│   Permission: Bash                             │
│   rm -rf node_modules && pnpm install          │
│ ● Codex   infra  ChatGPT app         waiting 2m│
│ WORKING 2                                      │
│ ● Claude  api-server  VS Code             4m   │
│   Bash · pnpm test auth                        │
│   ↳ ● Explore                              1m  │
│ ● Claude  agent-watch  Claude app         38s  │
│ IDLE 2                                         │
│ ● Claude  docs-site  Terminal         idle 6m  │
│ 3h 12m agent time · 14m waiting    ⌃⌥Space jump│
└────────────────────────────────────────────────┘
```

Swift + SwiftUI, macOS 14+, no dependencies beyond what ships with macOS (`jq` is used by the
hook installer: built into macOS 15+, and installed with the cask on 14). No Dock icon. The only network
request is a daily check of this repo's latest GitHub release, which you can turn off.

## Install

Requires macOS 14 (Sonoma) or later, on Apple silicon or Intel, and [Homebrew](https://brew.sh).

```sh
brew install --cask kylerhil/tap/agent-hud
```

Then:

1. Open **Agent HUD** (Spotlight, or `/Applications`). A panel appears at the top right, and an eye
   appears in the menu bar.
2. Click the **gear** → **Hooks** → **Install Hooks…**, check the diff, then **Apply**. This lets
   Claude Code and Codex report to Agent HUD. It adds entries next to your existing hooks, with a
   backup first. The same from a terminal: `agenthud-report install-hooks`.
3. Restart any Claude Code session that's already running. For Codex, run `/hooks` once and trust
   the Agent HUD entries.
4. Optional: gear → **General** → **Launch at login**.

macOS asks once to allow notifications, and once per terminal app for Automation (used to select
the right tab when you click a session).

**Updates:** Agent HUD checks for a new release daily and, when installed with Homebrew, installs
it in the background (`brew upgrade --cask agent-hud`) and relaunches. It waits until no session
is waiting on you. Turn either off, or **Check Now**, under gear → General → Updates. By hand:
`brew upgrade --cask agent-hud`.
**Uninstall:** `brew uninstall --cask agent-hud`. Add `--zap` to also remove its hooks (with backups),
settings and `~/.agenthud`.

Agent HUD isn't notarized by Apple. The cask clears the download quarantine so it opens normally.
If you install from the zip by hand instead, right-click the app → **Open** the first time.

## How it works

```
Claude Code / Codex hook ──stdin JSON──▶ agenthud-report ──append──▶ ~/.agenthud/events.jsonl
                                                                               │ (tail)
ps/libproc scan (liveness) ──────┐                                             ▼
~/.codex/sessions rollouts ──────┤                                    AgentHUD.app state machine
Claude.app session files ────────┼──────── synthetic events ─────────────────▲
Chat windows (Accessibility, opt-in) ┘
```

- **`agenthud-report`** is what the hooks run. It reduces the hook payload to one small JSON
  line, finds the agent's pid/tty and host app (VS Code, Terminal, iTerm2…) by walking its parent
  processes, and appends it to the log. It prints nothing, always exits 0, and kills itself after
  2 s. Hooks are registered `async`, so the agent never waits on it (~17 ms per call anyway).
- **The app** tails the log, runs a per-session state machine, scans the process table every 3 s,
  and reads Codex rollout logs for sessions its hooks don't cover.

### Sources

Settings → Sources shows each one with its live status, and turns the desktop apps and chats on or off.

| Source | How |
|---|---|
| Claude Code in Terminal, iTerm2, Ghostty, VS Code, Cursor… | hooks; process table for liveness |
| **Claude desktop app** (Code tab) | Claude.app runs its own copy of Claude Code, so the same hooks report it. Its per-session files in `~/Library/Application Support/Claude/claude-code-sessions` add the title, and running/idle from the transcript when hooks don't fire. |
| Codex CLI and IDE extension | hooks; `~/.codex/sessions` rollouts until the hooks are trusted |
| **ChatGPT desktop app** (Codex) | ChatGPT.app runs `codex app-server` with the same `~/.codex`, so its tasks come through the same hooks and rollouts. |
| **Chats in Claude and ChatGPT** (experimental, off by default) | Accessibility: a Stop button in the window means a reply is streaming. Shows *Responding…* then *Reply ready*. Needs Accessibility permission; only window titles and that button are read. |

### States

| State | Set by |
|---|---|
| 🟠 NEEDS INPUT | `PermissionRequest`; `Notification` (permission / elicitation / agent_needs_input); `AskUserQuestion` / `ExitPlanMode`; MCP `Elicitation` |
| 🟢 RUNNING | `UserPromptSubmit`, `PreToolUse`, `PostToolUse*`, `SubagentStart` |
| ⚪ IDLE | `Stop`, `StopFailure` (shown in red), `Interrupt` (Codex), `idle_prompt`, Esc-interrupt detected in the Claude transcript |
| 🟡 STALE | RUNNING, but no events and no transcript writes for 15 min (configurable) |
| 🟣 SEEN | a Claude process alive for 30 s+ with no hook events yet (started before hooks were installed); it disappears when the process exits |
| ENDED | `SessionEnd`, or the agent process disappeared; dropped after 3 min |

Subagents (`SubagentStart`/`SubagentStop`, and tool events carrying `agent_id`) are nested under
their parent session.

**What can't be known:** Codex without trusted hooks shows RUNNING/IDLE only, because its rollout
logs don't record approval prompts. A Codex `app-server` hosts many threads in one process, so a
Codex session ends when its VS Code window's `codex` process exits.

## Coming from AgentWatch

Agent HUD was called AgentWatch. On first launch it moves `~/.agentwatch` to `~/.agenthud`, leaving
a symlink so hooks installed by AgentWatch keep working, and carries your settings over. A banner in
the panel offers **Update…**, which replaces the old hook entries through the usual diff preview.
`make install` removes `~/Applications/AgentWatch.app`.

## Build from source

Needs Xcode 16 or later (or its Command Line Tools).

```sh
make app        # build/AgentHUD.app (signed with your Apple Development certificate, else ad-hoc)
make run        # build and launch from build/
make install    # copy to ~/Applications/AgentHUD.app + ~/.agenthud/bin/agenthud-report, launch
make install-preview # local test build; automatic Homebrew replacement stays disabled
make test       # unit tests
make release VERSION=1.2.0   # publish a release to GitHub and the Homebrew tap (docs/RELEASING.md)
make icon       # regenerate Resources/AppIcon.icns from scripts/make-icon.swift
make help       # everything else
```

On first launch macOS asks to allow notifications. Clicking a Terminal/iTerm2 session asks once
for Automation permission (used to select the right tab).

## Install the hooks

```sh
make hooks-diff        # show exactly what would change; touches nothing
make install-hooks     # backs up, shows the diff, asks y/N, then merges
make hooks-status
```

Or use **Settings → Hooks → Install Hooks…** in the app (same diff preview).

- **Claude Code:** entries are added to `~/.claude/settings.json` under `hooks`, next to any
  hooks you already have. Existing keys, order, and formatting are preserved.
- **Codex:** a new `~/.codex/hooks.json` is created. `config.toml` is **not** modified (your
  `notify` setting is left alone), but it is backed up anyway. If `config.toml` already defines
  inline `[hooks]`, the installer stops, because Codex doesn't allow both in one layer.
  Codex runs new hooks only after you trust them: open Codex, run **`/hooks`**, and trust the
  Agent HUD entries. Until then Agent HUD falls back to the rollout logs.
- Backups: `~/.agenthud/backups/<file>.<yyyyMMdd-HHmmss>.bak`, written before every change.
- Installing twice is a no-op; every hook entry is identified by `agenthud-report` in its command.

## Uninstall

```sh
make uninstall-hooks                     # removes only Agent HUD's entries (diff + confirm)
rm -rf ~/Applications/AgentHUD.app ~/.agenthud
```

Uninstall after install restores `settings.json` byte-for-byte; `hooks.json` is deleted if only
Agent HUD's hooks were in it.

## Using it

- **Sessions / Ports** in the panel header switches between agent sessions and local services.
  Coordinator lives in **Menu**, which shows its waiting approval count. Ports lists TCP listeners by
  host port, process and project folder, plus published ports from the selected local Docker context.
  Search by project, process, PID, address or port; filter Local, Docker or Other. The count menu can
  include bound UDP sockets. Discovery refreshes while the Ports tab is visible and pauses when hidden.
- **Editor internals** keeps VS Code-family helper ports out of All, Local and Other by default.
  Select that filter to inspect them. Claude IDE bridges show their workspace names and
  **Claude IDE bridge · VS Code** labels after validating the live process ancestry and IDE records.
  Other ports owned by the same extension host can share its workspace label. Multi-root windows
  list their workspace folders in the expanded details. Stopping an editor helper can disconnect
  extensions and agent integrations in that editor window.
- **Expand a port** for its bindings, owning PIDs or container, project folder and copy-address action.
  The browser button explicitly opens HTTP on conventional web-development ports; right-click any
  TCP row to choose HTTP or HTTPS. An open port does not establish application health. Project names
  come from project folders, agent workspaces or Compose labels; unidentified services remain visible.
- **Stop** reviews the exact process or container and all its affected ports before acting. Local
  processes get a normal termination request; a process that stays alive offers a separately confirmed
  **Force quit**. Docker uses **Stop Container**, affecting all ports published by that container.
  Process identity and ownership are rechecked before acting. macOS-managed processes, other users'
  processes and Agent HUD itself cannot be stopped here. This feature does not request administrator
  privileges. A supervisor can restart a stopped process; Ports shows the new listener when it returns.
- Docker is optional. Its CLI is discovered in the usual Docker Desktop/Homebrew locations; only local
  Unix-socket contexts are queried. Missing Docker, connection failures and remote contexts leave native
  port discovery available. Process inspection follows the current user's permissions, so the list can
  be incomplete. Unpublished container-only ports are not host listeners and are omitted.

- **Drag** the panel from its header (or the Sessions list); **resize** from its edges or the corner grip. Size and
  position are remembered. The list scrolls.
- **Click** a row to bring its window forward: the exact tmux pane (it switches the attached
  client to that session and window, then brings that terminal forward), the exact Terminal, iTerm2 or
  WezTerm tab (by tty), the
  VS Code/Cursor window that already has the project open (read from the editor's list of open
  windows, so it never opens a second window for a subfolder), the Claude or ChatGPT app, else the
  folder in Finder.
- **The list** runs Needs you, Just finished, Working, Idle. **Just finished** shows a card for each
  session that finished a turn in the last 2 minutes, with the start of its reply and a bar that runs
  down until it moves to Idle; × clears it now. **Simple / Detailed** in the header switches between
  one line per session and rows with the agent, app and latest line (remembered). A small ring on
  each row shows how full its context is and turns orange past 80%.
- **The eye** (top left) hides sessions you have open but aren't using: click it, then Hide on a row.
  Hidden sessions leave the list and menu bar until they end (across restarts) but still notify you,
  and one that needs you comes back. Click the eye again to see them, with Visible to bring one back.
- **Approved commands** switch the row back to Working within a few seconds: Claude sends no hook
  until the command finishes, so Agent HUD watches for the command's shell starting instead.
- **ⓘ** (on hover) or right-click → Show Details opens the session: its prompt, tool calls, files
  changed, time spent waiting on you, context used, subagents, and a timeline of recent events.
  Copy Resume Command gives `cd <folder> && claude --resume <id>` (or `codex resume <id>`).
- **Right-click** also has Open Folder, Copy Session ID, Mute Notifications, Dismiss.
- **⌃** (or **⌥2**) collapses the panel into a pill in the menu bar, just left of the dots. At Full, while something
  needs input the pill names it (`● web-app  Permission: Bash  +1`); otherwise it says what a working
  agent is doing (`● Norco  Reading task-rate-unit.ts`), rotating through them every 5 s. Click the pill to
  expand; the dots still open the menu. The pill starts as Icon only, a capsule colored by the most urgent state;
  gear → General → Menu bar pill switches it to Full or Compact (name only).
- **⌃⌥Space** (or Menu → Find a Session) brings the panel forward with a search field: type to
  filter, ↑↓, Return or ⌘1–9 to jump, Esc to close. Typing a project name also offers **Start** (a new
  Claude session there, in VS Code or your terminal) and **Resume** (earlier conversations by title). **⌃⌥A** shows or hides the panel, and **⌥2** collapses it to the pill and back. Change any of them
  under gear → General → Shortcuts (click, then press the new combination), or turn them off.
- **Everything happens in the panel.** **Menu** in the header has Find, Coordinator, Today's Time, Dashboard and
  Settings; they open inside the panel, which grows to fit and goes back to its size and place when you're done.
  **Today's Time** (also the footer) shows where today's agent time went, by project, in hours and
  decimal hours, with Copy as text for a timesheet. CSV export saves straight to
  Downloads.
- **Coordinator** (the **Coordinator** button in the header, Menu → Coordinator, the menu bar menu, or **⌃⌥C**;
  the button shows how many prompts wait on you there): work with agents directly, in the panel;
  see [Coordinator](#coordinator).
- **Group sessions by project** (gear → General): one row per project instead of one per session,
  so three VS Code sessions in one repo are one row. The row shows the project's most urgent
  session (needs you, then working, then idle) and a colored circle per session. Projects start
  collapsed: click the row to jump to that session, or ▸ to list them all. Tabs and menu bar dots
  count projects; notifications and ⌃⌥Space search stay per session.
- **Rows are named by project**: the git root of the folder the session started in (else that folder).
  When the agent `cd`s deeper, the row shows where it is: `Norco › norco-mobile`.
- **Dashboard** (the chart button, the panel footer, or the menu) opens inside the panel, which grows
  to fit and returns to its size and place when you go back. Ranges: Today, 7 Days, 30 Days, All.
  - Active time, sessions and tokens by project and by day, read from the agents' own transcripts
    (`~/.claude/projects`, `~/.codex/sessions`), so it covers weeks of history, including sessions
    from before Agent HUD ran. Indexed into `~/.agenthud/history-index.json` (the first run reads
    everything, a few seconds; after that only changed files). History is kept even after Claude
    deletes old transcripts.
  - Active time is the time between transcript events, with silences longer than the idle gap
    (5, 10, 15 or 30 min; default 10) counted as breaks. A project's sessions are merged first, so
    parallel sessions count once.
  - Tokens count each API message once: input, output, cache writes and cache reads.
  - Today also shows the live per-session timeline, with time spent waiting on you in orange.
  - Click a project to list its sessions; **Export** writes one CSV row per session (project, start,
    end, active minutes, tokens, model) for checking time against a timesheet.
- **Menu bar:** the eye icon, followed by one colored dot per live session in panel order (🟠 needs input, 🟢 running,
  🟡 stale, ⚪ idle, 🟣 seen without hooks; `+N` past 10), so you can hide the panel and still see
  everything. The menu groups sessions like the panel; click one to jump to it. It also has
  Jump to Next Waiting, Find Session…, Pause Notifications (15 min to tomorrow), and Dashboard.
- **AeroSpace dot order:** with [AeroSpace](https://github.com/nikitabobko/AeroSpace) installed,
  **Sync Dot Order with AeroSpace** (in the menu bar menu or the panel's Menu) orders the dots like your
  VS Code-family windows in AeroSpace's tree. AeroSpace has no way to query that order, so syncing
  briefly steps focus through each window on those workspaces, then restores it. It runs only when
  clicked; **Reset Dot Order** goes back to panel order. Windows are matched by the folder name at
  the end of their title. After a sync each window gets one dot (colored by its most urgent session);
  sync again after you rearrange windows. `AgentHUD --debug-dots` prints which sessions each dot
  stands for.
- **Blue dots** in the menu bar are sessions in Just finished, like the cards.
- **Desk Pets** (off by default; Menu → Desk Pets, in the panel or the menu bar): a small creature per live
  session walks along the bottom of the screen. It reads a book while working, with a small bubble over its head saying what it's doing right now
  ("Editing DeskPets.swift"; turn off with What They're Doing), hops with a "!" when it needs
  you, sparkles when it finishes, and walks home to sleep when idle. Home is a little house labelled with the
  project's dev-server port when one is listening. As its context fills it swells; past ~85% it floats like a
  balloon, and near full it sweats and trembles. While Claude compacts, a press stomps on it; when compaction
  ends the pet springs back to size and the summary pops out as a cube. Its eyes glow faintly in its state color.
  Pets never take clicks: they fade when the pointer comes near. Hold **⌥** over a pet to see what it's doing and
  click to jump to its session, or over a house to open that port (right-click either for more). The same menu
  sets the look (Round Blob, Pixel Critter, Wisp, Tiny Bot), where they roam (Right Side or Whole Width), what
  they do when the pointer comes near (Fade Out, Step Aside, Duck Down; typing in a text field down by them counts
  too, which needs Accessibility), Project Colors and Name Tags (off by
  default), Subagents Follow Along (running subagents trail their pet as little ones) and Idle Pets Nap Together,
  plus the size (Small to Extra Large) and screen. Pets stay out of full-screen apps, screenshots and screen
  shares, and follow Reduce Motion. The compaction press needs the `PreCompact` hook: reinstall hooks once.
- **Notifications** have Show, Snooze 10 min, and Mute Session. "Finished" (off by default, and only
  for turns of 2 min or more) says how long the turn took, what it edited and ran, and whether its
  tests passed, with Show Details.
- **Permissions** (Settings): commands you approve again and again (3+ times in two weeks in a
  project) are offered as allow rules for that project's `.claude/settings.local.json`, with a
  preview first and a backup in `~/.agenthud/backups`. Risky commands are never suggested.
- **Settings:** which sessions to show (terminals, tmux, editors, desktop apps), opacity (the panel
  goes fully opaque on hover), pulse, idle sessions, stale and ended timings, the Claude context
  window (Automatic reads your 1M models from `~/.claude.json`), notifications (needs input, finished, sound, re-remind interval), launch at login.

## Quick Answers

**Menu → Quick Answers** collects open questions from Claude Code and Codex coding transcripts and
associated Markdown plans. Fill in answers beside each question, preview a reply that preserves the
original numbering, then **Copy & open agent** to paste and send it in the agent. **Add plan…** picks
a Markdown file when it wasn't linked in the conversation. Drafts stay local; copying doesn't mark
questions answered or change the plan. See [Quick Answers](docs/QUICK_ANSWERS.md) for supported sources,
detection limits, and the feasibility of future direct replies.

## Coordinator

**Menu → Coordinator** (or **⌃⌥C**, or click a Coordinator session) turns the panel into the Coordinator, grown to
fit (‹ or ⌃⌥C again goes back): pairs and projects on the left (each project a folder of its sessions; one with a
session waiting on you opens by itself), the selected conversation in the middle, and every running agent on the
right. Select text and ⌘C, or right-click a message → Copy; ⋯ → Copy Conversation copies the whole thread.

- A prompt the selected session is waiting on stays pinned above the composer: **⌘Y** allows, **⌥⌘Y** allows for
  the session, **⌘N** denies. **⇧⌘A** (the tray button) opens Approvals: everything waiting on you across sessions
  and pairs, oldest first, with the conversation leading up to each; **J / K** move between them.
- **⌘N** new session, **⇧⌘N** new pair, **⌘.** stops the running turn, **@** in the composer mentions a file.

- **Open in VS Code** lists workspace folders reported by the companion extension, including projects with no agents yet. Select a project and choose **Assign Work**. `make vscode-install` packages and installs the extension; existing windows may need **Developer: Reload Window** once. The **Agent HUD Tasks** Explorer view also lets you assign work and review results without leaving VS Code.
- **Assign Work** starts Claude or Codex in a project (or any folder) under the Coordinator. You chat with it
  there: Return sends; while it works, Codex takes your message into the running turn and Claude runs it next;
  **Stop Turn** interrupts. Permission prompts and questions appear inline with Allow, Allow for This Session
  and Deny. Claude sessions have a permission-mode menu.
- These sessions belong to a small helper, `agenthud-broker`, not to the window: they keep running when you
  close the window, quit Agent HUD or it updates, and reappear when it comes back. Stopped ones can be resumed.
  The helper exits after ten idle minutes.
- **Claude in VS Code, Cursor or Windsurf**: Send opens that exact conversation in the editor with your reply
  typed in (through the Claude Code extension's `…/open?session=&prompt=` link), and puts it on the clipboard too.
  When the conversation is already open in a tab, the extension won't fill it in ("Session is already open"):
  with Accessibility allowed, Agent HUD pastes it into Claude's input itself, but only into an empty field inside
  the Claude panel, never a code editor; otherwise press ⌘V there. Tick **Press Return for me** and it sends too,
  pressing Return only in that editor while it's in front. A reply shows as Delivered once Claude's transcript has it.
- **Existing Codex chats in VS Code**: Send delivers to the live process that owns that exact chat. Idle chats
  start a follow-up; replies during a run steer that turn. The composer says **This Codex chat**. Delivery is
  acknowledged by Codex and confirmed from the same transcript. Your draft stays saved on failure. An uncertain
  reply is never sent again automatically; check the conversation before retrying. This uses Codex's versioned
  local owner/follower protocol; an incompatible update shows an error and preserves the draft.
- **Other sessions started elsewhere** (a terminal or unsupported desktop/editor integrations) are read here: the
  conversation, the prompt it's waiting on, and a report when a turn finishes. **Copy & Open** copies your reply
  and brings their window forward. While one is idle, **Continue a Copy Here** forks the conversation and leaves
  the original alone. Workspace discovery alone does not grant control; Codex replies require a live thread owner.
- **New Pair** puts Claude and Codex on one goal: one plans and builds, the other reviews the plan and each diff,
  until the reviewer approves. By default the pair works in a new git worktree on `pair/<goal>`, stops for you to
  approve the plan, runs your test command after each build, and stops after 3 review rounds or two failing test
  runs. The reviewer's turns are read-only; unexpected changes are preserved and the pair pauses for inspection.
  Running a pair directly in your checkout requires it to be clean. Agent HUD commits each build; nothing
  is merged or pushed until you choose **Merge into your checkout**. Swap roles to let Codex build.

Session rows distinguish **Running**, **Idle**, **Waiting on you**, **Completed**, **Disconnected**, **Failed** and
**Stopped** using broker events and connection evidence. Lost connections show recovery actions. Drafts are saved;
uncertain messages are retained for review and are never replayed automatically after a broker restart.

Current architecture, setup, integration limits and live verification: [docs/COORDINATOR.md](docs/COORDINATOR.md).
The earlier implementation notes are in [docs/Coordinator-Plan.md](docs/Coordinator-Plan.md).

## Testing without agents

```sh
make fake          # ~40 s scripted run: 5 sessions through every state, with subagents
make fake-loop     # repeat forever; Ctrl-C ends the fake sessions
make fake-clear    # end all fake sessions now
AgentHUD.app/Contents/MacOS/Agent HUD --snapshot /tmp/snap   # render the panel, detail, dashboard to PNGs
AgentHUD.app/Contents/MacOS/Agent HUD --snapshot-pets /tmp/pets.png  # every desk pet state on light and dark backgrounds
AgentHUD.app/Contents/MacOS/Agent HUD --history 7             # print the last 7 days of history
AgentHUD.app/Contents/MacOS/Agent HUD --chat <transcript.jsonl>  # print what the Coordinator's chat shows
AgentHUD.app/Contents/MacOS/Agent HUD --snapshot-coordinator /tmp/c.png [project|pair]  # render the Coordinator
```

`fake-events.sh` pipes fake hook payloads through the real reporter. Feed one event by hand with:

```sh
echo '{"hook_event_name":"PermissionRequest","session_id":"t1","cwd":"/tmp/demo","tool_name":"Bash"}' \
  | ~/.agenthud/bin/agenthud-report --agent claude
```

`AGENTHUD_HOME=/some/dir` points the reporter, fake script, and app at a separate log.

## Troubleshooting

- **A session never appears.** `tail -f ~/.agenthud/events.jsonl` while you use the agent.
  No lines means the hooks aren't running: check `make hooks-status`, restart the Claude session,
  and for Codex make sure the hooks are trusted in `/hooks`.
- **Stuck on RUNNING.** Long silent tool calls are normal; after 15 min it shows STALE. Esc-interrupts
  in Claude are detected from the transcript within a few seconds.
- **Stuck on NEEDS INPUT after denying a prompt.** It clears on the next tool batch, turn end, or
  prompt. Right-click → Dismiss removes a row immediately (it comes back with the next event).
- **Clicking a row does nothing.** The first click on a Terminal/iTerm2 session asks to let Agent HUD
  control that app; allow it and click again. If you said no, Agent HUD opens System Settings →
  Privacy & Security → Automation for you. Under tmux, the session has to be attached in some terminal
  (`tmux attach`). To see exactly what a click does, find the session's tty (`tty` in that pane) and run
  `/Applications/AgentHUD.app/Contents/MacOS/AgentHUD --debug-focus /dev/ttys012`.
- **No notifications.** System Settings → Notifications → Agent HUD. With notifications off,
  the sound setting still plays a sound.
- **Panel off-screen.** It returns to the main screen automatically when its saved position isn't
  on any display. `defaults delete local.agenthud.Agent HUD` resets all settings.
- **Log size.** The log rotates at 20 MB to `events.1.jsonl`; only the last 24 h are replayed at launch.

## Layout

```
Package.swift
Makefile
Resources/Info.plist                 LSUIElement, AppleEvents usage string
Sources/AgentHUDCore/              event model, state machine, activity log, tailer, scanners, installer
Sources/agenthud-report/main.swift the hook reporter (+ install/uninstall subcommands)
Sources/agenthud-broker/main.swift the helper that owns Coordinator sessions and pairs
Sources/AgentHUD/                  SwiftUI/AppKit app: panel, detail, search, dashboard, menu bar,
                                     settings, notifications, hotkeys, chat watcher
Tests/AgentHUDCoreTests/           state machine, tailer, scanners, installer
scripts/fake-events.sh
scripts/make-icon.swift              the app icon, drawn in code (`make icon`)
```
