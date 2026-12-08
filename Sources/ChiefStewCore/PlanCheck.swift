import Foundation

extension WorkflowCheck {
    /// The Plan part of `check`: where the builds came from, each build and its links, and
    /// everything not read or not resolved, so nothing in the plan goes unexplained. Static: it
    /// doesn't read status, so `Ready` is `chiefstew ready`'s job.
    static func plan(
        repo: String, config c: RepoConfig, client: StatusClient, report: StatusReport? = nil,
        aliases: [String] = [], now: Date = Date()
    ) -> Result {
        guard let read = PlanReader.read(repo: repo, config: c, client: client) else {
            return Result(ok: true, summary: "", text: "")
        }
        var lines: [String] = []
        let plan: Plan
        switch read {
        case .failure where c.plan == nil && c.planProblem == nil:
            // The roadmap's own section already says what's wrong.
            return Result(ok: false, summary: "", text: "")
        case .failure(let p):
            return Result(ok: false, summary: "plan ✗", text: "Plan\n✗ \(p.message)" + (p.hint.map { "\n  \($0)" } ?? ""))
        case .success(let r): plan = r
        }
        var ok = true
        var from: String
        switch plan.source {
        case .file(let f):
            from = "\(f) on \(plan.ref) · \(max(1, plan.bytes / 1024)) KB"
            if plan.fromOrigin {
                from += plan.fetchedAt.map { " · as of the last fetch, \(Durations.ago(Date().timeIntervalSince($0)))" } ?? " · as of the last fetch"
            }
        case .command(let argv): from = "the command \(RepoConfig.display(argv))"
        case .roadmap(let f): from = "the roadmap's rows (\(f))"
        }
        lines.append("Plan · \(c.repoID(repo: repo)) · from \(from)")
        if c.plan != nil && (c.roadmap != nil || c.roadmapProblem != nil) {
            lines.append("⚠ Both \"plan\" and \"roadmap\" are set: builds come from the plan; the roadmap is still read for the Roadmap tab.")
        }

        // Status from the built-in engine (it runs nothing from the repo), so a dependency on a
        // live build the plan doesn't list resolves here as it does in `plan` and `ready`. A
        // status command isn't run by check; such a link may still resolve there.
        var snapshot = RepoSnapshot(path: repo)
        if let spec = c.workflow { snapshot.status = report ?? WorkflowEngine(repo: repo, spec: spec).run().report }
        var claimsRead: Swift.Result<Claims, RoadmapProblem>?
        if let spec = c.claims { claimsRead = ClaimsReader.read(repo: repo, spec: spec, client: client) }
        let me = Identity.read(repo: repo, aliases: aliases)
        let graph = BuildGraph.make(
            plan: plan, repoID: c.repoID(repo: repo), snapshot: snapshot,
            claims: try? claimsRead?.get(), me: me, requires: c.readyRequires)
        let builds = plan.builds
        var counts: [Lifecycle: Int] = [:]
        for b in builds { counts[b.spec.lifecycle, default: 0] += 1 }
        let words: [Lifecycle: String] = [.done: "done", .folded: "folded", .dropped: "dropped", .active: "in progress", .next: "next", .planned: "planned", .backlog: "in the backlog"]
        let breakdown = [Lifecycle.done, .active, .next, .planned, .backlog, .folded, .dropped]
            .compactMap { s in counts[s].map { "\($0) \(words[s]!)" } }.joined(separator: ", ")
        let links = builds.reduce(0) { $0 + ($1.spec.dependsOn?.count ?? 0) }
        let orders = builds.reduce(0) { $0 + ($1.spec.after?.count ?? 0) }
        let held = builds.filter { $0.spec.hold != nil }.count
        let ranked = builds.filter { $0.spec.rank != nil }.count
        let orderText = (orders == 0 ? "" : ", \(orders) order\(orders == 1 ? "" : "s") (after)") + (held == 0 ? "" : ", \(held) held")
        let isRoadmap: Bool
        if case .roadmap = plan.source { isRoadmap = true } else { isRoadmap = false }
        if builds.isEmpty && isRoadmap {
            // The roadmap's own section explains its rows; none has an ID, so none is a build.
            lines.append("No numbered rows, so no builds: only rows with an ID can be linked.")
        } else if builds.isEmpty {
            lines.append("✗ No builds read.")
            ok = false
        } else {
            lines.append("✓ \(builds.count) build\(builds.count == 1 ? "" : "s"), \(links) link\(links == 1 ? "" : "s") (dependsOn)\(orderText): \(breakdown)")
        }

        if links == 0 && orders == 0 && !builds.isEmpty {
            lines.append(isRoadmap
                ? "⚠ No links between builds. To say what waits on what, add a depends column (roadmap.columns.depends) or read links from the status text (roadmap.depends.match). docs/workflow.md § Plan."
                : "⚠ No links between builds: add spec.dependsOn to say what waits on what.")
        }
        // Every build, so each line of the plan is accounted for.
        let unit = { () -> String in if case .command = plan.source { return "item" } else { return "line" } }()
        if links > 0 || orders > 0 || held > 0 || !isRoadmap {
            lines.append("")
            for b in builds {
                var line = "  \(unit) \(plan.lines[b.id].map(String.init) ?? "?")\(plan.files[b.id].map { " of \($0)" } ?? "")  \(b.id) \(b.spec.title) · \(b.spec.lifecycle.rawValue)"
                if let deps = b.spec.dependsOn { line += "  ← \(deps.joined(separator: ", "))" }
                if let after = b.spec.after { line += "  after \(after.joined(separator: ", "))" }
                if let hold = b.spec.hold { line += "  held: \(hold)" }
                lines.append(line)
            }
        }

        func list(_ title: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            lines.append("")
            lines.append("  \(title):")
            for i in items.prefix(30) { lines.append("    · \(i)") }
            if items.count > 30 { lines.append("    · …and \(items.count - 30) more") }
        }
        func at(_ id: String) -> String { plan.lines[id].map { " (\(unit) \($0)\(plan.files[id].map { " of \($0)" } ?? ""))" } ?? "" }
        list("Not read", plan.skipped.map { "\(unit) \($0.line): \($0.message)" })
        list("Read, with a warning", plan.warnings.map { "\(unit) \($0.line): \($0.message)" })
        if !isRoadmap {
            list("Duplicates (the first wins)", plan.duplicates.map { "\($0.num) on \(Roadmap.at($0.line, $0.file)), first on \(Roadmap.at($0.firstLine, $0.firstFile))" })
        }
        let unknownTitle = c.status != nil
            ? "Unknown IDs in dependsOn (not in the plan; status isn't read by check, so a live build would resolve in chiefstew ready)"
            : "Unknown IDs in dependsOn (not in the plan or status)"
        list(unknownTitle, graph.unknown.filter { $0.kind == .dependsOn }.map { "\($0.from) → \($0.to)\(at($0.from))" })
        list(unknownTitle.replacingOccurrences(of: "in dependsOn", with: "in after"),
            graph.unknown.filter { $0.kind == .after }.map { "\($0.from) after \($0.to)\(at($0.from))" })
        list("Links to other repos (not followed yet)", graph.otherRepo.map { "\($0.from) \($0.kind == .after ? "after" : "→") \($0.to)\(at($0.from))" })
        list("Cycles (none of these can be ready)", graph.cycles.map { ($0 + [$0[0]]).joined(separator: " → ") })
        if isRoadmap, let r = plan.roadmap, let section = c.roadmap?.dependsSection {
            lines.append("")
            let linked = Set(r.links.keys).union(r.afterLinks.keys).union(r.holds.keys).union(r.claimedBy.keys)
            lines.append("  Links tables (\"\(section)\"): \(r.linkRows) row\(r.linkRows == 1 ? "" : "s") read, links for \(linked.count) ID\(linked.count == 1 ? "" : "s")")
            let ids = Set(builds.map(\.id))
            let orphans = linked.filter { !ids.contains($0) }.sorted { (r.linkLines[$0] ?? 0) < (r.linkLines[$1] ?? 0) }
            // These fail check, so say so: read as "ignored" they looked harmless.
            list("✗ Links for IDs that aren't builds in the roadmap (add their rows, or remove the links)", orphans.map { id in
                var s = "line \(r.linkLines[id] ?? 0) \(id)"
                if let d = r.links[id], !d.isEmpty { s += " ← \(d.joined(separator: ", "))" }
                if let a = r.afterLinks[id], !a.isEmpty { s += " after \(a.joined(separator: ", "))" }
                if let h = r.holds[id] { s += " held: \(h)" }
                if let by = r.claimedBy[id] { s += " claimed by \(by)" }
                return s
            })
            if !orphans.isEmpty { ok = false }
        }
        if isRoadmap, let r = plan.roadmap {
            list("Rows without an ID (not builds)", r.rows.filter { $0.num == nil }.map { "\(Roadmap.at($0.line, $0.file)) \($0.name.isEmpty ? "(no name)" : $0.name)" })
            if c.roadmap?.dependsMatch != nil {
                let prose = graph.unknown.filter { $0.kind == .dependsOn && plan.fromProse[$0.from]?.contains($0.to) == true }
                if !prose.isEmpty {
                    lines.append("")
                    lines.append("⚠ roadmap.depends.match found IDs that aren't rows. Prose is fragile: a depends column (roadmap.columns.depends) says the same thing sturdily.")
                }
            }
        }
        if ranked > 0 {
            lines.append("")
            let unranked = graph.untriaged
            lines.append("  Rank: \(ranked) build\(ranked == 1 ? "" : "s") ranked; \(unranked.isEmpty ? "every unclaimed ready build has one" : "\(unranked.count) unclaimed ready build\(unranked.count == 1 ? "" : "s") without one (untriaged)")")
            if !unranked.isEmpty {
                lines.append("    · " + unranked.prefix(20).map { "\($0.id) \($0.spec.title)" }.joined(separator: ", ") + (unranked.count > 20 ? ", …" : ""))
            }
        }
        if !c.readyRequires.isEmpty {
            lines.append("")
            lines.append("  Definition of ready: every build needs \(c.readyRequires.joined(separator: ", "))")
            let unrefined = graph.builds.filter { $0.status?.condition("Ready")?.reason == "NotRefined" }
            list("Not refined, so not ready (\(unrefined.count))", unrefined.map { "\($0.id) \($0.spec.title): \($0.status?.condition("Ready")?.message ?? "")" })
        }
        // Status is read only from a workflow description, so without one nothing is live here.
        var stages: [Stage: Int] = [:]
        for b in graph.builds { if let s = b.status?.stage { stages[s, default: 0] += 1 } }
        if !stages.isEmpty {
            lines.append("")
            lines.append("  Stages: " + [Stage.backlog, .planned, .ready, .claimed, .inProgress, .inReview, .done, .dropped].compactMap { s in stages[s].map { "\($0) \(s.words)" } }.joined(separator: ", ")
                + (c.workflow == nil ? " (status isn't read here, so nothing shows as started)" : ""))
        }
        let claimed = claimsSection(config: c, graph: graph, read: claimsRead, me: me, now: now)
        if !claimed.lines.isEmpty {
            lines.append("")
            lines += claimed.lines
            if !claimed.ok { ok = false }
        }
        if !plan.skipped.isEmpty || !graph.unknown.isEmpty || !graph.cycles.isEmpty { ok = false }
        if !isRoadmap && !plan.duplicates.isEmpty { ok = false }
        let summary = builds.isEmpty ? (isRoadmap ? "plan 0 builds" : "plan ✗")
            : "plan \(builds.count) builds, \(links) links" + (orders == 0 ? "" : ", \(orders) orders") + (held == 0 ? "" : ", \(held) held")
        return Result(ok: ok, summary: summary, text: lines.joined(separator: "\n"))
    }

    /// The Claims part of the Plan section (from v0.2.22): where claims came from, who "me" is,
    /// what was ignored, and claims with no work on them for longer than `staleAfterDays`. Stale
    /// claims are a warning, never a failure.
    static func claimsSection(
        config c: RepoConfig, graph: BuildGraph, read: Swift.Result<Claims, RoadmapProblem>?, me: Identity, now: Date
    ) -> (lines: [String], ok: Bool) {
        let claimed = graph.builds.filter { $0.status?.claim != nil }
        guard c.claims != nil || c.claimsProblem != nil || !claimed.isEmpty || !graph.unstarted.isEmpty else { return ([], true) }
        var lines: [String] = []
        var ok = true
        let days = c.claims?.staleAfterDays ?? ClaimsSpec.defaultStaleAfterDays
        if let p = c.claimsProblem {
            lines.append("Claims")
            lines.append("✗ claims in .chiefstew.json: \(p)")
            ok = false
        } else if let spec = c.claims {
            switch read {
            case .failure(let p)?:
                lines.append("Claims · from \(spec.source.description)")
                lines.append("✗ \(p.message)" + (p.hint.map { "\n  \($0)" } ?? ""))
                ok = false
            case .success(let r)?:
                var from = spec.source.description
                if case .file = spec.source { from += " on \(r.ref)" }
                if r.fromOrigin { from += r.fetchedAt.map { " · as of the last fetch, \(Durations.ago(now.timeIntervalSince($0)))" } ?? " · as of the last fetch" }
                lines.append("Claims · from \(from)" + (spec.columns == nil ? "" : " (a markdown table)"))
                let nobody = r.entries.values.filter { $0.by == nil }.count
                lines.append("\(r.skipped.isEmpty || r.read > 0 ? "✓" : "✗") \(r.read) line\(r.read == 1 ? "" : "s") read, for \(r.entries.count) build\(r.entries.count == 1 ? "" : "s")"
                    + (nobody == 0 ? "" : " (\(nobody) say\(nobody == 1 ? "s" : "") nobody)")
                    + (r.skipped.isEmpty ? "" : "; \(r.skipped.count) not read"))
                // In a table, rows without an ID are ordinary; in JSON Lines, a bad line is a mistake.
                if spec.columns == nil ? !r.skipped.isEmpty : r.read == 0 { ok = false }
                func list(_ title: String, _ items: [String]) {
                    guard !items.isEmpty else { return }
                    lines.append("  \(title):")
                    for i in items.prefix(20) { lines.append("    · \(i)") }
                    if items.count > 20 { lines.append("    · …and \(items.count - 20) more") }
                }
                list("Not read", r.skipped.map { "line \($0.line): \($0.message)" })
                list("Read, with a warning", r.warnings.map { "line \($0.line): \($0.message)" })
            case nil: break
            }
        } else {
            let sources = Set(claimed.compactMap { $0.status?.claim?.source })
            let names = [(Claim.Source.plan, "the plan"), (.branch, "the branches")].filter { sources.contains($0.0) }.map(\.1)
            lines.append("Claims · from " + (names.isEmpty ? "the plan" : names.joined(separator: " and ")))
        }
        let fromBranches = claimed.filter { $0.status?.claim?.source == .branch }.count
        if c.claims != nil && fromBranches > 0 {
            lines.append("  · \(fromBranches) more from the branches (whoever made the first commit of its own)")
        }
        lines.append("  You: \(me.description)" + (me.aliases.isEmpty ? " · claimed under another name too? chiefstew me add NAME" : ""))
        let mine = claimed.filter { $0.status?.claim?.mine == true }.count
        lines.append("  \(claimed.count) build\(claimed.count == 1 ? "" : "s") claimed: \(mine) yours, \(claimed.count - mine) others'")
        if !graph.claimsNotInPlan.isEmpty {
            let shown = graph.claimsNotInPlan.prefix(12).joined(separator: ", ")
            lines.append("  · \(graph.claimsNotInPlan.count) claim\(graph.claimsNotInPlan.count == 1 ? " names a build" : "s name builds") not in the plan (ignored): \(shown)\(graph.claimsNotInPlan.count > 12 ? ", …" : "")")
        }
        if graph.claimsOnClosed > 0 {
            lines.append("  · \(graph.claimsOnClosed) claim\(graph.claimsOnClosed == 1 ? " is" : "s are") on builds that are done, folded or dropped (ignored)")
        }
        if !graph.claimConflicts.isEmpty {
            lines.append("  · The plan and the claims source disagree (the claims source wins):")
            for x in graph.claimConflicts.prefix(20) {
                lines.append("    \(x.build): the plan says \(x.plan), the claims source says \(x.claims ?? "nobody")")
            }
            if graph.claimConflicts.count > 20 { lines.append("    …and \(graph.claimConflicts.count - 20) more") }
        }
        // Whether a claimed build has work on it comes from status, which check reads only from
        // a workflow description. Without one, "no branch" would be a guess.
        let stale = c.workflow == nil ? [] : graph.staleClaims(after: days, now: now)
        if c.workflow == nil && !graph.unstarted.isEmpty {
            lines.append("  · Stale claims aren't listed: check reads status only from a workflow description, so it can't tell which claimed builds have work on them.")
        }
        if !stale.isEmpty {
            lines.append("  ⚠ Claimed over \(days) day\(days == 1 ? "" : "s") ago, not started (\(stale.count)):")
            for u in stale.prefix(20) {
                let title = graph.build(u.build)?.spec.title ?? ""
                let who = u.claim.map { $0.mine ? "you" : $0.by } ?? "no one named"
                let age = u.since.map { Int(now.timeIntervalSince($0) / 86400) } ?? 0
                let day = u.since.map { LooseDate.day($0) } ?? "?"
                let work = u.branch.map { "\($0) has nothing of its own" } ?? "no branch"
                lines.append("    \(u.build) \(title): \(who), since \(day) (\(age) days), \(work)")
            }
            if stale.count > 20 { lines.append("    …and \(stale.count - 20) more") }
        }
        let undated = graph.unstarted.filter { $0.since == nil }.count
        if undated > 0, c.workflow != nil {
            lines.append("  · \(undated) claim\(undated == 1 ? "" : "s") with no work on \(undated == 1 ? "it has" : "them have") no date, so \(undated == 1 ? "it" : "they") can't be aged")
        }
        return (lines, ok)
    }
}
