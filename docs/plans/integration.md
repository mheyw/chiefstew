# Plan: integration as files the repo writes

Status: **proposed, not started.** Agreed in direction with the owner (2026-12-02); the steps below are for review before any building.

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

## Open, decide with the owner

- Should the ladder be numbered for people ("rung 3 of 6"), or only name the next step?
- Does each rung's prompt also add the repo-side hook that keeps the file current (rung 6), or is that a separate prompt?
- WIP limit: per repo, per person, or per stage?
