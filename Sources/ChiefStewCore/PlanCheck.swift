import Foundation

extension WorkflowCheck {
    /// The Plan part of `check`: where the builds came from, each build and its links, and
    /// everything not read or not resolved, so nothing in the plan goes unexplained. Static: it
    /// doesn't read status, so `Ready` is `chiefstew ready`'s job.
    static func plan(repo: String, config c: RepoConfig, client: StatusClient, report: StatusReport? = nil) -> Result {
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
        let graph = BuildGraph.make(plan: plan, repoID: c.repoID(repo: repo), snapshot: snapshot)
        let builds = plan.builds
        var counts: [Lifecycle: Int] = [:]
        for b in builds { counts[b.spec.lifecycle, default: 0] += 1 }
        let words: [Lifecycle: String] = [.done: "done", .folded: "folded", .dropped: "dropped", .active: "in progress", .next: "next", .planned: "planned", .backlog: "in the backlog"]
        let breakdown = [Lifecycle.done, .active, .next, .planned, .backlog, .folded, .dropped]
            .compactMap { s in counts[s].map { "\($0) \(words[s]!)" } }.joined(separator: ", ")
        let links = builds.reduce(0) { $0 + ($1.spec.dependsOn?.count ?? 0) }
        let orders = builds.reduce(0) { $0 + ($1.spec.after?.count ?? 0) }
        let held = builds.filter { $0.spec.hold != nil }.count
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
                var line = "  \(unit) \(plan.lines[b.id].map(String.init) ?? "?")  \(b.id) \(b.spec.title) · \(b.spec.lifecycle.rawValue)"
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
        func at(_ id: String) -> String { plan.lines[id].map { " (\(unit) \($0))" } ?? "" }
        list("Not read", plan.skipped.map { "\(unit) \($0.line): \($0.message)" })
        list("Read, with a warning", plan.warnings.map { "\(unit) \($0.line): \($0.message)" })
        if !isRoadmap {
            list("Duplicates (the first wins)", plan.duplicates.map { "\($0.num) on line \($0.line), first on line \($0.firstLine)" })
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
            let linked = Set(r.links.keys).union(r.afterLinks.keys).union(r.holds.keys)
            lines.append("  Links tables (\"\(section)\"): \(r.linkRows) row\(r.linkRows == 1 ? "" : "s") read, links for \(linked.count) ID\(linked.count == 1 ? "" : "s")")
            let ids = Set(builds.map(\.id))
            let orphans = linked.filter { !ids.contains($0) }.sorted { (r.linkLines[$0] ?? 0) < (r.linkLines[$1] ?? 0) }
            list("Links for IDs that aren't builds in the roadmap (ignored)", orphans.map { id in
                var s = "line \(r.linkLines[id] ?? 0) \(id)"
                if let d = r.links[id], !d.isEmpty { s += " ← \(d.joined(separator: ", "))" }
                if let a = r.afterLinks[id], !a.isEmpty { s += " after \(a.joined(separator: ", "))" }
                if let h = r.holds[id] { s += " held: \(h)" }
                return s
            })
            if !orphans.isEmpty { ok = false }
        }
        if isRoadmap, let r = plan.roadmap {
            list("Rows without an ID (not builds)", r.rows.filter { $0.num == nil }.map { "line \($0.line) \($0.name.isEmpty ? "(no name)" : $0.name)" })
            if c.roadmap?.dependsMatch != nil {
                let prose = graph.unknown.filter { $0.kind == .dependsOn && plan.fromProse[$0.from]?.contains($0.to) == true }
                if !prose.isEmpty {
                    lines.append("")
                    lines.append("⚠ roadmap.depends.match found IDs that aren't rows. Prose is fragile: a depends column (roadmap.columns.depends) says the same thing sturdily.")
                }
            }
        }
        if !plan.skipped.isEmpty || !graph.unknown.isEmpty || !graph.cycles.isEmpty { ok = false }
        if !isRoadmap && !plan.duplicates.isEmpty { ok = false }
        let summary = builds.isEmpty ? (isRoadmap ? "plan 0 builds" : "plan ✗")
            : "plan \(builds.count) builds, \(links) links" + (orders == 0 ? "" : ", \(orders) orders") + (held == 0 ? "" : ", \(held) held")
        return Result(ok: ok, summary: summary, text: lines.joined(separator: "\n"))
    }
}
