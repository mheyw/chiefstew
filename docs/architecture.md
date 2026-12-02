# How Chief Stew works

Chief Stew is a macOS 14+ menu-bar app, written only in Swift and built with SwiftPM (no Xcode project). It **displays** what's in flight in the repos you register, and what needs you. It never runs builds or changes a repo. No network listeners and no telemetry. The one network access is checking Chief Stew's own repo for updates.

```
 your repo                         Chief Stew.app                          you
 ─────────                         ──────────────                          ───
 status (engine or command) ──(~60 s)─▶ StatusClient ─┐
 sweep command  ──(15 min)───────▶                ├─▶ Board.make ─▶ menu bar + panel
 scripts ─ chiefstew emit ─┐                      │        │
 Claude Code hooks ────────┴─▶ inbox/ ─▶ InboxReader ─▶ EventState ─▶ events.jsonl
                                                (AgentTracker, EventGates)
                                Board.make ─▶ NotificationPlanner ─▶ notifications
```

- **Status is the truth; events are hints.** A missed event is corrected at the next poll. The exception is agent state (who's asking a question), which only events carry.
- **Show facts, not guesses.** The panel shows what git, the repo's files or Claude Code itself say, and leaves a line out rather than infer it. Whether a Claude Code session is working or idle comes from Claude Code's own session list (`claude agents --json`, local and read-only), read with each status poll and when the panel opens: the Stop hook fires when the main turn ends, even while background agents keep working, so hooks can't tell. Hooks still say which session is asking a question. If `claude` can't be found or read, the panel says nothing about agents working. A task count shows once a task is ticked (none ticked is usually a plan still being written), and a lane only when the repo states one.
- **Needs you means yours.** A teammate's build that's closed but not merged (judged by commit authors against this clone's `user.email`) is listed under Teammates and gets one passive notification, with no banner or sound, which is withdrawn when it merges or after a day. When authorship can't be told, the build counts as yours. Merged is judged against origin's default branch as well as the local main, which nobody pulls while on a build branch, and a squash merge counts. Anything known only from origin says when the clone last fetched.
- **Events are facts; Chief Stew decides.** Emitters say what happened and never decide what to notify. Each fact has one producer: agent events come only from Chief Stew's own Claude Code hooks, and a repo's scripts send only what only they know (phases, gates, closing). Everything Chief Stew knows from events is `EventState`, a fold over them in order, and the board and its one `NotificationPlanner` are the only place notifications come from. Every event handled is appended to `events.jsonl`, and launch replays it, so state after a relaunch is exactly state before it, and the journal is what to read when state looks wrong. `agents.json` is only a snapshot.
- **The panel notifies; the window explains.** The panel is what needs you, what's broken and what's moving. The roadmap (a repo's plan read from git, contract § 4c) and detail such as every leftover live in the Chief Stew window, opened from the panel. The roadmap shows only what the file and status say: groups keep the file's order and get counts, never a derived label or a predicted date, and status wins for any build it reports.
- **The contract** is [event-contract.md](event-contract.md). A repo takes part with an optional `.chiefstew.json` naming its status and sweep commands, events from its scripts through the bundled `chiefstew emit`, and nothing else. Claude Code hooks are installed once for all repos, by Chief Stew.
- **Setting up a repo** is the Add Repo wizard. You pick a git repo and install the Claude Code hooks for every repo with one click. Then, optionally, **Run setup prompt** with your coding agent: it describes the repo's workflow in `.chiefstew.json` (data, not code; [workflow.md](workflow.md)) and verifies it with `chiefstew check`, and the wizard shows the result live. Agent-first: you never have to write the file yourself.

## Code

| Module | What's in it |
|---|---|
| `ChiefStewCore` | The contract types (`Event`, `StatusReport`, `SweepReport`), `RepoConfig`, the workflow engine (`WorkflowSpec`, `WorkflowEngine`, `WorkflowCheck`, `WorkflowInit`), `StatusClient`, `CommandRunner` (timeouts; never hangs on inherited pipes), `InboxReader`/`InboxWatcher`, `EventState` (`AgentTracker`, `EventGates`, `EventJournal`), the pure `Board.make` reducer, `NotificationPlanner`, `Emitter`, `ClaudeHooks` (the hook installer), `SetupPrompt`, `SourceUpdate`, the roadmap (`RoadmapSpec`, `RoadmapReader`, `RoadmapPlan`, and `RepoView` for the window), and the plan (`Build` and `BuildList`, `PlanSpec`, `PlanReader`, and `BuildGraph`, which joins the plan with status and computes unlocks and conditions). All of it is unit-tested. |
| `ChiefStewUI` | The panel, the window's pages and the menu-bar label, as pure functions of a `Board`, rendered offscreen in tests |
| `ChiefStew` | The app: `AppModel` (polling, inbox, notifications, updates), Settings, the Add Repo wizard |
| `chiefstew-cli` | The bundled `chiefstew` command: `status`, `plan` and `ready` (contract JSON for agents), `roadmap`, `check`, `init` and `prompt` (setup), `me` (who "me" is for claims), `emit` (repo scripts), and `hook` (Claude Code) |

## Decisions that hold

- **The repo owns the data, as files in git; Chief Stew presents it.** A repo's own tooling (its hooks, scripts and agents) writes and commits what Chief Stew shows: progress files, the roadmap or plan, claims, branches. Chief Stew reads them from local git and the worktrees, with no network and no writes, and nothing needs a live connection to Chief Stew for the data to exist or be right. So teammates take part through what their tooling writes, without installing the app. Commands (`status`, `plan.command`, `claims.command`) are escape hatches for data that can't be described as files, never the recommended route; events only make Chief Stew look sooner, except agent state, which is this machine's, not the repo's. Full value needs the repo's workflow to write these files; a repo with none still gets agents, and each step up (`check` says which) adds a file.

- Swift only, with no daemon. A background service (a supervisor that restarts processes, or a reaper that cleans them up) would only be added if real use shows a need.
- The app never runs cleanup. It shows the commands and copies them.
- No Dock icon, even with the window open: it comes forward like Settings (`WindowFront`). A Dock icon would bring a ⌘Q that quits the whole menu-bar app.
- There are no Live Activities, because on macOS they need an iPhone app, a server and a paid developer account.
- **Distribution is source-based.** Each Mac builds its own copy (`./build.sh install`), so there's no Apple Developer account, no notarization and no Gatekeeper warnings. That suits a team of developers. A product for non-developers would switch to Developer ID signing, notarization and a download-based updater.
- **Main-actor code hands Apple APIs no plain callbacks.** Each Mac builds with its own Swift, and compilers differ on whether such a callback is main-actor; where one says it is, a call from a background queue traps at runtime. Use the async API, or mark the callback `@Sendable` when ordering needs it queued synchronously (`Notifier.post`).
- **Updates are releases.** `./release.sh X.Y.Z` tags `vX.Y.Z`. Installed copies fetch Chief Stew's own repo hourly (its only network access; watched repos are never fetched), then build and install the newest release tag while you're not using the app. Updates are a progressive enhancement: a copy built from a zip, or without repo access, works fully and just doesn't update.

