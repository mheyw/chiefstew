# Describing a repo's workflow

`.chiefstew.json` at the repo root, committed with the repo, can describe **where the repo writes its work down**. Chief Stew reads the description and works out what's in flight: builds, phases, gates waiting for sign-off, and tasks. It's data, not code, and nothing in the repo is run. The file is read as **JSON5**, so comments, trailing commas and unquoted keys are fine.

Check a description at any time:

```sh
chiefstew check    # every build found, and per field what matched or why not
chiefstew status   # the exact JSON Chief Stew will show (contract § 4)
```

`chiefstew` is bundled with the app at `/Applications/Chief Stew.app/Contents/Helpers/chiefstew`. Add `--workflow other.json5` to try a description without writing it into the repo.

## Examples

**Smallest:** each git worktree (other than the main checkout) is a build.

```json5
{ "v": 1, "workflow": { "builds": { "from": "worktrees" } } }
```

**A typical feature flow**

```json5
{
  "v": 1,
  "workflow": {
    // feature/* branches are builds; each keeps its notes in docs/features/<slug>/
    "builds": { "from": "branches", "branch": "feature/{slug}", "folder": "docs/features/{slug}" },
    "state":  { "file": "STATUS.md", "pick": "first-line" },
    "phases": { "file": "PLAN.md", "section": "Phases", "list": "checkboxes" },
    "gates":  { "file": "STATUS.md", "list": "^(?<gate>Review): (?<status>waiting|approved)", "artefact": "PR.md" },
    "tasks":  { "file": "PLAN.md", "section": "Tasks", "count": "checkboxes" },
    "parked": { "state": "^(Parked|On hold)" },
  },
}
```

**A richer process: numbered builds with phases, lanes and sign-offs**

```json5
{
  "v": 1,
  "workflow": {
    // build/012-checkout-flow branches; each build's notes live in docs/builds/012_*/
    "builds": { "from": "branches", "branch": "build/{num}-{slug}", "folder": "docs/builds/{num}_*" },
    "state":  { "file": "progress.md", "section": "Status", "pick": "first-quote" },
    "lane":   { "file": "progress.md", "match": "^Lane: (?<lane>\\w+)", "default": "standard" },
    "parked": { "state": "^(Parked|On hold)" },
    "closed": { "state": "^Done" },               // done but not merged → "needs you"
    "phases": {
      // "- [x] 2. Design (started 2026-09-30 → 2026-10-01)"
      "file": "progress.md", "section": "Phases",
      "list": "^- \\[(?<done>[ x])\\] (?<n>\\d)\\. (?<name>\\w+)(?: \\(started (?<started>[\\d-]+)(?: → (?<doneAt>[\\d-]+))?\\))?",
      "skip": { "lane": "quick", "phases": [2, 3] },
    },
    "gates": {
      // "- Design review: waiting since 2026-10-01 09:30"
      "file": "progress.md", "section": "Sign-offs",
      "list": "^- (?<gate>[\\w ]+): (?<status>waiting|approved)(?: since)? (?<at>.+)$",
      "phase": { "design review": 2, "qa": 4 },
      "artefact": { "design review": "design.md", "qa": "qa-notes.md" },
      "approve": "make sign-off GATE='{gate}' BUILD={num}",
    },
    "tasks": { "file": ["plan.md", "brief.md"], "section": "Tasks", "count": "checkboxes" },
  },
}
```

## Reference

### `builds`: what one build is (required)

| `from` | With | Each build is |
|---|---|---|
| `worktrees` | | a git worktree other than the main checkout. `num` is its folder name, `slug` its branch. |
| `branches` | `branch`: a pattern like `build/{num}-{slug}` or `feature/{slug}` | a local branch matching the pattern |
| `folders` | `folder`: a pattern like `docs/builds/{num}_{slug}` | a folder on the main checkout matching the pattern |

Folder builds all share the main checkout. Each is read from disk, so uncommitted work shows. Its activity is its own folder's: the last commit that touched it, or a newer file change. A folder is never merged, so say when one is finished with `done` (below): it leaves the list, and a roadmap still shows it. An agent session in the main checkout could be working on any of them, so it isn't put on one: each question in flight says "Claude working in <repo>", and with none in flight the repo gets a line of its own. A session started inside a build's folder counts for that build.

`builds.folder` (with `worktrees` or `branches`) is where a build's files live, relative to its checkout. It takes `{num}`, `{slug}` and `{branch}`, and its last part may use `*`, e.g. `docs/builds/{num}_*`. Without it, files are read from the checkout's root.

A branch that's merged leaves the list, unless it's still checked out in a worktree. Merged means its commits are in the local main branch (`main`, else `master`) or in origin's default branch as last fetched, or that merging it into origin's would change nothing because its changes went in as a squash or rebase, or that main's copy of its state line matches `merged`. A brand-new branch looks merged to git, so a checked-out branch counts as in flight, unless its state matches `closed`: a closed build isn't brand new, so it's checked like any other, and a merged one leaves the list while its worktree is still there (a repo that removes worktrees later, say). `chiefstew check` lists it as merged, with where the worktree is (from v0.2.27). A build whose commits are all by someone else (not this clone's `user.email`) is a teammate's: if it's closed but not merged, it's shown for information, not as needing you.

With `branches`, builds that only exist as `origin/…` (pushed from another machine, or by a teammate) count too, if they've had a commit in the last 30 days, or (with `claimCommit`) are only a claim, however old, so an old claim can show as stale instead of vanishing (from v0.2.24). `"remote": true` counts all of them, and `"remote": false` none. Chief Stew never fetches, so these are as fresh as your last `git fetch`.

A worktree on a branch that doesn't match the pattern (an agent's worktree branched from a build, say) is attached to the build it's built on, so agents working there count for that build. A build checked out in a worktree is read from disk, so uncommitted edits show; otherwise it's read from git.

### Finding the text

Every field below says where to read:

- `file`: a path relative to the build's folder, or a list of paths (the first that exists wins). Paths can use `{num}`, `{slug}` and `{branch}`, e.g. `work/AC-{num}/brief.md`.
- `section` (optional): a markdown heading. Only the text under it is used, up to the next heading of the same or a higher level. It matches the start of the heading text, case-insensitively.

### Fields

| Field | How it reads | Becomes |
|---|---|---|
| `state` | `pick`: `first-line` (the default) or `first-quote` (the first `> ` blockquote); or `match`: a regex (named group `state`, else the first group) | the build's one-line status. Without it, the last commit subject is used. |
| `title` | like `state` (group `title`) | the build's name, shown after its number in place of the slug, e.g. from a heading `# 012 · Login screen` |
| `lane` | `match` (group `lane`), with an optional `default` | a route name, used by `phases.skip`. Shown on the build only when the file states it; the `default` picks the route but isn't shown. |
| `parked` | `state`: a regex on the state line | set aside: tagged parked, listed last, and doesn't need you |
| `closed` | `state`: a regex on the state line | finished but not merged: needs you |
| `merged` | `state`: a regex on the state line. Not with `folders`; needs `state` | merged, read from the main branch's copy of the build's state line (origin's default if fetched). For a squash merge after which main edits the same lines (a merge record, say), which git can't tie to the branch any more. A branch with a commit after main last wrote that line still counts as in flight. It also decides for a branch with no commits of its own (its tip already on main), which git alone can't tell from a merged one: a build just started from a commit on main, such as a claim, is in flight unless main's record says merged (from v0.2.21). |
| `claimCommit` | `subject`: a regex on a commit's subject. Not with `folders` | for a repo that commits a claim on main before cutting a build's branch: when a branch has nothing of its own yet and its tip's subject matches, that commit is the claim. Its author is who has the build (status `claimedBy`) and its date is when (`claimedAt`), so the panel can say "claimed by kai 3 d ago" and `check` can age it. Such a branch on origin counts however old it is (from v0.2.24). Without it, an empty branch names no one, since its tip is just main's last commit. (From v0.2.22.) |
| `done` | `state`: a regex on the state line. Only with `folders` | finished: left out of status (a branch is finished when it's merged instead) |
| `phases` | `list`: `"checkboxes"` (each `- [ ]`/`- [x]` line is a phase), or a regex applied per line with groups `n`, `name`, `done` (`x` or `true` means done), `started`, `doneAt`. Optional `skip: { "lane": "fast", "phases": [2, 3] }`: those phases are skipped on builds of that route. For several routes that skip the same phases, add `lanes`: `{ "lane": "fast", "lanes": ["fast", "tidy"], "phases": [2, 3] }` skips them on each route named in either key. `lanes` is an additive key: keep `lane`, which a copy older than `lanes` still needs and reads alone. | the phase dots. The first unfinished phase is active, or the one with a `started` time if your regex captures `started`. |
| `gates` | `list`: a regex per line with groups `gate`, `status` (words like waiting/open/pending, or approved/passed/done), `at`; or `"checkboxes"` (unticked means waiting). Optional `phase` (gate → phase number), `artefact` (one path template, or gate → path), and `approve` (a command template using `{gate}`, `{num}`, `{slug}`). | gates. A waiting gate **needs you**, with the artefact to open (a read-only copy from git when the build isn't checked out) and the approve command to copy (Chief Stew never runs it). |
| `budget` | `match`: a regex with named groups `hours` (required) and `label`, e.g. `"^Size: (?<label>\\w+) \\((?<hours>[\\d.]+)h\\)"` | the build's time budget: the row shows elapsed (wall clock from its first phase's start) against it, and one of yours past it gets a quiet notice |
| `tasks` | `count: "checkboxes"`, with an optional `phase`: the phase number the tasks belong to (or a list) | done / total, shown once at least one is done. With `phase`, shown only while that phase is active, so a finished plan's count doesn't follow the build into review |

Unknown keys are ignored and reported by `chiefstew check`, so a typo never silently does nothing, and a description that uses a key added in a newer Chief Stew still works on an older copy (from v0.2.2), which just doesn't apply that key. Invalid values for keys it knows are still errors.

Dates can be ISO 8601, `YYYY-MM-DD`, or `YYYY-MM-DD HH:MM` (local time). Write a phase's start with its time: a date alone counts from midnight, so the build's clock is hours off, and `chiefstew check` points it out for a phase under way.

### When a description isn't enough

Use a `"status"` command instead: an argv list for a program that prints contract JSON (`docs/event-contract.md` § 4). Use one or the other, not both.

## Roadmap: the plan around the builds

`workflow` finds builds in flight. A top-level `roadmap` (next to `workflow` or `status`, or on its own) says where the repo's plan is written down, so Chief Stew can also show what's finished, what's marked next and what's still to come. It's optional, and nothing else depends on it. A `.chiefstew.json` with only a `roadmap` watches the repo's agents (no build status) and shows its roadmap.

```json5
{
  "v": 1,
  "workflow": { /* … */ },
  "roadmap": {
    // docs/roadmap.md: "## Stage 2 · Checkout" headings and an "## Anytime pool", each with a table
    "file": "docs/roadmap.md",
    "group": { "match": "^(?<name>Stage \\d+|Anytime pool)" },
    "columns": { "num": "#", "name": "Build", "status": "Status" },
    "status": {
      "done": "^Done(?: (?<date>[\\d-]+))?",
      "folded": "^Merged into",
      "dropped": "^Dropped",
      "active": "^In progress",
      "next": "^(Next|Ready)",
      "planned": "^(Planned|Later)",
    },
  },
}
```

```markdown
## Where we are

### Sequencing

| #   | Build         | Status      |    ← skipped: no heading above it matches group.match
| --- | ------------- | ----------- |
| 013 | saved_cards   | Next        |

## Stage 2 · Checkout

| #   | Build          | Status                       |
| --- | -------------- | ---------------------------- |
| 011 | cart_summary   | **Done 2026-09-12**          |
| 012 | checkout_flow  | In progress                  |
| 013 | saved_cards    | Next (waits for 012)         |
| 014 | gift_wrap      | Merged into 011              |
| —   | promo_codes    | idea, not numbered yet       |
```

### Keys

| Key | Required | Meaning |
|---|---|---|
| `file` | yes | A markdown file, relative to the repo root, read from git (contract §4c says which branch). 1 MB at most (from v0.2.27; 256 KB before), the whole file, whatever `section` says; a bigger file is reported, not cut short. (More than other files, since a roadmap keeps its done builds: parsing one takes about a third of a second per MB, and the app only re-reads it when it changes.) To shrink one, move finished builds to an archive file (`archive`). |
| `archive` | no | Files of finished builds moved out of `file`, so it stays small: a path, or a list of them, relative to the repo root. A `*` in a file name matches several, by name (`docs/roadmap-archive/*.md`), so a new archive file needs no config change. Each is read like `file`, from the same branch, 1 MB at most each, but whole (`section` is `file`'s), and a links section in it is optional. Its rows join the roadmap as if they'd never moved: a group in both gets the archived rows first, a group only in an archive comes after `file`'s, and links to archived builds resolve. An ID in both is a duplicate, and `file`'s row wins. A file named outright must exist; a pattern may match nothing yet. Each file is parsed again only when it changes. `check` lists the files read, and the lines of archived rows with their file. (From v0.2.28.) |
| `section` | no | Only read under this heading (§ Finding the text; it matches the start of the heading text, so `Stage 1` also matches `Stage 10`). |
| `group.match` | no | A regex on heading text, at any level. A table belongs to the closest heading above it that matches, looking only at the headings it sits under (the nearest heading at each higher level). A table with no matching heading above it is skipped. A named group `name` gives the name shown; otherwise the whole heading is used. A regex can have only one group called `name`, so for several kinds of heading, choose them with a lookahead: `^(?=Stage|Pool)(?:Stage \\d+: )?(?<name>[^·]+)`. Without `group`, every table is read as one group. |
| `group.backlog` | no | A regex on a group's heading text: the group is **backlog**, so its planned rows (by the `planned` rule, or by no rule) are backlog builds. Rows with any other status keep it. Remove the mark from the heading, or change the regex, to open the group. Needs `group.match`. (From v0.2.21.) |
| `columns` | yes | The header text of the `num` column (required), and of `name` and `status`, matched case-insensitively after trimming. A table is read only if its header has every one of these three named here. `depends`, `after`, `hold` and `summary` are optional per table (§ Plan): a table without them is still read. |
| `depends.match` | no | A regex on the status text with a named group `ids`, for links the file states in prose (§ Plan). |
| `depends.section` | no | A heading whose tables only list links (§ Plan). Needs `columns.depends`, `columns.after` or `columns.hold`. |
| `status` | no | Regexes on the status text: `dropped`, `folded`, `done`, `active`, `next`, `backlog`, `planned`, tried in that order, first match wins. `backlog` is from v0.2.21 (§ Plan). A named group `date` (ISO 8601 or `YYYY-MM-DD`) on `done` dates the row. Text that matches none of them, or an empty cell, means **planned** as well; a `planned` rule says that's meant, so `chiefstew check` lists only status text no rule explains. |

Every cell is read as plain text: markdown emphasis, code and links are removed before anything is matched. Headings and tables inside ``` fences are ignored. A row's `num` must look like an ID (letters, digits, `.`, `_`, `-`, starting with a letter or digit). A row whose `num` doesn't (empty, `—`, `TBD`) is kept as **unnumbered**: it's shown in its group, never joined to status and never treated as a duplicate.

### What each row becomes

| In the file | In Chief Stew |
|---|---|
| A `num` that status also reports | **Now**, live from status: phases, gates, agents. The file's status is ignored. Parked builds and teammates' builds keep their labels. |
| `active`, but status doesn't report it | "In progress in the plan, not in status": the file and status disagree, so it's shown under Now and flagged. |
| `next` | **Up next**, in file order, with its status text as written |
| `done` | Done, in its group. Newest first under **Shipped** when its whole group is done or folded. |
| `folded` | Hidden unless asked for, with its status text as written ("Merged into 011") |
| `dropped` | Hidden unless asked for |
| `planned`, or anything else | Planned, in file order within its group, with its status text as written |
| `backlog` | Like planned, with a fainter marker: in the plan, not yet placed |

Groups show their own heading and counts, e.g. "Stage 2 · Checkout: 1 done, 2 to do". Chief Stew doesn't label a group as complete or under way, never reorders a plan, and never predicts a date. The status text is shown as the file writes it (one line, cut short, the whole of it on hover), because that's where a plan says things like "waits for 012".

Builds found with `builds.from: worktrees` use the worktree's folder name as their `num`, so they join to roadmap rows only if folder names and row IDs agree.

If a `num` appears twice in groups that are read, the first row wins, and both `chiefstew check` and the roadmap say where the second one is. `chiefstew check` also lists, per group, the rows read; the tables skipped and why; status text that matched no rule; unnumbered rows; and unknown keys, including misspelled top-level ones (`roadmp`).

## Plan: what waits on what

A plan says what each build depends on, so Chief Stew can tell what's **ready to start now** (`chiefstew ready`) and what each build unlocks. The objects and every rule are in the contract, § 4d. There are three ways to give one, lightest first.

**1. Links on the roadmap.** A roadmap's numbered rows are already builds (title from `name`, lifecycle from `status`, group from the heading). Give them links in any of three ways, and orders and holds with columns:

```json5
{
  "v": 1,
  "roadmap": {
    "file": "docs/roadmap.md",
    "columns": { "num": "#", "name": "Build", "status": "Status", "depends": "Depends", "after": "After", "hold": "Hold", "summary": "Summary" },
    "depends": { "match": "waits for (?<ids>.+)" },  // reads "Next (waits for 012 and 014)"
  },
}
```

- `columns.depends`: a cell listing the IDs a row depends on, e.g. `012, 014`. It can name several headers (`["Depends", "Depends and notes"]`); a table's first one present is used. The IDs are read from the start of the cell: struck-through text and `(…)` notes are dropped, then IDs are read until the first word that isn't one, skipping commas, `and` and `✓` marks. So `011✓ 014✓ — ready` is `011` and `014`, and `012 (order: after 020)` is `012`. An ID is letters, digits, `.`, `_` and `-`, optionally `other-id:` first for another repo's build; a word with no digit counts only if it's a row's ID, so "replaced by 013" is no link.
- `depends.section`: a heading whose tables only list links, for a roadmap that keeps its order of work in tables of its own. Each row there with an ID and a `columns.depends`, `columns.after` or `columns.hold` cell adds its IDs (or its hold) to the build with that ID read elsewhere; those tables are never groups or rows. `check` lists links for IDs that aren't rows.
- `depends.match`: reads links the file already writes in its status text, without editing the file. In the `ids` group, only words containing a digit count as IDs, so `012 and 014` gives `012` and `014`. Prose is fragile; `check` suggests a column when the regex finds IDs that aren't rows.
- `columns.after`: an **order**, not a dependency: a cell listing the builds a row should start after, though nothing in it needs them (`020`). Read like `columns.depends` (several headers, the leading-ID rule), in row tables and in `depends.section` tables. A build ordered after an unfinished one isn't ready (`Ordered`), but isn't blocked either. An ID that's also a dependency stays a dependency, and a row's own ID is ignored. (From v0.2.18.)
- `columns.hold`: a **hold**, for a build that shouldn't start yet for a reason that isn't another build: `waits for the provider's sandbox`, `a teammate's`. Any text in the cell holds the build and is shown as the reason; a blank cell, or one with only `—` or `-`, doesn't. It can name several headers, and it's read in row tables and in `depends.section` tables (a row's own hold comes first, then the links tables', joined with `; `). A held build isn't ready (`Held`), but isn't blocked; clear the cell when the reason is gone. (From v0.2.19.)
- **Backlog**: builds that are planned but not yet placed. They're never ready and aren't blocked either; `chiefstew ready` counts them, and `chiefstew ready --backlog` lists them, so they can be triaged in bulk. Mark a whole group with `group.backlog` (a milestone stays backlog until it's opened), single rows with a `backlog` status rule, or a plan file's build with `"lifecycle": "backlog"`. (From v0.2.21.)
- `columns.claimedBy`: who has taken the build on (`kai`, `sam@example.com`). A blank cell, or one with only `—` or `-`, is nobody. It can name several headers, and it's read in row tables and in `depends.section` tables (a row's own cell wins). Claims never change what's ready; they decide whose `chiefstew ready` lists it in. (From v0.2.22.)
- `columns.claimedAt`: when the build was claimed: the cell's first `YYYY-MM-DD` (`2026-11-03`, `since 2026-11-03`); no date, no date. Read like `columns.claimedBy`, so `check` can say a claim is stale. (From v0.2.24.)
- `columns.labels`: cells to copy into each build's labels, label to header (`{ "size": "Size" }`), so a roadmap can meet a definition of ready. Row tables only; a blank or `—` cell is no label. (From v0.2.22.)
- `columns.rank`: the build's priority, the cell's first number (`2`, `P1`, `1.5`); lower goes first. A blank or `—` cell is no rank. Read in row tables and in `depends.section` tables (a row's own cell wins). See Rank, below. (From v0.2.23.)
- `columns.summary`: a cell with a line or two about the build.

**2. A plan file**, for a repo without a roadmap, or whose plan should be data: `docs/plan.jsonl`, one `Build` per line, committed on the default branch.

```json5
{ "v": 1, "id": "my-app", "plan": { "file": "docs/plan.jsonl" } }
```

```json
{"apiVersion":"chiefstew/v1","kind":"Build","metadata":{"name":"012"},"spec":{"title":"Checkout flow","lifecycle":"active","dependsOn":["011"]}}
{"apiVersion":"chiefstew/v1","kind":"Build","metadata":{"name":"013"},"spec":{"title":"Saved cards","lifecycle":"next","dependsOn":["012"]}}
{"apiVersion":"chiefstew/v1","kind":"Build","metadata":{"name":"014"},"spec":{"title":"Gift wrap","after":["013"]}}
{"apiVersion":"chiefstew/v1","kind":"Build","metadata":{"name":"015"},"spec":{"title":"Coupons","hold":"waits for the provider's sandbox"}}
```

`after` is an order, not a dependency: 014 doesn't need anything from 013, but should start after it. `hold` says why a build shouldn't start yet when the reason isn't another build: 015 waits on something outside the plan. A build can also say who has it: `"claimedBy": "kai", "claimedAt": "2026-11-20"` (from v0.2.22).

**3. A plan command**, when the plan lives where only a program can read it: `"plan": { "command": ["./scripts/plan.sh"] }`, printing a `BuildList`. It must be read-only and stay off the network, like a status command.

**Definition of ready.** (From v0.2.22.) Links say what a build waits for; a team often also wants a build written up before anyone picks it up. Say what it needs with `"ready": { "requires": ["summary", "rank", "labels.size"] }` (any of `summary`, `rank`, `labels.<key>`, `annotations.<key>`): a build missing one isn't ready (`not refined: no summary`), and `check` lists them.

**Rank: what to pick first.** (From v0.2.23.) Orders say "not before"; rank says "this first". Give builds a number (`"rank": 1`, or a `columns.rank` cell), lower first, and `chiefstew ready` lists by it. Equal ranks are interchangeable on purpose: give several builds the same rank rather than chaining them with `after` when any of them could go next. A build with no rank hasn't been triaged: it's listed last, `ready` names it, and `check` counts them. A claimed build has already been chosen, so it's never counted as untriaged (from v0.2.24). To keep untriaged builds out of `ready` altogether, add `rank` to the definition of ready.

**Stages.** (From v0.2.22.) Every build has a stage, like a column on a board: `backlog` → `planned` → `ready` → `claimed` → `inProgress` → `inReview` → `done` (or `dropped`). It's computed from the plan, the claims and status, so nothing extra is written down; `chiefstew plan` gives each build's, and `check` counts them.

**Claims: who has what.** (From v0.2.22.) What's ready is the same for everyone; claims say who has taken a build on, so `chiefstew ready` lists the builds that are unclaimed or yours, and `chiefstew ready --everyone` lists them all, grouped by person. With no setup, whoever makes the first commit on a build's branch has it, and a branch with no commits of its own yet is claimed, not started. A repo that commits a claim before branching can say how to recognise one (`workflow.claimCommit`), and empty branches then say who and when. To claim a build before branching, say so in the plan (`spec.claimedBy`, `columns.claimedBy`); since claims change faster than the plan, a repo can keep them in a file of their own. JSON Lines is the format to prefer:

```json5
{ "v": 1, "plan": { "file": "docs/plan.jsonl" }, "claims": { "file": "docs/claims.jsonl" } }
```

```json
{"build": "012", "by": "kai", "at": "2026-11-20"}
{"build": "013", "by": "Sam Lee"}
{"build": "012", "by": ""}
```

A later line replaces an earlier one, so the last line releases 012. A file that hands out build IDs says who created each build, not who has it: don't point `claims` at it. A repo that already keeps claims in a markdown table can point at it with `columns` instead: `"claims": { "file": "docs/claims.md", "columns": { "num": "#", "by": "Claimed by", "at": "Claimed" }, "unclaimed": "^(unassigned|tbd)$" }`. `unclaimed` names values that mean nobody. A program can print the lines instead: `"claims": { "command": ["./scripts/claims.sh"] }`, read-only and off the network like a status command. Every key is in the contract, § 4d.

A claim is yours when it names your git name or email in that repo, or one of your aliases (`chiefstew me add NAME`, kept in Chief Stew's settings, never in the repo). `chiefstew me` shows who that is. `check` lists claims that have had no work on them for more than 14 days (`claims.staleAfterDays`), and a branch with nothing of its own yet shows in the panel as **claimed, not started**. Only a build that's ready and claimed, or has an empty branch, can go stale: one claimed early is waiting on the plan.

With `plan` set, it's the source of builds even if there's a `roadmap` too. Check it:

```sh
chiefstew check    # the Plan section: every build and its links; lines not read; unknown IDs; cycles
chiefstew plan     # every build with its computed status and conditions (contract § 4d)
chiefstew ready    # the builds that can start now, unclaimed or yours; on stderr, why each next build isn't, the backlog's size, and how many others have claimed
chiefstew ready --everyone  # every build that can start now, grouped by person
chiefstew ready --backlog   # the backlog's builds
chiefstew me       # who "me" is for claims here
```

Add `--worktree` to `check`, `plan` or `ready` to read the roadmap or plan file as it is on disk, uncommitted, instead of from the default branch: preview an edit before committing it. (From v0.2.21.)

`check` lists every line it couldn't read and why, IDs in `dependsOn` that aren't builds, links to other repos (not followed yet), and cycles; any of the first three, or a cycle, fails it.

## Safety

The engine only reads files inside the repo and its worktrees (256 KB at most each; a roadmap and each of its archive files 1 MB) and runs a fixed set of read-only git commands (`worktree list`, `for-each-ref`, `log`, `show`, `cat-file`, `ls-tree`, `rev-parse`, `symbolic-ref`, `config`, `remote`, `merge-base`, `merge-tree`, `diff`, `rev-list`) with `GIT_OPTIONAL_LOCKS=0`. Nothing from the repo is executed, with two exceptions the repo opts into: a `plan.command` and a `claims.command`, which `chiefstew check`, `plan` and `ready` run the way status commands run (contract § 6), as does the Add Repo wizard's live check. The app never polls a claims command.
