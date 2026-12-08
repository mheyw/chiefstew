import Foundation

/// The prompt the Add Repo wizard runs with the owner's coding agent inside a repo (or prints
/// with `chiefstew prompt`). The agent describes the repo's process in `.chiefstew.json`'s
/// `"workflow"` (data, not code), checks it with `chiefstew check`, and iterates. The contract
/// and the workflow format are included, so it works for a repo that has never heard of Chief Stew.
public enum SetupPrompt {
    public static func make(
        repo: String, config: RepoConfig, problem: String?, contract: String?, workflowDoc: String?,
        cli: String
    ) -> String {
        let name = URL(fileURLWithPath: repo).lastPathComponent
        var now: String
        switch config.source {
        case .none: now = "It has no `.chiefstew.json` yet, so Chief Stew only shows its agents."
        case .workflow: now = "It already has a `.chiefstew.json` workflow. Improve it."
        case .file: now = "It has a `.chiefstew.json` with a status command."
        }
        if let problem { now += " Last check: \(problem)" }
        let cs = quoted(cli)

        return """
            Set up this repo (\(name)) for Chief Stew.

            Chief Stew is a macOS menu-bar app that shows, live, what's in flight in a repo and what needs the owner: a build waiting for sign-off, finished work that isn't merged, an agent asking a question. You'll describe how this repo tracks its work (and, if it tracks little, offer to add a light way to). Chief Stew reads the description and works the rest out. You don't write a program, and nothing in the repo is executed.

            Current state: \(now)

            Steps:

            1. **Study how the repo tracks work in flight.** Look at its branches and git worktrees (`git branch`, `git worktree list`), and at plan, progress or status files, task checklists, docs folders, agent instructions (CLAUDE.md, AGENTS.md) and CI config. Decide what one "build" is here: a feature branch, a worktree, or a folder per piece of work. For each build, find where the repo writes down its current state, its phases or steps, any sign-off point (a gate: review, approval, QA) and its tasks. **Check that the state line really moves:** read its history (`git log -p` on the file). If it's only rewritten at phase boundaries, so it says "step 1" or names a step long finished while work goes on, it will mislead whoever reads it. Tell the owner, and offer a light way to record the current step when a long one starts (a review, a full test run, a migration), with the time it started: a line in the agent instructions, or a small command if the repo already has scripts that write the state. Change nothing without the owner's yes.

            2. **If the repo already records these, describe what's there** (step 3). Don't change its files.

            **If it records little or nothing, offer to add a little structure. Don't just describe the bare minimum.** Chief Stew is most useful when each build says where it's at and when it's waiting for the owner. Briefly tell the owner what they'd gain, then offer two or three options that fit how they already work, lightest first. For example:
               a. **Watch only:** one build per branch or worktree, with the last commit as its state. No changes to the repo.
               b. **A status file per build:** e.g. `STATUS.md` (or a folder per build) with a one-line state, a `Review: waiting` / `Review: approved` line for sign-off, and optionally task checkboxes.
               c. **A plan per build:** phases as checkboxes, tasks, and a sign-off line, for teams that work in stages.
               Then **ask the owner which they want, and wait for the answer.** Change nothing in the repo without their yes. If you can't ask (a non-interactive run), describe what exists (option a) and list the options in your summary.

               If they choose b or c:
               - Add a small template (e.g. `docs/templates/STATUS.md`), and fill one in for each build already in flight, from what you can see on its branch.
               - So it stays accurate, add a short section to the repo's agent instructions (`AGENTS.md` or `CLAUDE.md`; create `AGENTS.md` if there's neither). Tell agents to create the file when starting a build, replace the state line when a long step starts (a review, a full test run, a migration) with the time it started, set the sign-off line to waiting when they need the owner, and tick tasks as they finish them. Start the state line as the phase name alone, never "step 1". Keep it to a few lines, in the repo's own voice.
               - Leave everything uncommitted for review.

            3. **Write `.chiefstew.json`** at the repo root, as JSON5 (comments welcome). Put a `"workflow"` in it, as described in "The workflow format" below. Describe only what the repo really records, including any structure you added in step 2. Leave out anything the defaults already handle well. If the repo keeps its plan in a file (builds with IDs and statuses: a roadmap or backlog), also describe it in a top-level `"roadmap"` (see "Roadmap" in the format below).

            4. **Check it:** run `\(cs) check` in the repo. It prints every build it found, what it skipped and why, and for each field what matched and why anything didn't. Fix the description and run it again until it's right. **Read the skipped list too:** if it skipped something that's real work in flight, adjust the description so it's included (the reason says how). `\(cs) status` prints the exact JSON Chief Stew will show. If nothing is in flight right now, `check` still confirms the description is valid. To see the rules work on real data, try them on a branch you create in a scratch clone, then delete the clone.

            5. Only fall back to a `"status"` command (a program printing § 4 of the contract) if the process truly can't be described, and say why.

            6. Leave everything uncommitted, so the owner can review it. Tell them what you described, anything you added, and show the final `check` output.

            Notes:
            - If phases record when they start, the start needs a time as well as a date (`2026-10-06 09:10`): a date alone counts from midnight, so the build's clock is hours off. If the repo writes dates only, tell the owner and offer a line in the agent instructions to write the time.
            - Phases, gates and tasks are usually markdown: checkbox lines (`- [x] Design`) or lines like `Review: waiting`. Use `"list": "checkboxes"` for the first and a regular expression with named groups for the second. Group names: `n`, `name`, `done`, `started`, `doneAt` for phases; `gate`, `status`, `at` for gates.
            - `artefact` is the file a reviewer opens at a gate. `approve` is the exact command that signs a gate off, if the repo has one. Chief Stew copies it and never runs it.
            - `parked` (set aside) and `closed` (finished, waiting to merge) are regular expressions on the state line.
            - If builds are folders (one per piece of work, all on the main checkout), they're never merged, so say when one is finished with `done` (a regex on the state line): it then leaves the panel, and a roadmap shows it as done. Don't use `parked` for finished work. If each folder's file names the work (a heading like `# 012 · Login screen`), describe it with `title`, so the panel shows the name rather than the folder's.
            - If the tasks belong to one phase (a plan's tasks are built in an "implement" or "execute" phase), give `tasks` that phase's number as `phase`, so the count isn't shown for the rest of the build.
            - If each build records how long it's meant to take (e.g. `Size: L (2h)`), describe it with `budget` (a regex with named groups `hours` and `label`). Chief Stew then shows elapsed time against it.

            What not to add (Chief Stew already covers it, and a second source makes it double up):
            - **No Claude Code hooks and no `agent.*` events.** Chief Stew's own hooks, installed once for every repo, already say when an agent needs the owner, ends a turn or gets an answer.
            - **No desktop notifications** from the repo's scripts while Chief Stew is running (the contract's `alive` file says when). Chief Stew decides what to notify.
            - **Optional:** if the repo has scripts that open or sign off a gate, they may also send `\(cs) emit gate.waiting` / `gate.approved` (contract § 2.1) so the change shows at once instead of at the next status read. Only facts the repo alone knows; never required.

            ---

            # The workflow format

            \(workflowDoc ?? "See docs/workflow.md in the Chief Stew repo.")

            ---

            # The contract (for reference: what `chiefstew status` produces)

            \(contract ?? "See docs/event-contract.md in the Chief Stew repo.")
            """
    }

    /// `chiefstew prompt roadmap`: for a repo already set up, describe only where its plan is
    /// written down. Done when `check` explains every row.
    public static func roadmap(repo: String, config: RepoConfig, workflowDoc: String?, cli: String) -> String {
        let name = URL(fileURLWithPath: repo).lastPathComponent
        let cs = quoted(cli)
        var now = config.roadmap == nil
            ? "Its `.chiefstew.json` has no `roadmap` yet."
            : "Its `.chiefstew.json` already has a `roadmap`. Improve it."
        if config.source == .none { now = "It has no `.chiefstew.json` yet. Create one with only a `roadmap` (and `\"v\": 1`)." }
        if let p = config.roadmapProblem { now += " It has a problem: \(p)" }
        return """
            Describe this repo's (\(name)) roadmap for Chief Stew.

            Chief Stew is a macOS menu-bar app that shows what's in flight in a repo. A `roadmap` in `.chiefstew.json` tells it where the repo writes its plan down (builds that are done, in progress, marked next and still to come), so it can show what to pick up next. It's data: nothing in the repo runs. Don't change anything else in `.chiefstew.json`.

            Current state: \(now)

            Steps:

            1. **Find the plan.** Look for a markdown file listing builds or features with an ID and a status, usually in tables: a roadmap, backlog or build list. Pick the one the team keeps current. It must be committed on the default branch (Chief Stew reads it from git) and be under 1 MB. If it's big, or keeps growing with finished builds, have them moved to archive files and list those in `archive` (a `*` in a file name matches several): they're read with it, so links to them keep working.

            2. **Describe it** in a top-level `"roadmap"`, as in "Roadmap" in the format below:
               - `columns`: the header text of the ID column, and of the name and status columns.
               - `group.match`: a regular expression for the headings that name groups (stages, milestones, pools). Only tables under a matching heading are read, so summary or "sequencing" tables that repeat rows elsewhere are left out. Use a named group `name` to trim what's shown, without decoration such as em dashes.
               - `status`: regular expressions for `done` (with a `date` group if dates are written), `folded` (merged into another build), `dropped`, `active` (in progress) and `next` (marked as next up or ready). Look at every distinct status the file uses before writing them. Anything else counts as planned.

            3. **Check it:** run `\(cs) check` in the repo and read its Roadmap section. It lists every group, the tables it skipped and why, status text no rule matched, rows without an ID, and duplicates. Iterate until every table skipped is meant to be, every unmatched status really means "planned", and the duplicates are only rows the file repeats on purpose. `\(cs) roadmap` prints the rows as Chief Stew read them.

            4. Leave `.chiefstew.json` uncommitted. Tell the owner what you described and show the final `check` output.

            ---

            # The format

            \(workflowDoc ?? "See docs/workflow.md in the Chief Stew repo.")
            """
    }

    /// `chiefstew prompt plan`: describe the repo's plan as `Build` objects with links, so
    /// `chiefstew ready` can say what can start now. Done when `check`'s Plan section is clean.
    public static func plan(repo: String, config: RepoConfig, contract: String?, workflowDoc: String?, cli: String) -> String {
        let name = URL(fileURLWithPath: repo).lastPathComponent
        let cs = quoted(cli)
        var now: String
        if config.source == .none && config.roadmap == nil {
            now = "It has no `.chiefstew.json` yet. Create one with only `\"v\": 1` and the plan."
        } else if config.plan != nil {
            now = "Its `.chiefstew.json` already has a `plan`. Improve it."
        } else if config.roadmap != nil {
            now = "Its `.chiefstew.json` has a markdown `roadmap`, so its rows are already builds. They need links (step 2, option a)."
        } else {
            now = "Its `.chiefstew.json` has no `plan` or `roadmap` yet."
        }
        if let p = config.planProblem { now += " Its plan has a problem: \(p)" }
        if let p = config.roadmapProblem { now += " Its roadmap has a problem: \(p)" }
        return """
            Describe this repo's (\(name)) plan for Chief Stew, with what each build waits for.

            Chief Stew is a macOS menu-bar app that shows what's in flight in a repo. A plan lists the repo's builds (done, in progress, next and still to come) and, for each, the builds it depends on. From that, `\(cs) ready` lists what can start now, for people and for agents. It's data: Chief Stew runs nothing in the repo except, if you choose one, a read-only plan command. Don't change anything else in `.chiefstew.json`.

            Current state: \(now)

            Steps:

            1. **Find what the repo already has:** a roadmap or backlog file, an issue list, notes, the build folders or branches. Pick the source the team keeps current.

            2. **Describe it, lightest first:**
               a. **The repo has a markdown roadmap with tables** (or you describe one in `"roadmap"`, as in "Roadmap" in the format below): add a depends column to its tables (IDs such as `012, 014`) and name it in `roadmap.columns.depends`. If the file already states links in its status text ("waits for 012"), `roadmap.depends.match` reads them without editing the file, but a column is sturdier. An order that isn't a dependency ("start after 020, though nothing needs it") goes in its own column, named in `roadmap.columns.after`; a reason to wait that isn't another build (a trigger, someone else's build) goes in a hold column, `roadmap.columns.hold`. Optionally name a summary column in `roadmap.columns.summary`.
               b. **No roadmap file:** write `docs/plan.jsonl`, one `Build` per line, in the order the work is meant to go (§ 4d below), and add `"plan": { "file": "docs/plan.jsonl" }`. It's read from the default branch in git, so it counts once committed there.
               c. **The plan lives somewhere only a program can read** (an issue tracker's local export, say): a `"plan": { "command": [...] }` printing a `BuildList`. It must be read-only and must not use the network.
               Use the build IDs the repo already uses (the ones status reports as `num`).

            3. **Propose the links; don't invent them.** Only add a dependency the source states or the owner confirms. If you can, show the owner the proposed links and ask before writing them. If you can't ask (a non-interactive run), add only links the source states and list the rest in your summary as suggestions.

            4. **Check it:** run `\(cs) check` in the repo and read its Plan section. Every line should be read; fix anything listed under "Not read", unknown IDs, and cycles. Then run `\(cs) ready` and compare its list with what the owner would pick up next.

            5. Leave everything uncommitted. Tell the owner what you described, the links you added and why, and show the final `check` and `ready` output.

            ---

            # The format

            \(workflowDoc ?? "See docs/workflow.md in the Chief Stew repo.")

            ---

            # The plan objects (contract § 4d)

            \(contract.flatMap { section($0, "### 4d") } ?? "See § 4d of docs/event-contract.md in the Chief Stew repo.")
            """
    }

    /// One `###` section of a markdown document, from its heading up to the next heading of the
    /// same or a higher level.
    static func section(_ doc: String, _ heading: String) -> String? {
        let lines = doc.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix(heading) }) else { return nil }
        var end = start + 1
        while end < lines.count, !(lines[end].hasPrefix("## ") || lines[end].hasPrefix("### ")) { end += 1 }
        return lines[start..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func quoted(_ cli: String) -> String {
        let safe = cli.allSatisfy { $0.isLetter || $0.isNumber || "/._-".contains($0) }
        return safe ? cli : "'" + cli.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
