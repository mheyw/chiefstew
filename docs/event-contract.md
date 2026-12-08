# Chief Stew contract (v1)

How a repo tells Chief Stew what's in flight and what needs its owner. Any repo can take part. Nothing here depends on a particular language, build tool or agent. Chief Stew's Add Repo wizard embeds this file, and [workflow.md](workflow.md), in the setup prompt it generates.

Chief Stew learns about a repo in two ways:

| | What | Role | Who does the work |
|---|---|---|---|
| **Status** | A read-only command in the repo that prints JSON (§4), plus an optional sweep (§5) | **Truth**: what the panel shows | Chief Stew runs it about once a minute |
| **Events** | One small JSON file per event, dropped in an inbox folder (§2–3) | **Hints**: fast, and may be lost or duplicated | Claude Code hooks (installed by Chief Stew) and, optionally, the repo's own scripts |

Events mostly just make Chief Stew re-read status sooner, so a lost or duplicated event is corrected by the next poll. The one exception is agent state (§3.3), which comes from events alone.

Everything is local: files and child processes. There are no sockets, no listeners, no network calls and no telemetry. Chief Stew never changes a repo.

A repo can do any subset:

| Repo provides | Owner sees |
|---|---|
| Nothing | Its agents: which session is asking a question or needs permission (from Chief Stew's own Claude Code hooks), and which is working (from Claude Code's own session list). |
| A status command | Its builds as well: phases, gates waiting for sign-off, tasks, parked and unmerged work |
| A sweep command | Leftovers too: leaked databases or stacks, stray processes and routes |
| Events from its scripts | Gates and phase changes appear at once, not at the next poll |
| A roadmap description | The plan around its builds: what's shipped, what's marked next and what's still to come (§4c) |
| Links between planned builds | What each build waits for, and what can start now, for people and agents (§4d) |

## 1. Locations

| Path | Owner | Meaning |
|---|---|---|
| `~/Library/Application Support/Chief Stew/` | Chief Stew | The home folder. `$CHIEFSTEW_HOME` overrides it (for tests and dev runs); emitters must honour the same variable. |
| `…/inbox/` | Chief Stew creates it on first launch | If it **exists**, Chief Stew is **installed**. Emitters never create it. |
| `…/alive` | Chief Stew touches it every 60 s while running **and allowed to post notifications**. It deletes the file on quit, or when permission is off. | If its mtime is **under 180 s old**, Chief Stew is **running** and will notify. |
| `…/waiting/<session>` | `chiefstew hook` writes it when a session asks for input and removes it on the session's next sign of life; Chief Stew keeps it in step for other emitters. One empty file per agent session that needs input | Lets a hook that runs on every tool call skip all work unless something is waiting (`agent.active`, §3.2). The name is the session ID reduced to `[A-Za-z0-9_-]`, at most 128 characters (`session` if nothing is left). |
| `…/events.jsonl`, `…/events.1.jsonl` | Chief Stew | The journal: every event handled, one §3.1 JSON object per line. Replayed at launch to rebuild agent state; read it when state looks wrong. Rotated at 4 MB. |
| `/Applications/Chief Stew.app/Contents/Helpers/chiefstew` | Chief Stew | The bundled command: `chiefstew hook …` for Claude Code hooks and `chiefstew emit …` for repo scripts (§2.1). |

## 2. Emitter rules

1. **Skip silently** if the inbox folder doesn't exist.
2. **Write atomically:** write `inbox/.<name>.tmp`, then `rename` it to `inbox/<name>`. The name is `<unix-ms>-<pid>-<4 random hex>.json`, e.g. `1790776931123-48211-9f3a.json`. Chief Stew ignores dotfiles and anything not ending in `.json`, and reads only regular files.
3. **Never fail the caller.** Emitting is best effort. Every error is swallowed; at most one line goes to stderr.
4. **Keep files small:** one JSON object, UTF-8, under 16 KB. `message` is at most 200 characters.
5. **Notifications:** an emitter that also shows its own desktop notification **skips it while Chief Stew is running** (fresh `alive`), so the owner gets one notification, not two. If Chief Stew is installed but not running, the emitter notifies as it always did, so nothing is lost.

### 2.1 The easy way: `chiefstew emit`

A repo's scripts don't need their own emitter. The bundled command follows all the rules above:

```sh
CS="/Applications/Chief Stew.app/Contents/Helpers/chiefstew"
[ -x "$CS" ] && "$CS" emit gate.waiting --build 012 --gate review --slug my_feature
```

Flags: `--build`, `--gate`, `--phase`, `--slug`, `--lane`, `--message`, `--session`, `--agent`, and `--repo <folder>` (default: the git checkout of the current folder). An invalid event is reported on stderr and not written. It always exits 0. Keep the `[ -x ]` guard so the script still works for anyone without Chief Stew.

## 3. Events

### 3.1 Shape

```json
{
  "v": 1,
  "id": "3f6c1e0a-…",
  "ts": "2026-09-30T14:02:11.123Z",
  "kind": "gate.waiting",
  "repo": "/Users/you/my-app",
  "worktree": "/Users/you/my-app/.claude/worktrees/feature-x",
  "build": "012",
  "slug": "feature_x",
  "phase": 3,
  "gate": "review",
  "session": "5c1e…",
  "agent": "claude-code",
  "message": "optional human text"
}
```

| Field | Type | Required | Notes |
|---|---|---|---|
| `v` | int | yes | `1`. Any other value is skipped and logged. |
| `id` | string | no (recommended) | Unique per event, e.g. a UUID; at most 64 characters. A copy with an `id` already handled is ignored. `chiefstew emit` and `chiefstew hook` set one. |
| `producer` | string | no | Who sent it: `chiefstew-hook`, `chiefstew-emit`, or the sender's own name. Chief Stew uses it to spot a repo re-sending the agent events its hooks already send, and says so in Settings and `chiefstew check`. |
| `ts` | string | yes | ISO 8601 with a zone. If it can't be parsed, the file's mtime is used instead. |
| `kind` | string | yes | See §3.2. Unknown kinds are ignored, so the contract can grow. |
| `repo` | string | yes | Absolute path of the repo's **main** working tree (the parent of `git rev-parse --path-format=absolute --git-common-dir`). Must match a repo registered in Chief Stew. |
| `worktree` | string | no | Absolute path of the checkout the event came from (its git top level), if it differs from `repo`. It must lie inside `repo`, or it's ignored. |
| `build` | string | per kind | The build's ID as the status command reports it (`num`, §4), e.g. `"012"`. |
| `slug` | string | no | e.g. `feature_x`. |
| `lane` | string | no | A repo-defined route name, e.g. `full` or `fast`. |
| `phase` | int | per kind | 1-based. |
| `gate` | string | per kind | The repo's own gate name: lowercase `[a-z0-9_-]`, 1–32 characters. |
| `session` | string | per kind | The agent's session ID (Claude Code's `session_id`). |
| `agent` | string | no | `claude-code`, `codex`, … Shown as "Claude", "Codex", or the name capitalised. |
| `notification_type` | string | no | Passed through from Claude Code's Notification hook when present (`permission_prompt`, `elicitation_dialog`, `idle_prompt`, …). Chief Stew uses it to tell a question from a reminder (§3.3). |
| `host_app`, `host_pid`, `tty` | string, int, string | no | The app running the agent's session (e.g. `com.mitchellh.ghostty`), its process ID and the terminal device. `chiefstew hook` records them by walking up from the hook's process; **Go to session** uses them to bring that app forward. |
| `message` | string | no | At most 200 characters. |

Unknown fields are ignored.

### 3.2 Kinds

| Kind | Required beyond the base | Typically sent by | Effect in Chief Stew |
|---|---|---|---|
| `phase.started` | `build`, `phase` | The repo's scripts | Refresh status |
| `phase.done` | `build`, `phase` | The repo's scripts | Refresh status |
| `gate.waiting` | `build`, `gate` | The repo's scripts | Refresh status. For a repo whose status can't show the gate (not registered, not read yet, or failing), the gate is shown and notified from events until `gate.approved` or `build.closed`. |
| `gate.approved` | `build`, `gate` | The repo's scripts | Refresh; stops reminders for that gate |
| `build.closed` | `build` | The repo's scripts | Refresh |
| `agent.needs_input` | `session` | Claude Code **Notification** hook | **Needs you** (§3.3) and notify, unless it's an idle reminder or an auth notice |
| `agent.stopped` | `session` | Claude Code **Stop** hook | Records last activity; refresh; clears needs-input |
| `agent.resumed` | `session` | Claude Code **UserPromptSubmit** hook | Clears needs-input |
| `agent.active` | `session` | Claude Code **PostToolUse** hook, **only while `waiting/<session>` exists** (the hook then removes it) | Clears needs-input: a tool ran, so a permission prompt was answered |
| `agent.ended` | `session` | Claude Code **SessionEnd** hook | Forgets the session, so a closed tab no longer "needs you" |

A session's `repo` is the project it was started in (Claude Code's `CLAUDE_PROJECT_DIR`), not wherever it last changed directory to.

Chief Stew installs the five Claude Code hooks itself, into `~/.claude/settings.json`, so they cover every repo. A repo doesn't need to add them. Each hook runs `chiefstew hook notify|stop|prompt|active|end`, prints nothing, always exits 0, and does nothing if Chief Stew is gone. **One producer per fact:** a repo shouldn't send agent events from its own hooks. (If it does, a second copy of the same kind from the same session within 3 s is ignored, but that's a safety net, not a design.) Events state facts; deciding what to show and notify is Chief Stew's alone, so emitters never post notifications while Chief Stew is running (§1, `alive`).

### 3.3 Agent state (the one thing events own)

Status knows nothing about agent sessions, so Chief Stew keeps a small per-`session` record built from events alone:

- `agent.needs_input` sets **needs input**, with its `message`.
- Any later event from the same session (by `ts`), other than another `agent.needs_input`, clears it.
- Not every Notification is a question. With `notification_type` `idle_prompt` (Claude Code's reminder 60 s after a turn ends) or `auth_success`, or with no type and the message `Claude is waiting for your input`, the event changes nothing: the Stop before it already showed the session as idle.
- `agent.ended` removes the session.
- A needs-input record older than 8 h expires, and a session with no events for 24 h is forgotten.
- Agent state is saved to `…/agents.json`, so it survives a relaunch or an update.
- A session belongs to a build when its `worktree` (or `repo`) **equals** that build's checkout (a status row's `worktree`), or its own `folder` for a build that has one. Rows that share a build ID count as one build with several checkouts. A checkout that two builds report, or that a build with a `folder` sits in, belongs to none of them, since it can't say which one a session is on. While Claude Code says it's working, each of those builds in flight says "Claude working in `<repo>`" instead, so there's no extra row and no guess. Otherwise the session shows as "Claude in `<folder name>`": when it needs input, or, in a registered repo, while it's working, unless the panel already lists builds from that repo that aren't parked (they say where the work is; from v0.2.26).

### 3.4 Chief Stew's reading rules

- It reads the inbox on start and on every change to the folder, sorted by `ts` then filename. It deletes each file once handled.
- A malformed file (bad JSON, over 16 KB, missing required fields, wrong `v`, not a regular file) is logged with its first 200 bytes through `os_log` and deleted. It never causes a crash.
- Events older than 24 h at read time are dropped.
- Duplicates are harmless: a copy with an `id` already handled is ignored.
- Every event handled is appended to the journal (§1). At launch, Chief Stew replays the last 24 h of it to rebuild agent state and event-only gates.

## 4. Status

### 4a. Where status comes from: `.chiefstew.json`

`.chiefstew.json` at the repo root, committed with the repo and read as JSON5, gives Chief Stew status in one of two ways.

**A `workflow` description (preferred).** The repo describes where it writes things down: which branches, worktrees or folders are builds, and which files and sections hold their state, phases, gates and tasks. Chief Stew's built-in engine produces the status below. It's data: no code from the repo runs. The format is in [workflow.md](workflow.md); `chiefstew check` explains what the engine found, and `chiefstew status` prints the result.

```json5
{ "v": 1, "workflow": { "builds": { "from": "branches", "branch": "feature/{slug}" }, "state": { "file": "STATUS.md" } } }
```

**A `status` command (the escape hatch),** for a process a description can't express:

```json
{
  "v": 1,
  "name": "My app",
  "status": ["node", "scripts/status.ts", "--json"],
  "sweep": ["./bin/sweep", "--json"]
}
```

- Each command is an **argv list**, run directly with no shell, with the repo as the working directory.
- argv[0] `node` means the owner's Node, found through their login shell. A program containing `/` is taken relative to the repo. Anything else is looked up on the owner's login `PATH`.
- `sweep` and `name` are optional.
- `id` (optional) is the repo's stable ID, a slug such as `my-app` (letters, digits, `.`, `_`, `-`). It defaults to the repo folder's name. Unlike `name` (shown to people), it names the repo in `chiefstew plan` output and in links from other repos (§4d). An invalid `id` is reported by `chiefstew check` and the folder's name is used.
- Use `workflow` or `status`, not both.
- `roadmap` (optional) can sit alongside either, or neither (§4c). So can `plan`, `claims` and `ready` (§4d; `claims` and `ready` from v0.2.22).
- No `.chiefstew.json`: the repo is watched for **agents only**.

**Commands must be read-only.** No network (no `git fetch`), no writes, no locks. Chief Stew sets `GIT_OPTIONAL_LOCKS=0` and `NO_COLOR=1`, and kills a status call after 20 s and a sweep after 60 s.

### 4b. Output

The status command prints one JSON object to stdout and nothing else:

```json
{
  "v": 1,
  "generatedAt": "2026-09-30T14:02:12.456Z",
  "repo": "/Users/you/my-app",
  "builds": [
    {
      "num": "012",
      "slug": "feature_x",
      "branch": "feature/x",
      "worktree": "/Users/you/my-app/.claude/worktrees/feature-x",
      "merged": false,
      "lastCommitAt": "2026-09-30T13:40:02Z",
      "behind": 4,
      "flags": [],
      "state": "Plan ready — waiting on review",
      "lane": "full",
      "parked": false,
      "phases": [
        { "n": 1, "name": "Draft",  "status": "done",    "startedAt": "2026-09-30T09:12:00+01:00", "doneAt": "2026-09-30" },
        { "n": 2, "name": "Design", "status": "pending", "skipped": true },
        { "n": 3, "name": "Build",  "status": "active",  "startedAt": "2026-09-30T12:01:00+01:00" }
      ],
      "gates": [
        { "gate": "review", "status": "waiting", "at": "2026-09-30T13:50:00Z", "phase": 3,
          "artefact": "/Users/you/my-app/.claude/worktrees/feature-x/docs/plan.md",
          "approve": "make approve BUILD=012" }
      ],
      "tasks": { "done": 6, "total": 11 },
      "urls": { "app": "http://feature-x.my-app.localhost:1355" },
      "progress": "/Users/you/my-app/.claude/worktrees/feature-x/docs/progress.md"
    }
  ]
}
```

| Field | Required | Notes |
|---|---|---|
| `v`, `builds` | yes | `builds` holds in-flight work only. Leave out merged or finished builds. |
| `num`, `slug`, `branch`, `state`, `lastCommitAt`, `merged` | yes | `num` is a short ID shown first ("012"). `state` is one plain-text line. `lastCommitAt` is ISO 8601, or unix seconds. |
| `generatedAt`, `repo` | no | |
| `fetchedAt` | no | When the clone last fetched from origin. Rows marked `onlyOnOrigin` are as fresh as this, since Chief Stew never fetches. |
| `worktree` | no | The checkout's path, or `null` if the branch isn't checked out. It's what agent sessions are matched against. |
| `worktrees` | no | Other checkouts working on this build (e.g. an agent's worktree on its own branch); agent sessions there count for it too. |
| `behind` | no | Commits behind the main branch, from local refs. |
| `flags` | no | `closed-unmerged` (finished but not merged: **needs you**, or, for a teammate's build, shown under Teammates with one quiet notice), `idle`, `behind`. |
| `lane` | no | A repo-defined route. |
| `parked` | no | `true`: set aside on purpose. It's dimmed, never in the menu bar, and its gates and merges don't need you. If absent, a `state` starting with "Parked" counts. |
| `phases` | no | In order. `status` is `done`, `active` or `pending`. `skipped: true` hides a phase that isn't on this build's route. Times can be ISO, `YYYY-MM-DD` or local `YYYY-MM-DD HH:MM`. A first phase started on a day alone is shown as that day ("since 6 Oct"), not as hours since midnight, and can't time a `budget`. |
| `gates` | no | `status` is `waiting` or `approved`. `at` is when it started waiting (shown as "waiting 12 min"). `phase` is the phase the gate signs off, and its dot turns orange. `artefact` is the file to review; it opens in its default app, and anything executable is only revealed in Finder. `artefactRef` (`ref:path`) names it in git when it isn't on disk; Chief Stew opens a read-only copy. `approve` is the command that signs it off; it's copied, never run. |
| `tasks` | no | `done` / `total`. |
| `urls` | no | Name → URL; the first is offered as "Open app". |
| `progress` | no | A file to open for detail. |
| `author` | no | Who wrote the build's newest commit of its own. |
| `mine` | no | `true` if this clone's git user (`user.email`) wrote any of the build's commits, `false` if not. Absent when that can't be told; the build then counts as yours. |
| `onlyOnOrigin` | no | `true`: the branch exists only on origin, so there's nothing checked out here. |
| `branchURL` | no | The branch's web page, offered as "Open on GitHub" when there's no checkout. |
| `title` | no | The build's name, shown after `num` in place of `slug`. |
| `folder` | no | The build's own folder, when the build is a folder inside a checkout that other builds share rather than a checkout of its own. Agent sessions in the shared checkout aren't matched to it (§ 3.3); one in this folder is. "Open folder" opens it. |
| `changedAt` | no | The newest change to the build's files, committed or not, when it's later than `lastCommitAt`. Used for its last activity. |
| `started` | no | `false`: the build has nothing of its own yet, only its claim (a branch with no commits beyond main and, if it's checked out, no uncommitted changes to tracked files). Shown in the window under **Claimed, not started**, apart from builds with work on them, unless an agent is on it; the menu-bar panel leaves these out (from v0.2.25; before, the panel listed them too). Leave it out otherwise. The built-in engine sets it for branch builds. (From v0.2.22.) |
| `claimedBy` | no | Who claimed the build. The built-in engine gives the author of the branch's first commit of its own. For a branch with nothing of its own, whose tip is only main's, it gives it only when the tip is a claim commit (`workflow.claimCommit`, [workflow.md](workflow.md)), and then `mine` says whether that commit's author is this clone's git user. A status command can set it whenever it knows. (From v0.2.22.) |
| `claimedAt` | no | When it was claimed (ISO 8601), when status knows: the claim commit's date. It dates the claim for stale claims. (From v0.2.22.) |
| `budget` | no | `{ "hours": 2, "label": "L" }`: how long the build is meant to take, wall clock from its first phase's start. Shown as elapsed against it (`L · 1h 10m of 2h`, then `over by 35 min`), except for a parked or closed build. Once one of yours is over, it gets one quiet notice. `label` is optional. |

Anything optional can be left out: a row with only the required fields still shows. A row that fails to decode is skipped and counted, and never takes down the rest.

### 4c. Roadmap (optional)

Status covers builds in flight only. A repo that writes its plan down (a markdown file listing builds that are done, under way and still to come) can point Chief Stew at it with a top-level `roadmap` description in `.chiefstew.json`:

```json5
{
  "v": 1,
  "workflow": { /* … */ },
  "roadmap": {
    "file": "docs/roadmap.md",
    "archive": ["docs/roadmap-archive/*.md"],  // optional: finished builds moved out (from v0.2.28)
    "group": { "match": "^(?<name>Stage \\d+|Anytime pool)" },
    "columns": { "num": "#", "name": "Build", "status": "Status" },
    "status": {
      "done": "^Done(?: (?<date>[\\d-]+))?",
      "folded": "^Merged into",
      "dropped": "^Dropped",
      "active": "^In progress",
      "next": "^(Next|Ready)",
    },
  },
}
```

- It's data, like `workflow`: nothing runs. The format is in [workflow.md](workflow.md#roadmap-the-plan-around-the-builds), and `chiefstew check` explains what was read, row by row.
- **Which version of the file:** the one on the branch status judges "merged" against. That's origin's default branch as last fetched when it contains the local one, else the local default branch (origin's default branch name, else `main`, else `master`). It's never whatever is checked out, so uncommitted edits and build branches don't change it (the CLI's `--worktree` reads the file on disk instead, to preview an edit; from v0.2.21). When it comes from origin, it's as fresh as the last fetch, and Chief Stew says so. If there's no default branch, the roadmap reports a problem.
- **Joining to status:** rows are joined to status by `num`, compared exactly as status reports it. One row matches every status row with that `num` (one build, several checkouts, §3.3). A build that status reports is shown live from status, whatever the file says about it. The file supplies only what status can't: builds not started, builds finished, what's marked next, and how it's grouped.
- **Errors stay separate:** a broken or unreadable roadmap is reported on its own and never stops status.
- **A status command can't supply a roadmap** in v1. A repo using `status` describes its roadmap with this block like any other, and Chief Stew reads the file with git itself.
- **`chiefstew roadmap` is for diagnosis only:** it prints what Chief Stew read as JSON. That output isn't part of the contract and may change.

### 4d. Plan (optional)

A plan is a repo's builds as `Build` objects: what each one is, where it stands, and what it **depends on**. From that, Chief Stew computes what each build unlocks and whether it's ready to start. It follows the Kubernetes Resource Model's shape: `spec` is what the plan's author writes; `status` is computed by Chief Stew and never written back. (From v0.2.17.)

Builds come from one of three sources:

| Source | In `.chiefstew.json` | |
|---|---|---|
| The markdown roadmap (§4c) | `roadmap`, with `columns.depends` or `depends.match` for links, `columns.after` for orders (from v0.2.18), `columns.hold` for holds (from v0.2.19) and `columns.rank` for rank (from v0.2.23) | Every numbered row is a build. The format is in [workflow.md](workflow.md#plan-what-waits-on-what). |
| A plan file | `"plan": { "file": "docs/plan.jsonl" }` | JSON Lines, one `Build` per line. Read from git on the roadmap's branch (§4c), not the checkout, keyed on its blob ID, 256 KB at most. One build per line keeps merges clean when several agents edit the plan. |
| A plan command | `"plan": { "command": ["./scripts/plan.sh"] }` | Prints a `BuildList`. It follows §4a and §6: read-only, no network, the status environment, killed after 20 s. `chiefstew check` runs it. |

With both `plan` and `roadmap`, `plan` is the source of builds (`check` says so), and the roadmap still shows in the window. Older copies ignore the top-level `plan` and `id` keys (`check` lists them as unknown), so committing them breaks nothing for teammates who haven't updated.

#### A `Build`

```json
{"apiVersion":"chiefstew/v1","kind":"Build","metadata":{"name":"013","labels":{"area":"checkout"}},"spec":{"title":"Saved cards","summary":"Store cards for one-tap checkout","lifecycle":"next","group":"Stage 2 · Checkout","dependsOn":["012"]}}
```

| Field | Required | Notes |
|---|---|---|
| `apiVersion`, `kind` | yes | `chiefstew/v1`, `Build`. Anything else is skipped and reported. |
| `metadata.name` | yes | The build's ID, a string, joined to status `num` (§4b). The same rule as a roadmap ID: letters, digits, `.`, `_`, `-`, starting with a letter or digit. |
| `metadata.labels`, `metadata.annotations` | no | String to string. |
| `spec.title` | yes | The name shown after the ID. |
| `spec.summary` | no | One or two lines. |
| `spec.lifecycle` | no | `planned` (the default), `next`, `active`, `done`, `folded` (merged into another build), `dropped`, `backlog` (planned but not yet placed: never ready; from v0.2.21). An unknown value is read as `planned` and reported. |
| `spec.note` | no | Free text as written, e.g. "Merged into 011". |
| `spec.doneAt` | no | ISO 8601 or `YYYY-MM-DD`. |
| `spec.group` | no | A display group, ordered by first appearance. |
| `spec.dependsOn` | no | IDs of builds in this repo that must be done first. `other-id:012` names a build in the repo whose `id` is `other-id`; links to other repos are reported but not followed yet. |
| `spec.after` | no | An order, not a dependency: builds this one should start after, though nothing in it needs them. Same ID forms as `dependsOn`; an ID in both is a dependency. (From v0.2.18.) |
| `spec.hold` | no | Why the build shouldn't start yet, for a reason that isn't another build: a trigger outside the plan, someone else's build. Text with no letter or digit (`—`) is no hold. A held build isn't `Ready`, but isn't `Blocked`. (From v0.2.19.) |
| `spec.claimedBy` | no | Who has taken the build on: a name, a login or an email. Text with no letter or digit is nobody. A claims source wins over it (below). Claims never change `Ready`. (From v0.2.22.) |
| `spec.claimedAt` | no | When it was claimed: ISO 8601 or `YYYY-MM-DD`. Used to find stale claims. (From v0.2.22.) |
| `spec.rank` | no | Priority, a number: lower goes first. Equal ranks are interchangeable on purpose; no rank means not yet triaged. `chiefstew ready` lists by it. Anything but a number is ignored and reported. (From v0.2.23.) |

A line or item that isn't a valid `Build` is skipped with its reason; it never stops the rest. If an ID appears twice, the first wins. Any `status` in the input is ignored. Order is meaningful: it's the plan's order everywhere builds are listed, except `chiefstew ready`, which lists by rank first (below).

#### A `BuildList`

A plan command prints one, and `chiefstew plan` and `chiefstew ready` print one:

```json
{"apiVersion":"chiefstew/v1","kind":"BuildList","metadata":{"generatedAt":"2026-12-02T10:00:00Z"},"items":[]}
```

#### Computed status

`chiefstew plan` prints every build with its computed `status`. Each item has `metadata.namespace` set to the repo's `id`. When the plan came from a file, each item's `metadata.annotations` also has `chiefstew/ref`, `chiefstew/commit` and `chiefstew/blob`: the exact revision of the plan it was read from. Builds status reports that the plan doesn't list come after the plan's, with `inPlan: false`.

```json
"status": {
  "live": true,
  "inPlan": true,
  "state": "Plan ready, waiting on review",
  "phase": "Build",
  "gatesWaiting": 1,
  "agents": 2,
  "unlocks": ["014", "016"],
  "conditions": [
    {"type": "Ready",       "status": "False", "reason": "Live",        "message": "in progress: Plan ready, waiting on review"},
    {"type": "Blocked",     "status": "False", "reason": "DependenciesDone", "message": "011 is done"},
    {"type": "NeedsReview", "status": "True",  "reason": "GateWaiting", "message": "Review gate waiting"}
  ]
}
```

- `live`: status (§4b) reports the build, so it's in progress whatever the plan says. `state`, `phase` (the active phase's name) and `gatesWaiting` are given only for a live build.
- `agents`: agent sessions Chief Stew has seen on the build (§3.3). Left out when Chief Stew isn't installed.
- `unlocks`: the builds that depend on this one: `dependsOn` read backwards.
- `followedBy`: the builds ordered after this one: `after` read backwards. Left out when there are none. (From v0.2.18.)
- `claim`: who has the build, when someone does: `{"by": "kai", "at": "2026-11-20", "source": "claims", "mine": false}`. `source` is `claims`, `plan` or `branch` (status `claimedBy`, §4b); `at` is left out when the source doesn't say; `mine` is whether `by` names you (see Claims). Left out for unclaimed builds and for builds that are done, folded or dropped. (From v0.2.22.)
- `started`: `false` for a live build whose status row says `started: false` (§4b): claimed, not started. Its `Ready` message is then "claimed, not started". Left out otherwise. (From v0.2.22.)
- `stage`: the build's swimlane, the first that applies (from v0.2.22):

  | `stage` | When |
  |---|---|
  | `done` | done or folded, and not live |
  | `dropped` | dropped, and not live |
  | `inReview` | live, with a gate waiting |
  | `claimed` | taken on, not started: live with nothing of its own yet (`started: false`), or `Ready` and claimed |
  | `inProgress` | live |
  | `ready` | `Ready`, and nobody has it |
  | `backlog` | in the backlog |
  | `planned` | everything else: written down, not ready yet |

  A build claimed before it's ready stays `planned` (or `backlog`); its `claim` still says who has it. `check` counts builds per stage.
- A dependency is **satisfied** when it's `done` or `folded` and not live. An order (`after`) is **kept** once the build before is `done`, `folded` or `dropped` and not live: a dropped build leaves nothing to wait for.

Conditions follow KRM: `type`, `status` (`True`, `False` or `Unknown`), a CamelCase `reason` and a `message`. They come only from stated links, never from prose or order.

| Type | Given for | `True` when |
|---|---|---|
| `Ready` | every build | the build isn't live, its lifecycle is `planned` or `next` (not `backlog`), it's in no cycle (of dependencies and orders), it isn't held, it meets the repo's definition of ready (if any), every dependency is satisfied, and every order is kept |
| `Blocked` | every build | a dependency in this repo isn't satisfied |
| `NeedsReview` | live builds | a gate is waiting |

The first reason that applies is the one given:

| `Ready` | `Blocked` |
|---|---|
| 1. `Lifecycle` (`False`): done, folded or dropped | 1. `Lifecycle` (`False`): done, folded or dropped |
| 2. `Live` (`False`): in progress | 2. `DependencyDropped` (`True`): a dependency was dropped |
| 3. `StatusUnavailable` (`Unknown`): status couldn't be read, so what's live isn't known | 3. `DependsOn` (`True`): a dependency isn't done |
| 4. `Lifecycle` (`False`): marked `active` in the plan but status doesn't report it, or `backlog` | 4. `UnknownDependency` (`Unknown`): a dependency isn't in the plan or status |
| 5. `Cycle` (`False`): it depends on itself through others | 5. `OtherRepo` (`Unknown`): a dependency is in another repo |
| 6. `Held` (`False`): `spec.hold` says why; the message is `held: ` and its text | 6. `NoDependencies` or `DependenciesDone` (`False`) |
| 7. `NotRefined` (`False`): it misses the repo's definition of ready; the message lists what, e.g. `not refined: no summary, no labels.size` | |
| 8. `DependsOn` or `DependencyDropped` (`False`), as `Blocked` | |
| 9. `Ordered` (`False`): ordered after a build that isn't finished | |
| 10. `UnknownDependency` or `OtherRepo` (`Unknown`), as `Blocked` | |
| 11. `UnknownOrder` or `OtherRepo` (`Unknown`): ordered after a build that isn't in the plan or status, or is in another repo | |
| 12. `NoDependencies` or `DependenciesDone` (`True`) | |

`Blocked` comes from dependencies alone: an order, a hold or a missing field says "not yet", not "can't". (`Ordered` and `UnknownOrder` are from v0.2.18, `Held` from v0.2.19, `NotRefined` from v0.2.22.)

#### Definition of ready

A repo can say what a build must have, beyond its links, before it's `Ready`: `"ready": { "requires": ["summary", "labels.size"] }` in `.chiefstew.json`. Each entry is a field that must be present and not blank: `summary`, `rank` (from v0.2.23), `labels.<key>` or `annotations.<key>`. A roadmap gives its builds labels with `roadmap.columns.labels` (`{ "size": "Size" }`: label to header, read in row tables). A build missing one isn't `Ready` (`NotRefined`), but isn't `Blocked`. An entry this copy doesn't know is ignored and reported by `check`, so a newer criterion never holds every build back on an older copy. `check` lists the builds that aren't refined. (From v0.2.22.)

`NeedsReview` is `GateWaiting` (`True`) or `NoGateWaiting` (`False`).

`chiefstew ready` prints the builds whose `Ready` is `True` that are unclaimed or yours, by `spec.rank` (lower first, the unranked last; from v0.2.23), then in plan order, so equal ranks keep the plan's order (`--everyone`: every ready build, from v0.2.22; `--all`: every registered repo; `--backlog`: the backlog's builds instead, from v0.2.21). On stderr, for a person, it says why each build marked `next` isn't ready, which unclaimed ready builds have no rank (once any build has one; claimed ones are left out from v0.2.24), how many are in the backlog, and how many ready builds others have claimed; stdout is only the `BuildList`. `Ready` says only what the plan states: gates still need the owner, and Chief Stew still runs nothing. When status can't be read, both commands say so on stderr and exit 1.

#### Claims

`Ready` is a fact about the plan, the same for everyone. Claims are a layer over it: who has taken a build on, so `chiefstew ready` can show each person the builds that are theirs to pick up. (From v0.2.22.)

A claim comes from one of three places, in the order they win:

1. A **claims source** of its own (below), since claims change faster than the plan. It wins for every build it names, even to say nobody has it.
2. The plan: `spec.claimedBy`, or a roadmap's `columns.claimedBy` (dated by `columns.claimedAt`, from v0.2.24). `check` lists where it and the claims source disagree.
3. The **branch**: status `claimedBy` and `claimedAt` (§4b). The built-in engine gives `claimedBy` once a branch has a commit of its own, with no setup. A branch with nothing of its own yet is in the `claimed` stage, but names no one unless the repo commits claims and says how to recognise one (`workflow.claimCommit`), or a claims source, the plan or a status command names someone.

Like an issue tracker's reporter and assignee, who created a build and who has it are different things. A file that allocates IDs (who took each number) records the first, so it isn't a claims source.

```json5
{
  "v": 1,
  "plan": { "file": "docs/plan.jsonl" },
  "claims": { "file": "docs/claims.jsonl" },            // or "command": ["./scripts/claims.sh"]
}
```

| Key | | |
|---|---|---|
| `claims.file` | one of these | JSON Lines, one claim per line, read from git like a plan file (on the roadmap's branch, 256 KB at most; `--worktree` reads it on disk). Or a markdown table, with `columns`. |
| `claims.command` | | An argv list printing the same JSON Lines. It follows §4a and §6: read-only, no network, the status environment, killed after 20 s. |
| `claims.columns` | for a table | `{ "num": "#", "by": "Claimed by", "at": "Claimed" }`: the headers of the ID, claimed-by and (optional) date columns. Every table with the first two is read; rows without an ID are skipped. The date is the first `YYYY-MM-DD` in its cell. |
| `claims.unclaimed` | no | A regex (case-insensitive) on the claimed-by text: values that mean nobody, e.g. `"^(unassigned|tbd)$"`. A blank cell, or one with only `—` or `-`, is always nobody. |
| `claims.staleAfterDays` | no | Default 14. See stale claims, below. |

A claim line:

```json
{"build": "013", "by": "kai", "at": "2026-11-20"}
```

- `build` (required) is a build's ID; `by` (required) is who has it, and `""` says nobody, which releases a claim the plan makes; `at` (optional) is ISO 8601 or `YYYY-MM-DD`.
- A later line for the same build replaces an earlier one, so an append-only file can reassign or release a build.
- A line that isn't a claim is skipped with its reason. Claims on builds that are done, folded or dropped, and claims naming IDs that aren't in the plan, are ignored and counted by `check`; neither fails it.
- The claims source is read only by `chiefstew plan`, `ready` and `check` (and so by the Add Repo wizard's live check, which runs `check`). The app never polls it.

**Who "me" is:** the repo's git `user.name` and `user.email`, the login in a GitHub noreply email (`123+sam-l@users.noreply.github.com` is `sam-l`), and the person's aliases. Aliases are Chief Stew's own setting, one list for every repo and never written to a repo: `chiefstew me add NAME`, or Settings → Claims. `chiefstew me` shows who "me" is in a repo. `by` matches when, trimmed, compared case-insensitively and without a leading `@`, it's one of those, or it's `Name <email>` with either part one of those. With no git identity, no claim is yours, and `ready` says so.

**`chiefstew ready`** lists the ready builds that are unclaimed or yours. `--everyone` lists every ready build: yours, then the unclaimed, then each other person's (by name, alphabetically), each by rank then plan order, with each item's `status.claim` saying whose it is. On stderr it groups them for a person:

```
Yours (1): 014 Gift wrap
Unclaimed (1): 015 Coupons
ana (2): 013 Saved cards, 017 Wallets
kai (1): 012 Checkout flow
```

Without `--everyone`, stderr says how many ready builds others have claimed (`3 ready builds are claimed by others (ana 2, kai 1): chiefstew ready --everyone lists them.`). `--backlog` lists the backlog for everyone. With no claims anywhere, `ready` lists the same builds as before.

**Claimed, not started:** a branch with nothing of its own yet (status `started: false`, §4b) is listed in the window apart from builds with work on it, and left out of the menu-bar panel, which keeps to what's moving or needs you (from v0.2.25). It only shows where such a branch is in flight at all: a repo with a `merged` rule, or a checked-out branch, since to git alone a branch with no commits of its own looks merged.

**Stale claims:** for a repo with a `workflow` description (whose status `check` reads), `check`'s Claims section lists builds in the `claimed` stage for longer than `staleAfterDays`: taken on (ready and claimed, or a branch with nothing of its own) but not started. A build claimed before it's ready is waiting on the plan, not its claimant, so it never goes stale. The age is from the claim's `at` (for a branch claim, status `claimedAt`); a branch's last commit can't date it (an empty branch's is main's), so a claim without one can't be aged and is only counted. Stale claims are a warning and never fail `check`. Twenty are listed, then a count.

## 5. Sweep (optional)

The sweep command reports leftovers from finished work. It only reports; it never deletes anything.

```json
{
  "v": 1,
  "databases": { "checked": true, "leaked": ["myapp_wt_fix_b"] },
  "stacks": { "checked": true, "leaked": ["myapp-wt-fix-c"] },
  "routes": [
    { "hostname": "fix-b.my-app.localhost", "reason": "process 5512 is gone" },
    { "hostname": "fix-c.my-app.localhost", "reason": "no checkout for fix-c", "pid": 5530, "running": true }
  ],
  "processes": [ { "pid": 67816, "cwd": "/Users/you/my-app/.claude/worktrees/129" } ],
  "worktrees": [
    { "path": "/Users/you/my-app.fix-b", "branch": "fix/b", "removable": false,
      "reason": "on fix/b; its work is on main", "next": "make remove-tree TREE=/Users/you/my-app.fix-b" }
  ],
  "cleanup": ["make clean-worktree-dbs", "portless prune"],
  "errors": []
}
```

- Every field is optional. If a check couldn't run (e.g. Docker is down), say so in `errors` and still exit 0.
- `databases` and `stacks` have the same shape: `checked` (did the check run) and `leaked` (names). Send `databases` for leaked databases alone, `stacks` for whole leaked stacks (containers, volumes and the databases in them); Chief Stew shows each as its own row. Other keys inside them (e.g. a `claimed` count) are ignored.
- A route's `pid` is the process that registered it; `running: true` says that process is still alive. A route tool that drops only routes whose process is gone (e.g. `portless prune`) keeps such a route, so Chief Stew offers `kill <pid>` on the stray-routes row, shown before the `cleanup` commands. Leave `running` out, or set it false, when the process is gone: Chief Stew never offers a kill without it.
- `worktrees` lists finished worktrees still on disk: `path` (required), and optionally `branch`, `reason` (why it is still there), `next` (the command to run next) and `removable` (the repo's own cleanup would remove it). Chief Stew shows one "N worktrees left" row, a line per tree (`folder · branch · reason`), and the tree's `next` as the row's command when there is one tree. This is a different key from § 4's per-build `worktrees`, which names other checkouts working on one build. (From v0.2.14.)
- `cleanup` lists commands the owner can run. Chief Stew shows and copies them but never runs them.
- Chief Stew runs the sweep once status first succeeds, then every 15 minutes and on Refresh.

## 6. How Chief Stew runs commands

- **PATH:** read once from the owner's login shell (`$SHELL -l`), because a GUI app doesn't inherit one. The same lookup finds `node`, and Settings can override the path. Node is only needed by commands that start with `node`.
- **Schedule:** status runs every 60 s, 2 s after an event for the repo, when the panel opens (if the last result is over 10 s old), and on wake from sleep. Keep it fast.
- **Failure:** a non-zero exit, a timeout or bad JSON keeps the last good result and marks the repo **stale**, showing the error and a hint. A missing or moved repo shows as an error, never a hang.

## 7. Versioning

Adding optional fields or new kinds is **not** a version change. The plan's objects (§4d) carry their own version in `apiVersion` (`chiefstew/v1`), which follows the same rule. That covers `.chiefstew.json` too: from v0.2.2, keys inside `workflow` and `roadmap` that a copy doesn't know are ignored (and reported by `chiefstew check`), so a description written for a newer Chief Stew still works on an older one, without the newer key's effect. Copies before v0.2.2 rejected such keys, so a repo committing a key added since should expect teammates to have updated. Removing or renaming a field, or changing what one means, bumps `v`. Chief Stew then supports both versions for one release.
