# Plan: integration as files the repo writes

Status: **steps written, for review; not started.** Agreed in direction with the owner (2026-12-02). The open questions were decided the same day (below); the build steps for the first release are under "v0.2.29: the first release".

## Why

Chief Stew is the presentational layer over data a repo owns, as files in git (`architecture.md`, the first decision that holds). It shows what the repo's process writes down, and it's worth most when that process writes down everything it should: what's planned, what's ready, who has what, where each build is.

Two things stand in the way today:

1. **Getting more out of it isn't a visible path.** A repo can work with agents only, then status, a roadmap, links, claims, a definition of ready, ranks. Each step is documented, but nothing tells a repo which step it's on or what the next one adds. People stop at whatever worked first.
2. **Teammates without the app have no part in it unless their tooling writes files.** The `chiefstew` command ships inside the macOS app, so a teammate's hooks and scripts can't call it. Anything their tooling contributes must be a plain file or git: a claim line, a progress file, a branch.

The question is: **what does a repo's own tooling write, and how does a repo know what to add next?**

## Principles

- **The repo owns the data; Chief Stew presents it.** Every step is a file the repo commits (or a branch it cuts), read from local git. Commands stay escape hatches. Chief Stew never writes to a repo.
- **Each step works alone and says what the next one adds.** Minimal setup is the start of the journey, not a lesser mode.
- **The setup prompt does the writing.** An agent adds the files and the repo's own hooks or scripts that keep them current; the owner reviews and commits. Nobody edits `.chiefstew.json` by hand (the onboarding-first rule).
- **Nothing needs the app to take part.** A teammate's process writes the same files whether or not they run Chief Stew.

## The ladder

Each rung is what a repo has, what it unlocks, and the file that adds it.

| Rung | The repo has | Unlocks | Added by |
|---|---|---|---|
| 0 | Nothing | Agents: who's working, who's asking | The Claude Code hooks (Chief Stew's own, per machine) |
| 1 | `.chiefstew.json` with a `workflow` | Builds in flight, phases, gates, tasks | The setup prompt |
| 2 | A roadmap or plan file | The Roadmap tab: what's next, what's done | `chiefstew prompt roadmap` |
| 3 | Links (`dependsOn`, `after`, holds) | `chiefstew ready`: what can start now | `chiefstew prompt plan` |
| 4 | Claims and a definition of ready | `ready` per person, stages, stale claims | A claims file, or `workflow.claimCommit`; `ready.requires` |
| 5 | Ranks | `ready` in priority order; untriaged builds named | `spec.rank` or a rank column |
| 6 | The repo's tooling keeps it current | Everything above stays true without anyone tending it | Hooks or scripts the setup prompt adds: append a claim line when a build is taken, write the progress file as phases move |

Rungs 2 to 5 can come in any order once 1 is there; the table is the usual order.

## What to build

1. **`check` says which rung a repo is on and what the next one adds.** One line at the top of `check` (and in the wizard's live result): "Rung 3 of 6: links. Next: claims, so `ready` shows each person theirs. `chiefstew prompt claims`." Derived from `.chiefstew.json` and what was read, never stored.
2. **`chiefstew prompt claims`** (and a prompt per rung that lacks one): has an agent add the claims file and, where the repo has a harness or scripts, the line that appends a claim when a build is taken.
3. **A file layout section in `workflow.md`:** every file a repo's tooling may write, its format, and which rung it belongs to, on one page. Today it's spread across § 4 of the contract and workflow.md.
4. **A WIP limit** (later, its own release): `"ready": { "limit": 3 }` or per person, so `ready` says "at your limit" instead of offering more. It's the tension between lanes that makes a pull system work, and stages give it something to count.

## Not doing

- Shipping the `chiefstew` command without the app so teammates can feed Chief Stew: they feed it by writing files.
- Any write from Chief Stew into a repo, including "helpful" claim commits.
- A network service or shared state between machines: each Mac reads its own clone.

## Decided (owner, 2026-12-02)

- **Name the next step; don't number the rungs.** Repos don't climb in order (one had ranks and tooling-written claims but no definition of ready), so "rung 3 of 6" would mislead. `check` says what the repo has and the one thing to add next.
- **Each prompt adds the hook that keeps its file current, in the same prompt.** In every go/no-go run, what drifted was what people kept by hand (status cells, links to rows never written, undated or forgotten claims); what the repo's tooling wrote stayed true. So rung 6 stops being a rung: every step is either kept by the repo's tooling or kept by hand, and the prompt says which.
- **WIP limit: later, and only if real use asks** (recommended; the owner hasn't decided yet). A limit doesn't shorten `ready` (below it, every ready build is still listed, by rank); it stops one person starting too much. If it's wanted: per person first (`ready` is already per person), then per lane, since a lane worked one at a time is what chains of orders stood in for.

## v0.2.29: the first release

### 1. The next step, in `check` and the wizard

The steps, in the usual order. Each is worked out from `.chiefstew.json` and what was read; nothing is stored.

| Step | The repo has it when | Unlocks | Added by |
|---|---|---|---|
| Workflow | `workflow` (or a `status` command) | builds in flight, phases, gates, tasks | `chiefstew prompt` |
| Plan | `roadmap` or `plan`, read without a problem | the Roadmap tab | `chiefstew prompt roadmap` |
| Links | any `dependsOn`, `after` or hold | `chiefstew ready`: what can start | `chiefstew prompt plan` |
| Ranks | any build ranked, and `ready.requires` includes `rank` | `ready` in priority order, untriaged builds kept out | `chiefstew prompt plan` |
| Claims | a `claims` source, a claimed-by column or `spec.claimedBy`, or `workflow.claimCommit` | `ready` per person; claimed builds in the window | `chiefstew prompt claims` (new) |
| Dated claims | every claim with no work on it has a date | stale claims in `check` | `chiefstew prompt claims` |

The first step a repo lacks is its next, in that order; "Agents" needs nothing and isn't listed. A step that can't apply is skipped (no plan, so no links). The line goes first in `check`, after the repo's name, and last in the wizard's live result:

```
my-app · workflow from .chiefstew.json
Has: workflow, plan, links. Next: ranks, so `chiefstew ready` lists by priority and keeps untriaged builds out. Run: chiefstew prompt plan
```

With every step: `Has: workflow, plan, links, ranks, claims, dated claims. Nothing to add.` When a problem stops a step being read (a roadmap that fails), fixing it is the next step and the line says so.

Tests: each step present and missing, the order, skipping, a problem, and the wizard's line.

### 2. `chiefstew prompt claims`, and "keep it current" in every prompt

- **`chiefstew prompt claims`** (new): has an agent add claims the lightest way that fits: a claimed-by column (and a claimed-on column) in the roadmap, a claims file (`docs/claims.jsonl`), or `workflow.claimCommit` if the repo already commits a claim before branching. It says that who created a build isn't who has it (an ID allocator isn't a claims source).
- **`chiefstew prompt plan`** grows to cover ranks and `ready.requires`: rank builds (equal when interchangeable), keep priority out of `after`, and add `rank` to the definition of ready.
- **Every prompt (`prompt`, `roadmap`, `plan`, `claims`) ends with the same step, "Keep it current":** find the repo's own tooling (scripts, a harness, hooks, CI, agent instructions); for each file the prompt added or changed, add the write at the moment it happens (a build is claimed: write the claim; triaged: write its rank; a phase starts: write the state line), in the repo's tooling, never in Chief Stew. If the repo has no tooling, add one line to the agent instructions and tell the owner that file is kept by hand. Leave everything uncommitted.

Tests: each prompt has the keep-current step and names its files; `prompt claims` for a repo with and without a roadmap.

### 3. "Files a repo writes", one section in `workflow.md`

Every file and git fact Chief Stew reads, on one page: what it is, its format (linking the contract section), when the repo's tooling writes it, and which step it belongs to: `.chiefstew.json`; each build's state file (and its phases, gates and tasks); the branch (its name, and a claim commit); the roadmap or `plan.jsonl`; the claims file. It's bundled into every prompt, so an agent adding a hook knows exactly what to write.

### Not in this release

- A WIP limit (above).
- Telling whether a file is kept by tooling or by hand: `check` can't know, and guessing would be noise. The prompts ask instead.
