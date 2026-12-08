# Plan: the build graph

Status: **phase 1 built, waiting on its go/no-go.** The model and the CLI are in; nothing is drawn yet. Phase 1's contract text is in `event-contract.md` (§ 4d, and `id` in § 4a) and `workflow.md` § Plan. The § 3 and § 4b changes (CloudEvents, `build.changed`, gate digests) land in phase 3.

## Why

The roadmap tab is a long list. It answers "what's marked next?" but not "how do these builds relate?": what a build waits for, what it unlocks, and what's ready to pick up now. Owners have been drawing throwaway diagrams of their plans by hand to see it.

Two things block a better view:

1. **There are no links between builds in the data.** The roadmap description reads numbers, names, status text and groups, and roadmap D4 deliberately computed no dependencies. A graph without edges is just the list on a grid.
2. **Regexes over markdown tables are fragile.** That's fine for showing a list, but not for a model that agents will act on. A renamed column or reworded status cell quietly changes what's read.

The question the graph must answer is **"what's moving, what's waiting on what, and what can start now?"** As Chief Stew moves towards being where agents in a software factory look for work, the same answer has to be available to agents as JSON, not only to people as a picture.

## Established shapes we follow

New formats follow three established specs instead of inventing shapes:

- **KRM (the Kubernetes Resource Model):** an object is `apiVersion`, `kind`, `metadata`, `spec` (what the author wants) and `status` (what the system observed), with **conditions** in status. Chief Stew already splits data this way without naming it: the plan is spec, while status commands, events and git are observation.
- **OCI descriptors:** `{mediaType, digest, size}` names immutable bytes by their `sha256:` digest. They're used for gate artefacts so an approval is tied to the exact bytes reviewed.
- **CloudEvents 1.0:** the CNCF event envelope (`specversion`, `id`, `source`, `type`, `subject`, `time`, `data`). Chief Stew's v1 events are already nearly this shape.

We follow the shapes, not the platforms: no API server, no registry, no event broker. Chief Stew stays local and read-only.

## Decisions

| | Decision | Why |
|---|---|---|
| G1 | **One plan model: KRM `Build` objects** (`apiVersion: chiefstew/v1`). Three sources produce them: the existing markdown roadmap description, a **plan file** (JSONL, one `Build` per line), or a **plan command** (argv, prints a `BuildList`). | The same pattern as `workflow` and `status`: describe it as data, or name a command that prints contract JSON. Repos whose plan lives in an issue tracker use a command; Chief Stew still never touches the network. JSONL keeps git merges clean when several agents edit the plan at once. |
| G2 | **Spec is what the author writes; status is computed.** `spec` holds the title, summary, lifecycle (`planned`, `next`, `active`, `done`, `folded`, `dropped`), group and `dependsOn`. `status` (live state, phase, gates, agents, `unlocks`, conditions) is computed by Chief Stew in memory and never written back. Live status wins over the file, as today. | KRM's split. Lifecycle is the author's record ("we dropped this"), so it's spec; everything observed is status. |
| G3 | **One kind of link: `dependsOn`, stored on the dependent build.** "Unlocks" is the same edge read backwards and appears in computed status. `parent`, `related` and `discovered-from` are reserved, not built. | Beads, Task Master, GitHub and Linear all centre on blocks / blocked-by. Storing one direction means two files can't disagree. |
| G4 | **`Ready` and `Blocked` are KRM conditions computed only from stated edges.** This revisits roadmap D4, for a new reason: with explicit `dependsOn` they're facts, not interpretation of prose. | `Ready` is what an agent asks first ("what can I pick up?"). Conditions carry a `reason` and `message`, so the answer explains itself. |
| G5 | **A stable repo `id`** in `.chiefstew.json` (a slug such as `my-app`; default: the repo folder's name). It's separate from the existing display `name` ("My app"). A `dependsOn` entry written `other-id:012` is reserved for links across repos. In v1 it's shown as an unresolved stub, not followed. | Repos are identified by absolute path today, which differs per Mac. Cross-repo links need a portable name first. |
| G6 | **A Graph tab per repo**, next to Roadmap and Left behind. It's read-only. Positions are computed every time from the structure (IDs and edges), never stored, and never from status. | Read-only keeps "Chief Stew displays". Layout from structure only means nodes don't jump when a phase ticks. Nothing new is stored. |
| G7 | **A layered layout written in Swift in `ChiefStewCore`**, with no package dependencies. Drawing uses plain SwiftUI: a `Canvas` for edges, ordinary views for nodes, `.inspector()` for the sidebar. | A plan is a directed acyclic graph, so a layered layout suits it. Force-directed libraries (Grape) wander; node-editor libraries are built for editing; Graphviz needs a binary on every Mac; a web view (tldraw, React Flow) brings a JS toolchain into a Swift-only repo. `Package.swift` stays dependency-free. |
| G8 | **The inspector's actions copy, never run.** Copy the gate's approve command, open the artefact, open the worktree or folder. Registering or starting builds is out of scope. | "Chief Stew displays; it never runs builds" holds. Managing builds from the graph is the long-term direction, but that's a decision to revisit with its own plan (likely through repo-declared commands handed to Terminal, as `AgentLauncher` does). |
| G9 | **Agents get the same model as JSON:** `chiefstew plan` and `chiefstew ready`. Their output is contract (`BuildList`), unlike the diagnostic `chiefstew roadmap`. | Agents don't read canvases. The Graph tab and the CLI are two views of one model, the way the panel and `chiefstew status` share `Board`. |
| G10 | **Gate artefacts can carry an OCI digest.** A gate approved at `sha256:…` whose file now hashes differently shows "changed since approved". | Once agents edit plans, an approval has to be tied to the bytes reviewed. |
| G11 | **The inbox accepts CloudEvents 1.0** (structured JSON mode) alongside v1 events. `chiefstew emit` keeps writing v1 until a release after that has shipped. | Additive: copies before this reject anything without `v: 1`, so emitters only switch once teammates have updated. Any tool that already emits CloudEvents can then drop events straight in. |

## The contract (§ 4d, new)

### `.chiefstew.json`

```json5
{
  "v": 1,
  "id": "my-app",                          // optional; default: the repo folder's name
  "workflow": { /* … */ },
  "plan": { "file": "docs/plan.jsonl" },   // or: "plan": { "command": ["./scripts/plan.sh"] }
}
```

- `plan` and `roadmap` are alternatives. With both, `plan` wins and `check` warns.
- A markdown `roadmap` gets links two ways, and its rows become `Build` objects too, so the Graph tab works for every repo with a roadmap:
  - **No edit to the file:** `roadmap.depends.match`, a regex on the status text with a named group `ids`, e.g. `"waits for (?<ids>.+)"`. IDs are picked out of the group by the ID rule (so `012 and 014` gives both). This reads links the file already states in prose.
  - **A column:** `columns.depends` (a cell listing IDs, e.g. `012, 014`). It's sturdier than prose, and `check` suggests it when the regex finds IDs that don't exist.
  - `columns.summary` (optional) gives the node's summary.
- Older copies ignore the new top-level `plan` and `id` keys (they're only listed as unknown by `check`), so committing them breaks nothing for teammates who haven't updated.
- `plan.file` is read from git on the same branch as the roadmap (§ 4c), keyed on its blob ID, 256 KB at most (the roadmap's own limit is now 1 MB).
- `plan.command` follows § 6: read-only, the same environment as status, killed after 20 s.

### A `Build` (one line of the plan file)

```json
{"apiVersion":"chiefstew/v1","kind":"Build","metadata":{"name":"013","labels":{"area":"checkout"}},"spec":{"title":"Saved cards","summary":"Store cards for one-tap checkout","lifecycle":"next","group":"Stage 2 · Checkout","dependsOn":["012"]}}
```

| Field | Required | Notes |
|---|---|---|
| `apiVersion`, `kind` | yes | `chiefstew/v1`, `Build`. A line with another `apiVersion` or `kind` is skipped and counted. |
| `metadata.name` | yes | The build's ID, joined to status `num`. Same ID rules as a roadmap `num`. |
| `metadata.labels`, `metadata.annotations` | no | String to string. Shown in the inspector; labels can filter later. |
| `spec.title` | yes | The name shown after the ID. |
| `spec.summary` | no | One or two lines, shown on the node. |
| `spec.lifecycle` | no | `planned` (default), `next`, `active`, `done`, `folded`, `dropped`. |
| `spec.note` | no | Free text as the author wrote it, e.g. "Merged into 011". |
| `spec.doneAt` | no | ISO 8601 or `YYYY-MM-DD`. |
| `spec.group` | no | Display group, ordered by first appearance. |
| `spec.dependsOn` | no | IDs in this repo. `other-id:012` is reserved for other repos. |

Order in the file is meaningful: it breaks ties in the layout and orders groups.

### A `BuildList` (the plan command's output, and `chiefstew plan`)

```json
{"apiVersion":"chiefstew/v1","kind":"BuildList","metadata":{"generatedAt":"2026-12-02T10:00:00Z"},"items":[ /* Build objects */ ]}
```

Each item from `chiefstew plan` and `chiefstew ready` has `metadata.namespace` set to its repo's `id`, so a list covering several repos stays unambiguous. A plan command may leave it out.

**Revisions are git's.** A plan is frozen at a commit, so there's no separate revision store. When the plan came from a file, `chiefstew plan` adds `metadata.annotations` `chiefstew/ref`, `chiefstew/commit` and `chiefstew/blob`, so an agent can say exactly which revision of the plan it worked from.

From `chiefstew plan`, each item also has the computed `status`:

```json
"status": {
  "live": true,
  "state": "Plan ready, waiting on review",
  "phase": "Build",
  "gatesWaiting": 1,
  "agents": 2,
  "unlocks": ["014", "016"],
  "conditions": [
    {"type": "Ready",   "status": "False", "reason": "DependsOn", "message": "waits for 012"},
    {"type": "Blocked", "status": "True",  "reason": "DependsOn", "message": "012 is in progress"}
  ]
}
```

Conditions follow KRM: `type`, `status` (`True`, `False` or `Unknown`), `reason` (CamelCase), `message`, and `lastTransitionTime` where Chief Stew has seen the change. v1 types:

| Type | True when | Reasons |
|---|---|---|
| `Ready` | lifecycle is `planned` or `next`, the build isn't live, and every dependency is `done` or `folded` | `DependsOn`, `UnknownDependency` (status `Unknown`), `OtherRepo` (status `Unknown`), `Cycle`, `Live` |
| `Blocked` | some dependency is not `done` or `folded` | `DependsOn`, `DependencyDropped` |
| `NeedsReview` | a gate is waiting | `GateWaiting` |

Later types (`Behind`, `Idle`, `ClosedUnmerged`) can replace status `flags` additively.

### Gate artefact digests (§ 4b, additive)

A gate may add `digest` (`sha256:<hex>`), `mediaType` and `size` next to `artefact`, i.e. an OCI descriptor flattened into the gate. On an `approved` gate it's the digest that was approved. Chief Stew hashes the current file and shows **changed since approved** when they differ. For `artefactRef` the git blob is hashed the same way.

**Open for phase 3:** where the approved digest comes from in a repo that uses a `workflow` description rather than a status command. Likely an optional `digest` group in `gates.list`, or a digest written next to the approval in the repo's own file. Decide with a real repo before specifying it.

### CloudEvents in the inbox (§ 3, additive)

A file with `specversion: "1.0"` is read as a CloudEvent in structured JSON mode:

| CloudEvents | v1 field |
|---|---|
| `id` | `id` |
| `time` | `ts` |
| `type` (`chiefstew.gate.waiting`; the bare `gate.waiting` is accepted too) | `kind` |
| `source` (the repo's main working tree, an absolute path) | `repo` |
| `subject` | `build` |
| `data.worktree`, `data.slug`, `data.phase`, `data.gate`, `data.lane`, `data.session`, `data.agent`, `data.message`, `data.producer` | the same names |
| `datacontenttype` | must be `application/json` if present |

The emitter rules (§ 2) are unchanged. Every existing build event already refreshes status. A new kind, **`build.changed`** (`build` optional), covers changes no other kind describes, such as a plan edited or a build registered: it refreshes that repo's status **and** plan now instead of at the next poll. It's specified in both envelopes; older copies ignore it, as they ignore any unknown kind.

## What the owner sees

```
┌──────────────┬─────────────────────────────────────────────────────────────────────┐
│ All repos    │  my-app                        Roadmap   Graph   Left behind        │
│ ──────────── │ ────────────────────────────────────────────────────┬───────────────│
│ my-app     2 │  Stage 2 · Checkout                                  │ 013           │
│ other-app    │  ┌────────────────┐    ┌────────────────┐            │ Saved cards   │
│              │  │011 cart_summary│───▶│012 checkout    │──┐         │               │
│              │  │Done 12 Sep     │    │●●◐○ review 12m │  │         │ Next          │
│              │  └────────────────┘    └────────────────┘  │         │ Blocked: 012  │
│              │                                            ▼         │ is in progress│
│              │                        ┌────────────────┐  ┌──────────┤               │
│              │                        │014 gift_wrap   │  │013 saved │ Unlocks       │
│              │                        │Ready           │  │Blocked   │  016          │
│              │                        └────────────────┘  └──────────┤               │
│              │  Not in the plan                                     │ Open file     │
│              │  ┌────────────────┐                                  │ Copy ID       │
│              │  │fix-typo  agent │                                  │               │
│              │  └────────────────┘     Show done · Fit · − +        │               │
└──────────────┴──────────────────────────────────────────────────────┴───────────────┘
```

- **Nodes** show the ID, title, one or two lines of summary, and a state line:
  - live builds: phase dots, waiting gate and elapsed time, agent count (the panel's `BuildCard` data)
  - not live: `Ready`, `Blocked`, `Next`, `Planned`, or the done date
  - colours from `Palette`, matching the panel
- **Edges** run from a dependency to what it unlocks. An edge into a blocked build is drawn in the blocked colour. A stub `other-id:012` node is drawn dashed.
- **Groups** are bands in file order. Live builds that aren't in the plan sit in a **Not in the plan** band.
- **Done and dropped builds** are collapsed by default (**Show done**). A done build stays visible while something live or ready depends on it, so edges never dangle.
- **Inspector** (`.inspector()`, toggled by clicking a node, closed with Escape): ID and title, summary, lifecycle and note, conditions with their messages, depends on and unlocks (each one clickable), live detail (phases with times, gates with artefacts, agents, worktree), labels, and copy-only actions (G8).
- **Navigation:** scroll to pan, pinch or − + to zoom, **Fit** to show everything. The selected node and zoom are remembered per repo for the session.
- **Problems and empty states:**
  - no `plan` or `roadmap`: one line with **Copy plan setup prompt**
  - a roadmap without `depends`: the graph shows groups with no edges, and a line saying how to add `columns.depends`
  - a plan problem (bad line, cycle, unknown ID): shown above the graph, with the same text as `check`

## Engineering

### Core (`ChiefStewCore`)

- **`Build`, `BuildList`, `BuildStatus`, `Condition`:** Codable types for the § 4d shapes. Decoding is per line or per item; a bad one is skipped and counted, never fatal.
- **`PlanSpec`:** parses `plan` in `.chiefstew.json` like `RoadmapSpec` (unknown keys reported, the same path rules). `RepoConfig` gains `plan`, `planProblem` and `id`.
- **`PlanReader`:**
  - **file:** read from git at `RoadmapReader.ref()`, keyed on its blob ID, the 256 KB limit checked first
  - **command:** run through the same runner as status (timeout, login environment, read-only env vars)
  - **markdown:** `Roadmap` rows → `Build` objects. Unnumbered rows aren't nodes, but `check` lists them. `depends.match`, `columns.depends` and `columns.summary` are added to `RoadmapSpec`.
- **`BuildGraph.make(plan:snapshot:board:)`:** pure. It joins the plan to status by ID (live wins), adds live builds that aren't in the plan, resolves edges, finds cycles, and computes `unlocks` and conditions. It's the one model behind the Graph tab and the CLI.
- **`GraphLayout.make(graph:)`:** pure, deterministic, from structure only:
  1. Break cycles (they're reported, and their edges are drawn but ignored for ranking).
  2. Rank each node by its longest path from a root.
  3. Insert virtual nodes on edges that span more than one rank.
  4. Order within each rank by file order, then a few barycentre sweeps to reduce crossings.
  5. Assign coordinates with fixed node sizes. Groups are horizontal bands.

  Output: node frames, edge polylines and band frames. It's cached by a hash of IDs and edges.
- **`RoadmapPlan`:** later built from `[Build]` instead of `Roadmap` rows, so the Roadmap and Graph tabs share one model. That's phase 2, not phase 1.
- **`Event.parse`:** accepts CloudEvents 1.0 structured mode (phase 3).
- **Gate digests:** `StatusJSON` decodes `digest`, `mediaType` and `size`. Hashing the artefact uses CryptoKit `SHA256`, the same 256 KB-style cap and only on gates shown (phase 3).

### UI (`ChiefStewUI`)

- **`GraphView`:** a pure function of `GraphLayout` plus `BuildGraph` plus `PanelActions`. A `Canvas` layer draws edges and bands; `BuildNode` views are placed with `.position`. It's wrapped in a two-axis `ScrollView` with `scaleEffect` and `MagnifyGesture`. Swap the wrapper for `NSScrollView` magnification if trackpad zoom feels wrong.
- **`BuildInspector`:** the sidebar content, as its own view so it's snapshot-tested on its own (`ImageRenderer` can't render the inspector container).
- **`WindowTab`:** gains `.graph`, between `.roadmap` and `.leftBehind`.
- **Snapshots** render the graph content (the `Canvas` and nodes at a fixed size), not the `ScrollView` around it. Confirming early in phase 2 that `Canvas` draws under `ImageRenderer` is the first task; if it doesn't, edges are drawn with `Path` shapes instead.
- **Snapshot states:** no plan, a roadmap without depends, a plan problem, a small graph with every condition, a live build with a waiting gate, a stub to another repo, a cycle, and the inspector for a live and a planned build.

### App (`ChiefStew`)

- The plan is read alongside the roadmap on each status poll, keyed on the blob ID (file) or run every poll while the window is open and every 10 min otherwise (command).
- `build.changed` triggers an immediate status and plan refresh for its repo, debounced like other events.

### CLI

- **`chiefstew plan [--repo <folder>]`** prints a `BuildList` with computed status (contract).
- **`chiefstew ready [--repo <folder> | --all]`** prints a `BuildList` of builds whose `Ready` is `True`, in plan order. `--all` covers every registered repo. The registered list lives in the app's `UserDefaults` (`RepoStore`, app target only), so phase 1 moves the reader into Core and has the CLI read the app's defaults domain; `$CHIEFSTEW_REPOS` still overrides it. If that proves unreliable, `--all` waits for phase 4.
- Both compute live state the way `chiefstew status` does, and agent counts by replaying the journal (`EventJournal.replay`) when Chief Stew is installed.
- **`chiefstew check`** gets a Plan section: the source, the lines read and skipped (with reasons), unknown IDs in `dependsOn`, cycles, duplicate IDs, and `other-id:` links noted as not followed yet.
- **`chiefstew prompt plan`** is a setup prompt that has an agent write `plan.jsonl` from whatever the repo already has (a roadmap file, issues, notes), add `plan` to `.chiefstew.json`, and stop when `check` is clean. A repo with a markdown roadmap is offered adding `columns.depends` instead.

### Docs

- `event-contract.md`: § 4d (new), the `id` key in § 4a, gate digests in § 4b, CloudEvents and `build.changed` in § 3, and § 7 noting that `apiVersion` versions the new objects.
- `workflow.md`: § Plan, and `columns.depends` / `columns.summary` under § Roadmap.
- `architecture.md`: the Graph tab and `BuildGraph` / `GraphLayout` in the module table; G1, G2, G6, G7 and G8 under "Decisions that hold"; roadmap D4 marked as revisited by G4.

## Where this stands (2026-12-03)

- **Released in v0.2.17:** phase 1 as built (below): `Build` objects, `plan` / `id`, `PlanReader`, `BuildGraph`, `chiefstew plan` / `ready` / `check` Plan section / `prompt plan`, and the roadmap keys `columns.depends`, `columns.summary`, `depends.match`, `depends.section`.
- **Released in v0.2.18:** orders. `spec.after`, `status.followedBy`, the `Ordered` and `UnknownOrder` reasons, cycles over dependencies and orders, `check` counting orders, `check` reusing the engine's report instead of running it twice, and `roadmap.columns.after`. Tests pass (210). Docs say "from v0.2.18".
- **`roadmap.order.match` was replaced by `roadmap.columns.after` before committing.** `order.match` was a regex over free-text notes, tuned to one repo's phrasing: the fragility this plan's Why rules out for a model agents act on. `columns.after` reads a column with the same leading-ID rule as `columns.depends`, in row tables and in `depends.section` tables (an after column alone is enough for a links section), so a repo states order as structure. `proseIDs` stays for `depends.match`, which now reads every match and never a date.
- **Released in v0.2.19:** holds. `spec.hold` (a reason in words) and `roadmap.columns.hold` (any text holds; blank or `—` doesn't), read in row tables and links tables. `Ready` is `False` with reason `Held`, sixth in the order (after `Cycle`, before the dependencies, since it's the reason the owner stated); `Blocked` is untouched. `check` counts and shows holds. Tests pass (214).
- **Go/no-go, second run: not yet.** Orders and holds worked. What `ready` still listed wrongly came down to two gaps in the model: planned builds nobody has placed yet, and builds claimed by someone else but not started. The owner also wants priority always present. Decided with the owner (2026-12-02), in this order:
  - **v0.2.21, backlog (released).** A `backlog` lifecycle (extends G2, for that reason): never `Ready` (`Lifecycle`, "in the backlog: not yet placed"), not `Blocked`. Marked per build (`spec.lifecycle`), per row (a `backlog` status rule) or per group (`roadmap.group.backlog`, a regex on the heading; groups are open unless marked). `ready` notes on stderr why each `next` build isn't ready and how many are in the backlog; `ready --backlog` lists them. With it: `--worktree` on `check`, `roadmap`, `plan` and `ready` reads the file on disk, so an edit can be previewed uncommitted. And a fix: a branch with no commits of its own (started from a claim commit on main) looked merged to git; when the repo has a `merged` rule, main's record now decides.
  - **v0.2.22, claims.** `Ready` stays a fact about the plan, the same for everyone. Claims are a layer over it: a build's `claimedBy`, from the plan or from a claims source of its own (a file, or a read-only command printing `{"build", "by"}` lines), since claims change faster than the plan. "Me" is the repo's git name and email plus optional aliases. `ready` shows unclaimed builds and mine by default; `--everyone` groups all by person. Also: since v0.2.21 a branch with no commits of its own (only its claim) is listed as in flight, so the panel fills with claimed-but-unstarted builds, stale ones included (origin-only branches drop out after 30 days without a commit). Show these as **claimed, not started**, apart from builds with work on them, and let `check` list claims older than a threshold.
  - **v0.2.22, claims (released 2026-12-02).** As agreed, with these details settled with the owner: a top-level `claims` key (`file` or `command`); the file is JSON Lines by preference, or a markdown table with `columns` (`num`, `by`, optional `at`) as the on-ramp for a repo that already keeps one; `unclaimed` (a regex) for values that mean nobody; the last line for a build wins, and `""` releases it. `spec.claimedBy` / `spec.claimedAt` and `roadmap.columns.claimedBy` carry claims in the plan; the source wins and `check` lists disagreements. Claims on closed builds and on IDs outside the plan are ignored and counted, never failures. "Me" is git `user.name` / `user.email`, the GitHub noreply login, and aliases kept in Chief Stew's own settings (`chiefstew me add`, Settings → Claims), never in the repo. `status.claim` (`by`, `at`, `source`, `mine`) and `status.started`; `ready` lists unclaimed and mine, `--everyone` orders mine, unclaimed, then each person, with grouping on stderr. Status rows gain `started: false` (zero commits ahead of main, and a clean checkout if checked out; branch builds only), shown in the panel under **Claimed, not started**. `check`'s Claims section lists claims with no work for more than `staleAfterDays` (default 14), capped at 20. The claims source is read only by `plan`, `ready` and `check` (so also the wizard's live check); the app never polls it. Stale claims are listed only for workflow repos, whose status `check` reads. Docs: contract § 4a, § 4b, § 4d (Claims), workflow.md § Plan and § Safety.
    - **Then, with the owner (2026-12-02): the issue-tracker model.** Work is written down without an assignee, refined until it meets a definition of ready, then pulled. So: who created a build isn't who has it (an ID allocator isn't a claims source); the branch is the default claim (`claim.source: "branch"`, status `claimedBy` = the first own commit's author; an empty branch names no one and isn't dated, since its tip is main's: guessing from it assumed a repo that commits a claim before branching, so that's opt-in as `workflow.claimCommit` (a regex on the tip's subject), giving status `claimedBy`, `claimedAt` and `mine`); `ready.requires` (`summary`, `labels.<key>`, `annotations.<key>`) is the repo's definition of ready, `NotRefined` after `Held`, with `roadmap.columns.labels`; `status.stage` names the swimlane (done, dropped, inReview, claimed, inProgress, ready, backlog, planned, first that applies); stale claims are only the `claimed` stage. Next in that direction: a WIP limit (the tension between lanes), and rank as part of the definition of ready.
    - **Direction (owner, 2026-12-02):** Chief Stew is meant to be part of a repo's workflow, fed by the repo's own tooling (its hooks and scripts), so teammates benefit without running the app. Full value needs that integration; minimal setup is the on-ramp, and each feature should say what the next step unlocks.
  - **Go/no-go, second run (2026-12-02, with v0.2.22 and a claim-commit rule in a scratch copy of the config):** `ready` listed one build, and that is what the plan says: nearly every planned build traced back, through `after` chains, to one build in progress, one claimed, or the one ready build. The plan had become a single queue expressed as orders: priority, written as sequence. That's the case for rank: equal ranks let a plan say "any of these next" without chaining them.
  - **v0.2.23, rank (released 2026-12-02).** `spec.rank` (a number, lower first) and `roadmap.columns.rank` (the cell's first number, row and links tables). `Ready` doesn't change; `chiefstew ready` lists by rank (unranked last, plan order within equal ranks), within each `--everyone` group. Once any build has a rank, `ready` names the unranked ready builds on stderr and `check` counts them. `rank` is a `ready.requires` field, so a repo can keep untriaged builds out of `ready`.
  - **v0.2.23, rank (as agreed).** `spec.rank` and a rank column. Equal ranks are interchangeable on purpose; no rank means not yet triaged. `ready` sorts by rank with the unranked last; `check` counts ready builds without one.
  - **Go/no-go, third run (2026-12-02, with v0.2.23 and the repo's own committed config: `claimCommit`, a claimed-by column and a rank column):** `ready` listed the highest-ranked builds whose dependencies were done, which looks right. Of the planned builds not ready, about a third waited on real dependencies; the rest were ordered after one of two builds: the current batch's last build (its followers all ranked after it) and a placeholder row standing for "triage after the batch" (most of its followers unranked). The owner confirmed these orders meant "later", not "stop": priority still written as order, which rank and `ready.requires: ["rank"]` say without a placeholder build. The repo adopts that in its own session. Gaps found in Chief Stew, fixed in v0.2.24 below. Speed: the status engine was ~290 sequential git calls a run, most of them on branches it then skipped as merged or old.
  - **v0.2.24 (released 2026-12-02).**
    - **Speed.** `GitReader` reads every branch tip once (`for-each-ref`), which branches main and origin's default contain once each (`for-each-ref --merged`, replacing a `merge-base` per branch, run twice), and remembers folder listings for the run. With a `merged` rule, the repo's merge record is read before the squash check (a whole `merge-tree`). On the go/no-go repo, git time per run fell from ~14 s to ~6 s, with more builds listed. Next, if needed: a cache of merged verdicts by tip SHA in Chief Stew's own cache directory (v0.2.25), which would take most of what's left on skipped branches.
    - **Old claims stay visible.** An origin-only branch with no commit for 30 days was skipped as abandoned, so the oldest claims (a claim commit, nothing since) vanished before `check` could call them stale. A branch that is only a claim (`claimCommit`) now counts however old.
    - **Untriaged is unclaimed.** `ready` and `check` count only unclaimed ready builds without a rank: a claimed build has been chosen.
    - **`roadmap.columns.claimedAt`:** the date of a claim in the plan (the cell's first `YYYY-MM-DD`), so plan claims can be aged.
    - **`check` marks links to IDs with no row as ✗** (they already failed `check`, under a title that said "ignored"), and `ready --everyone` groups on stderr in rank order, as stdout lists them.
  - **v0.2.25 (released 2026-12-02): claimed builds leave the panel.** The owner (2026-12-02): the menu-bar panel should keep to what's moving or needs attention; claimed-but-unstarted builds belong in the window, with the roadmap and Left behind. The window's repo page and All repos list them in a **Claimed, not started** section after Now; the panel no longer does (a claimed build an agent is working on is still in progress there).
  - **v0.2.26 (released 2026-12-02): the panel says less, and scrolls.** The owner (2026-12-02), same principle: a "Claude in <repo>" row for sessions in a repo's main checkout repeated the builds listed above it, so it's shown only for a repo with no active build in the panel. And a long panel ran off the bottom of the screen: its sections now scroll between the fixed header and footer once taller than the screen allows (`PanelView.maxBodyHeight`, from the screen's visible height).
  - **Go/no-go, fourth run (2026-12-02, v0.2.26, after the repo replaced priority-as-order with ranks and `ready.requires: ["rank"]`):** orders fell from 97 to 13, and `check` passes. `ready` lists every ranked, unblocked build in rank order (the current batch first), with teammates' claims under their names. Every planned build that isn't ready has a stated reason: most are untriaged (no rank), then real dependencies, then a few orders and holds. The remaining orders read as real sequencing (a chain of builds that touch the same files, a lane worked one at a time). `check`, `plan` and `ready` each take about 6–7 s (from 80–110 s before the first speed work). Open: claims written in the plan have no date until the repo adds `columns.claimedAt`; and with "later" no longer an order, `ready` is long, which a WIP limit or a horizon would shorten.
  - **Go/no-go, review of the fourth run (2026-12-03, with the owner):** every build `ready` listed was checked against the repo's own plan. Chief Stew read the plan correctly; the mismatches were the repo's. Three orders were still written only in notes (a lane's sequence in the plan's prose, not in its Order column), so `ready` offered builds the plan said to hold; the repo moved them into its Order column, and `ready` dropped them. A note's older order that contradicted a rank was stale (the plan's current sequence agreed with the rank), and notes saying who asked for a build to be registered weren't claims (the repo's config already says so). Ranks that looked out of step with a goal's numbering followed that goal's stated order.
  - **Later:** a limit on how many builds run at once (another rule `ready` doesn't model yet). Proposed to the owner, not yet decided: per person first, then per lane, since a lane worked one at a time is what chains of orders were standing in for.
- **Go/no-go: passed (owner, 2026-12-03).** On a real repo, `check` explains every line and `chiefstew ready` lists what the owner agrees can start now, in rank order, with every other planned build given a stated reason. What got it there: orders (v0.2.18), holds (v0.2.19), backlog (v0.2.21), claims and the definition of ready (v0.2.22), rank (v0.2.23), and the repo stating its sequencing as structure rather than prose. Phase 2 (the Graph tab) can start. Still open, and not a blocker: `ready` is long on a large ranked plan; a WIP limit (below) is the candidate.
- **Open, decide with the owner:**
  - ~~A priority or queue field so `ready` comes back in queue order.~~ Rank (v0.2.23).
  - ~~A build gated on something outside the plan (a trigger) shows as ready.~~ Holds (v0.2.19).
  - For repos with tooling, the recommended source is a plan command (the repo's own tool prints a `BuildList`), with markdown readers as the on-ramp.

## Phases

1. **The model and the CLI; no UI.** `Build` types, `PlanSpec`, `PlanReader` (file, command, markdown with `columns.depends`), repo `id`, `BuildGraph` with conditions and cycle detection, `chiefstew plan`, `chiefstew ready`, `check`'s Plan section, `roadmap.depends.match`, `prompt plan`, and the § 4d contract text, all with unit tests. **Go/no-go:** describe a real repo's plan (a `plan.jsonl` or `columns.depends` on its roadmap). `check` should explain every line, and `chiefstew ready` should list what the owner agrees can start now. If it doesn't, fix the model before drawing anything.
   **Phase 1 as built.** What changed from the plan above, and why:
   - **IDs in prose need a digit.** By the ID rule, `and` is an ID, so `012 and 014` would give three. In `depends.match`'s `ids` group, only words containing a digit count. A `columns.depends` cell takes every ID-shaped word. Both accept `other-id:012`, and drop a trailing `.`.
   - **`depends.match` must have an `ids` group**, or the roadmap is a problem. `columns.depends` and `columns.summary` are optional per table, so adding them never drops a table the Roadmap tab already reads.
   - **More reasons, in a fixed order.** The table above gave no `Ready` reason for done, folded, dropped or active-but-not-live builds, and no order when several apply. Added `Lifecycle` (both), `StatusUnavailable` (`Ready` is `Unknown` when status can't be read, so `ready` never offers a build that's really in flight), `NoDependencies` / `DependenciesDone` (the `True` reasons), and `NoGateWaiting`. `Blocked` is `Unknown` (`UnknownDependency`, `OtherRepo`) when only an unresolved link stands in the way. The order is in § 4d. `NeedsReview` is given only for live builds.
   - **A dependency only status reports is live, not unknown,** and `my-app:012` inside `my-app` is a local link.
   - **`status.inPlan`** (new) marks a live build the plan doesn't list, instead of a separate band in the JSON.
   - **The revision annotations go on each item,** not the list, so an `--all` list stays unambiguous.
   - **`agents`** counts the sessions Chief Stew has matched to the build from its journal (`BuildCard.agentCount`, new), whether working or not, because the CLI has no Claude session list. It's left out, not 0, when Chief Stew isn't installed.
   - **An unknown `lifecycle` is read as `planned` and reported,** not skipped: dropping a build would hide its links.
   - **`--all` is in.** The registered list moved to Core (`RegisteredRepos`; the app's `RepoStore` delegates to it), and the CLI reads the app's defaults domain under the bundle ID in the enclosing app's `Info.plist`. Checked against an installed copy. `$CHIEFSTEW_REPOS` overrides it.
   - **`check` can now run repo code:** a `plan.command`. `workflow.md` § Safety says so. The wizard's live check runs it with the app's own environment.
   - **Roadmap repos get a Plan section too.** Their rows are builds, so `check` lists the links or says how to add them. With no links it doesn't repeat every row.
   - `chiefstew plan` and `ready` exit 1, with the reason on stderr, when status or the plan can't be read. `plan` still prints what it has.
   - The § 4d text says "from v0.2.17", assuming that's the next release.
   - **The go/no-go changed the model.** A real roadmap kept its links in tables of their own, apart from the rows that carry status, and its cells mixed IDs with notes. So:
     - **`roadmap.depends.section`** (new): a heading whose tables only supply links to builds read elsewhere.
     - **`columns.depends` takes a list of headers.**
     - **A depends cell is its leading list of IDs**, after dropping struck-through text and `(…)` notes; a word with no digit counts only if it's a row's ID. The first rule (every ID-shaped word) read notes, dates and plain words as links.
     - **Orders (v0.2.18):** a real plan separated "depends on" from "recorded order", and most of its sequencing was order. Without it, `ready` listed builds the plan said to hold. So `spec.after` and `roadmap.columns.after` (a column read like `columns.depends`; a prose regex was tried first and dropped as too fragile) add a second kind of link: an unfinished build before makes `Ready` False with `Ordered`, never `Blocked`. Cycles count both kinds. `followedBy` is `after` read backwards.
     - **Holds (v0.2.19):** a build waiting on something outside the plan (a trigger, someone else's build) had no way to say so, so it showed as ready. `spec.hold` / `columns.hold` state it; `Held` keeps it from `Ready` without blocking. **Still not modelled:** `ready` stays long on a large backlog: a build with nothing stated before it is startable, and choosing among those is priority (the repo's batch), which the plan doesn't hold.
   - `check` reads status from the built-in engine (never a status command), so a `dependsOn` naming a live build outside the plan resolves there as in `plan` and `ready`; for a status-command repo, its unknown-ID list says a live build would still resolve. The wizard's live check runs a plan command with the app's login PATH.
2. **The Graph tab.** `GraphLayout` with unit tests (determinism, ranks, no overlaps, stability when only status changes), `GraphView`, `BuildInspector`, `WindowTab.graph`, `RoadmapPlan` built from `[Build]`, a demo (`dev/demo.sh graph`), and snapshots.
3. **Events and artefacts.** CloudEvents in the inbox, `build.changed`, and gate digests with "changed since approved".
4. **Later, only if real use asks:**
   - links across repos and an All repos graph (repo bands)
   - less detail when zoomed out, for very large plans
   - `parent` and epics
   - actions that do more than copy (its own plan, revisiting "displays, never runs")

## How we'll know it works

No telemetry, so the owner judges two weeks after phase 2:

- Nobody draws a throwaway diagram of a plan; the Graph tab is opened instead.
- The next build is picked from `Ready` (in the graph or from `chiefstew ready`), by people and by agents.
- `chiefstew check` stays clean as plans change.

## Testing

- **`swift test`:**
  - decoding: every field, bad lines, unknown `apiVersion` or `kind`, the size limit
  - each source: file, command (timeout, bad output) and markdown with `depends.match`, `columns.depends` and `columns.summary`
  - the graph: live wins, live builds not in the plan, every condition and reason, unknown and other-repo IDs, cycles, duplicates
  - layout: deterministic, no overlapping nodes, the same positions when only status changes, edges spanning several ranks
  - CloudEvents: the mapping, both `type` forms, a bad `datacontenttype`, v1 events unchanged
  - digests: matching, changed, and a missing file
  - the snapshot states above
- **Demo:** `dev/demo.sh graph` with an invented repo (`my-app`, builds like `012 checkout_flow`).
- **Phase 1's go/no-go** on a real repo.

## Risks

| Risk | Mitigation |
|---|---|
| Plans with no `dependsOn` look like the list on a grid | The empty state says how to add links, and `prompt plan` has an agent propose them for the owner to review. |
| `dependsOn` goes stale as plans change | `check` reports unknown IDs and cycles. Conditions say exactly which dependency blocks, so a wrong one is visible. |
| Large plans become unreadable | Done builds collapsed by default, groups as bands, Fit and zoom. Less detail when zoomed out is phase 4. |
| Nodes jump as status changes | Layout uses structure only and is cached by structure. |
| A plan command is slow or chatty | The status runner's timeout and size limits. It runs on every poll only while the window is open, otherwise every 10 min. |
| Two sources disagree (plan and roadmap both set) | `plan` wins and `check` warns. |
| Agents trust `Ready` blindly | `Ready` only says what the plan states. Gates still need the owner, and Chief Stew still runs nothing. |
| Older copies drop CloudEvents | `chiefstew emit` keeps writing v1 until a release after acceptance has shipped (G11). |
