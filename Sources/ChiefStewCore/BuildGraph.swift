import Foundation

/// The plan joined with what's live: every build with its computed `status` (contract § 4d).
/// Pure. It's the one model behind `chiefstew plan`, `chiefstew ready` and `check`'s Plan
/// section (and, from phase 2, the Graph tab).
///
/// - Live wins: a build status reports is in progress, whatever the plan says.
/// - Live builds the plan doesn't list are added after the plan's, marked `inPlan: false`.
/// - `unlocks` is `dependsOn` read backwards. Edges into a cycle are reported, and every
///   member of a cycle is never `Ready`.
/// - Conditions come only from stated edges: nothing is inferred from prose or order.
public struct BuildGraph: Sendable, Equatable {
    /// A `dependsOn` entry, from the build that states it.
    /// A `dependsOn` or `after` entry, from the build that states it.
    public struct Link: Sendable, Equatable {
        public enum Kind: String, Sendable, Equatable { case dependsOn, after }
        public var from: String
        public var to: String
        public var kind: Kind = .dependsOn
    }

    public var repoID: String
    /// The plan's builds in its order, then live builds it doesn't list; each with `status`.
    public var builds: [Build]
    /// Each cycle's members, in plan order.
    public var cycles: [[String]] = []
    /// Links to an ID that's neither in the plan nor live.
    public var unknown: [Link] = []
    /// Links to a build in another repo (`other-id:012`): not followed in v1.
    public var otherRepo: [Link] = []
    /// Links between builds in this repo.
    public var edges: [Link] = []

    /// A build where the plan and the claims source name different people (the source wins).
    public struct ClaimConflict: Sendable, Equatable {
        public var build: String
        public var plan: String
        /// Nil: the source says nobody.
        public var claims: String?
    }

    /// A claim with no work on it (no branch, or a branch with nothing of its own yet). A
    /// branch with nothing of its own is a claim in itself, so it's here even when no one is named.
    public struct Unstarted: Sendable, Equatable {
        public var build: String
        public var claim: Claim?
        /// When it was claimed: its `at`, else the branch's last commit (the claim's own). Nil
        /// when neither says.
        public var since: Date?
        /// The branch, when there is one.
        public var branch: String?
    }

    public var claimConflicts: [ClaimConflict] = []
    /// Claims source entries for IDs that are neither in the plan nor live: ignored.
    public var claimsNotInPlan: [String] = []
    /// Claims on builds that are done, folded or dropped: ignored.
    public var claimsOnClosed = 0
    /// Builds in the `claimed` stage (taken on, not started), in plan order: `check` lists those
    /// claimed longer ago than `claims.staleAfterDays`.
    public var unstarted: [Unstarted] = []

    public func build(_ id: String) -> Build? { builds.first { $0.id == id } }

    /// Builds whose `Ready` is `True`, in plan order.
    public var ready: [Build] { builds.filter { $0.status?.condition("Ready")?.status == .true } }
    /// Backlog builds that aren't live: never ready, listed apart (`chiefstew ready --backlog`).
    public var backlog: [Build] { builds.filter { $0.spec.lifecycle == .backlog && $0.status?.live != true } }

    /// What `chiefstew ready` says on stderr after the list, for a person reading it: how many
    /// builds wait in the backlog, and why each build marked next isn't ready. Empty when
    /// there's nothing to say.
    /// What `chiefstew ready` lists: the ready builds that are unclaimed or mine. With
    /// `everyone`, every ready build: mine, then unclaimed, then each other person's
    /// (alphabetically), each in plan order.
    ///
    /// Within each, by rank (lower first, the unranked last), then plan order: equal ranks are
    /// interchangeable, so the plan's order decides between them.
    public func ready(everyone: Bool) -> [Build] {
        func group(_ b: Build) -> (Int, String) {
            guard everyone, let c = b.status?.claim else { return (0, "") }
            return c.mine ? (0, "") : (2, Identity.person(c.by))
        }
        func key(_ b: Build) -> (Int, String, Int, Double) {
            let g = group(b)
            let unclaimed = everyone && b.status?.claim == nil ? 1 : g.0
            return (unclaimed, g.1, b.spec.rank == nil ? 1 : 0, b.spec.rank ?? 0)
        }
        let list = everyone ? ready : ready.filter { $0.status?.claim.map(\.mine) ?? true }
        return list.enumerated().sorted { a, b in
            let (ka, kb) = (key(a.element), key(b.element))
            if ka.0 != kb.0 { return ka.0 < kb.0 }
            if ka.1 != kb.1 { return ka.1 < kb.1 }
            if ka.2 != kb.2 { return ka.2 < kb.2 }
            if ka.3 != kb.3 { return ka.3 < kb.3 }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// For a person, on stderr: with `everyone`, the ready builds grouped by person; without,
    /// how many ready builds others have claimed. Empty when no ready build is claimed.
    public func claimNotes(everyone: Bool, me: Identity?, repoLabel: String? = nil) -> [String] {
        let prefix = repoLabel.map { "\($0): " } ?? ""
        let claimed = ready.filter { $0.status?.claim != nil }
        guard !claimed.isEmpty else { return [] }
        var out: [String] = []
        if me?.isEmpty ?? true {
            out.append("\(prefix)No git identity here (user.name, user.email), so no claim counts as yours.")
        }
        // Each other person, by first appearance, under the name as first written.
        var people: [(key: String, name: String, builds: [Build])] = []
        for b in ready(everyone: true) {
            guard let c = b.status?.claim, !c.mine else { continue }
            let k = Identity.person(c.by)
            if let i = people.firstIndex(where: { $0.key == k }) { people[i].builds.append(b) } else { people.append((k, c.by, [b])) }
        }
        if everyone {
            func line(_ title: String, _ list: [Build]) {
                guard !list.isEmpty else { return }
                let shown = list.prefix(10).map { "\($0.id) \($0.spec.title)" }.joined(separator: ", ")
                out.append("\(prefix)\(title) (\(list.count)): \(shown)\(list.count > 10 ? ", …" : "")")
            }
            // In the order `ready --everyone` prints: by rank within each group.
            let ranked = ready(everyone: true)
            line("Yours", ranked.filter { $0.status?.claim?.mine == true })
            line("Unclaimed", ranked.filter { $0.status?.claim == nil })
            for p in people { line(p.name, p.builds) }
        } else if !people.isEmpty {
            let n = people.reduce(0) { $0 + $1.builds.count }
            let who = people.map { "\($0.name) \($0.builds.count)" }.joined(separator: ", ")
            out.append("\(prefix)\(n) ready build\(n == 1 ? " is" : "s are") claimed by others (\(who)): chiefstew ready --everyone lists \(n == 1 ? "it" : "them").")
        }
        return out
    }

    /// Unstarted claims older than `days`, oldest first. Claims with no date aren't listed.
    public func staleClaims(after days: Int, now: Date = Date()) -> [Unstarted] {
        unstarted.filter { u in u.since.map { now.timeIntervalSince($0) > Double(days) * 86400 } ?? false }
            .sorted { ($0.since ?? now) < ($1.since ?? now) }
    }

    /// Once a repo ranks anything, the ready builds nobody has claimed that have no rank: rank
    /// is for choosing, and a claimed build has been chosen.
    public var untriaged: [Build] {
        guard builds.contains(where: { $0.spec.rank != nil }) else { return [] }
        return ready.filter { $0.spec.rank == nil && $0.status?.claim == nil }
    }

    public func readyNotes(repoLabel: String? = nil) -> [String] {
        let prefix = repoLabel.map { "\($0): " } ?? ""
        var out: [String] = []
        let stuck = builds.filter { b in
            b.spec.lifecycle == .next && b.status?.live != true && b.status?.condition("Ready")?.status != .true
        }
        if !stuck.isEmpty {
            out.append("\(prefix)Marked next, but not ready:")
            for b in stuck.prefix(20) { out.append("  \(b.id) \(b.spec.title): \(b.status?.condition("Ready")?.message ?? "?")") }
            if stuck.count > 20 { out.append("  …and \(stuck.count - 20) more (chiefstew plan has them all)") }
        }
        let unranked = untriaged
        if !unranked.isEmpty {
            let shown = unranked.prefix(10).map(\.id).joined(separator: ", ")
            out.append("\(prefix)\(unranked.count) unclaimed ready build\(unranked.count == 1 ? " has" : "s have") no rank, so \(unranked.count == 1 ? "it's" : "they're") listed last: \(shown)\(unranked.count > 10 ? ", …" : "").")
        }
        let n = backlog.count
        if n > 0 { out.append("\(prefix)\(n) build\(n == 1 ? "" : "s") in the backlog, never ready: chiefstew ready --backlog lists \(n == 1 ? "it" : "them").") }
        return out
    }

    /// - Parameters:
    ///   - plan: the builds as written; nil when the repo has no plan (live builds only).
    ///   - snapshot: the repo's status. With no status and a `statusError`, nothing can be
    ///     called ready: `Ready` is `Unknown` (`StatusUnavailable`).
    ///   - board: for agent counts; nil leaves `agents` out (Chief Stew isn't installed).
    ///   - claims: the claims source, when the repo has one; it wins over `spec.claimedBy`.
    ///   - me: who "me" is, to mark claims `mine`.
    ///   - requires: the repo's definition of ready (`ready.requires`).
    public static func make(
        plan: Plan?, repoID: String, snapshot: RepoSnapshot, board: Board? = nil, claims: Claims? = nil, me: Identity? = nil,
        requires: [String] = []
    ) -> BuildGraph {
        var graph = BuildGraph(repoID: repoID, builds: plan?.builds ?? [])

        // What's live: one entry per build ID, preferring the row whose branch carries the ID
        // (as the board does).
        let rows = (snapshot.status?.builds ?? []).filter { !$0.merged }
        var live: [String: BuildRow] = [:]
        var liveOrder: [String] = []
        for row in rows where live[row.num] == nil {
            let same = rows.filter { $0.num == row.num }
            live[row.num] = same.first { $0.branch.contains(row.num) } ?? same[0]
            liveOrder.append(row.num)
        }
        let statusUnavailable = snapshot.status == nil && snapshot.statusError != nil
        let inPlan = Set(graph.builds.map(\.id))
        for num in liveOrder where !inPlan.contains(num) {
            let row = live[num]!
            graph.builds.append(Build(num, BuildSpec(title: row.title ?? (row.slug.isEmpty ? num : row.slug), lifecycle: .active)))
        }
        let cards = board.map { b in
            Dictionary(
                (b.needsYou.compactMap(\.card) + b.inProgress + b.claimed + b.team.compactMap(\.card)).map { ($0.id, $0) },
                uniquingKeysWith: { a, _ in a })
        }

        // Edges, by kind: dependencies, then orders.
        let ids = Set(graph.builds.map(\.id))
        var local: [String: [String]] = [:]
        var localAfter: [String: [String]] = [:]
        for b in graph.builds {
            for kind in [Link.Kind.dependsOn, .after] {
                var out: [String] = []
                for d in (kind == .dependsOn ? b.spec.dependsOn : b.spec.after) ?? [] {
                    var target = d
                    if let colon = d.firstIndex(of: ":") {
                        guard d[..<colon] == repoID else {
                            graph.otherRepo.append(.init(from: b.id, to: d, kind: kind))
                            continue
                        }
                        target = String(d[d.index(after: colon)...])
                    }
                    if ids.contains(target) {
                        if !out.contains(target) { out.append(target) }
                        graph.edges.append(.init(from: b.id, to: target, kind: kind))
                    } else {
                        graph.unknown.append(.init(from: b.id, to: d, kind: kind))
                    }
                }
                if kind == .dependsOn { local[b.id] = out } else { localAfter[b.id] = out }
            }
        }
        let order = graph.builds.map(\.id)
        // An order can deadlock as surely as a dependency, so cycles count both.
        let both = Dictionary(order.map { ($0, (local[$0] ?? []) + (localAfter[$0] ?? [])) }, uniquingKeysWith: { a, _ in a })
        graph.cycles = cycles(order, both)
        let inCycle = Dictionary(graph.cycles.flatMap { c in c.map { ($0, c) } }, uniquingKeysWith: { a, _ in a })
        var unlocks: [String: [String]] = [:]
        var followedBy: [String: [String]] = [:]
        for b in graph.builds {
            for d in local[b.id] ?? [] { unlocks[d, default: []].append(b.id) }
            for d in localAfter[b.id] ?? [] { followedBy[d, default: []].append(b.id) }
        }

        let lifecycle = Dictionary(graph.builds.map { ($0.id, $0.spec.lifecycle) }, uniquingKeysWith: { a, _ in a })
        func finished(_ id: String) -> Bool { live[id] == nil && (lifecycle[id]?.finished ?? false) }
        func where_(_ id: String) -> String {
            if live[id] != nil { return "\(id) is in progress" }
            switch lifecycle[id] ?? .planned {
            case .active: return "\(id) is marked in progress"
            case .next: return "\(id) is next"
            case .planned: return "\(id) is planned"
            case .backlog: return "\(id) is in the backlog"
            case .dropped: return "\(id) was dropped"
            case .done, .folded: return "\(id) is done"
            }
        }

        for i in graph.builds.indices {
            let b = graph.builds[i]
            let id = b.id
            let row = live[id]
            var status = BuildStatus(live: row != nil, inPlan: inPlan.contains(id), unlocks: unlocks[id] ?? [])
            status.followedBy = followedBy[id]
            if let row {
                status.state = row.state.isEmpty ? nil : row.state
                status.phase = (row.phases ?? []).first { $0.status == "active" && $0.skipped != true }?.name
                status.gatesWaiting = row.waitingGates.count
                if let card = cards?["\(snapshot.path)#\(id)"] { status.agents = card.agentCount }
                else if cards != nil { status.agents = 0 }
            }

            let deps = local[id] ?? []
            let blocking = deps.filter { !finished($0) }
            let unknownDeps = graph.unknown.filter { $0.from == id && $0.kind == .dependsOn }.map(\.to)
            let otherDeps = graph.otherRepo.filter { $0.from == id && $0.kind == .dependsOn }.map(\.to)
            // An order is kept once the build before is done, folded or dropped (dropping it
            // means there's nothing to wait for), and not live.
            let pendingOrder = (localAfter[id] ?? []).filter { live[$0] != nil || !(lifecycle[$0]?.closed ?? false) }
            let unknownOrder = graph.unknown.filter { $0.from == id && $0.kind == .after }.map(\.to)
            let otherOrder = graph.otherRepo.filter { $0.from == id && $0.kind == .after }.map(\.to)
            let l = b.spec.lifecycle
            let doneReason = deps.isEmpty ? "NoDependencies" : "DependenciesDone"
            let doneMessage = deps.isEmpty ? "nothing to wait for" : "\(list(deps)) \(deps.count == 1 ? "is" : "are") done"

            // Blocked: from the dependencies alone.
            let blocked: Condition
            if l.closed && row == nil {
                blocked = .init(type: "Blocked", status: .false, reason: "Lifecycle", message: l.rawValue)
            } else if !blocking.isEmpty {
                let dropped = blocking.contains { live[$0] == nil && lifecycle[$0] == .dropped }
                blocked = .init(type: "Blocked", status: .true, reason: dropped ? "DependencyDropped" : "DependsOn",
                    message: blocking.map(where_).joined(separator: ", "))
            } else if !unknownDeps.isEmpty {
                blocked = .init(type: "Blocked", status: .unknown, reason: "UnknownDependency",
                    message: "\(list(unknownDeps)) \(unknownDeps.count == 1 ? "isn't" : "aren't") in the plan")
            } else if !otherDeps.isEmpty {
                blocked = .init(type: "Blocked", status: .unknown, reason: "OtherRepo",
                    message: "\(list(otherDeps)) \(otherDeps.count == 1 ? "is" : "are") in another repo (not followed yet)")
            } else {
                blocked = .init(type: "Blocked", status: .false, reason: doneReason, message: doneMessage)
            }

            // Ready: in a fixed order, so the first reason that applies is the one given.
            let ready: Condition
            if l.closed && row == nil {
                let what = [Lifecycle.done: "done", .folded: "folded", .dropped: "dropped"][l]!
                ready = .init(type: "Ready", status: .false, reason: "Lifecycle", message: b.spec.note.map { "\(what): \($0)" } ?? what)
            } else if let row {
                ready = .init(type: "Ready", status: .false, reason: "Live",
                    message: row.started == false ? "claimed, not started"
                        : row.state.isEmpty ? "in progress" : "in progress: \(row.state)")
            } else if statusUnavailable {
                ready = .init(type: "Ready", status: .unknown, reason: "StatusUnavailable",
                    message: "status couldn't be read, so what's in progress isn't known")
            } else if l == .active {
                ready = .init(type: "Ready", status: .false, reason: "Lifecycle",
                    message: "marked in progress in the plan, but status doesn't report it")
            } else if l == .backlog {
                ready = .init(type: "Ready", status: .false, reason: "Lifecycle", message: "in the backlog: not yet placed")
            } else if let cycle = inCycle[id] {
                ready = .init(type: "Ready", status: .false, reason: "Cycle",
                    message: "in a cycle: " + (cycle + [cycle[0]]).joined(separator: " → "))
            } else if let hold = b.spec.hold {
                ready = .init(type: "Ready", status: .false, reason: "Held", message: "held: \(hold)")
            } else if case let missing = ReadyCriteria.missing(requires, b), !missing.isEmpty {
                ready = .init(type: "Ready", status: .false, reason: "NotRefined",
                    message: "not refined: " + missing.map { "no \($0)" }.joined(separator: ", "))
            } else if blocked.status == .true {
                ready = .init(type: "Ready", status: .false, reason: blocked.reason, message: "waits for \(list(blocking))")
            } else if !pendingOrder.isEmpty {
                ready = .init(type: "Ready", status: .false, reason: "Ordered",
                    message: "ordered after \(list(pendingOrder)): " + pendingOrder.map(where_).joined(separator: ", "))
            } else if blocked.status == .unknown {
                ready = .init(type: "Ready", status: .unknown, reason: blocked.reason, message: blocked.message)
            } else if !unknownOrder.isEmpty {
                ready = .init(type: "Ready", status: .unknown, reason: "UnknownOrder",
                    message: "ordered after \(list(unknownOrder)), which \(unknownOrder.count == 1 ? "isn't" : "aren't") in the plan")
            } else if !otherOrder.isEmpty {
                ready = .init(type: "Ready", status: .unknown, reason: "OtherRepo",
                    message: "ordered after \(list(otherOrder)) in another repo (not followed yet)")
            } else {
                ready = .init(type: "Ready", status: .true, reason: doneReason, message: doneMessage)
            }
            status.conditions = [ready, blocked]

            if let row {
                let waiting = row.waitingGates
                status.conditions.append(waiting.isEmpty
                    ? .init(type: "NeedsReview", status: .false, reason: "NoGateWaiting", message: "no gate waiting")
                    : .init(type: "NeedsReview", status: .true, reason: "GateWaiting",
                        message: waiting.map { "\($0.title) gate waiting" }.joined(separator: ", ")))
            }
            // Claims: a layer over Ready, never part of it. The source wins over the plan.
            if let row, row.started == false { status.started = false }
            var claim: Claim?
            if let e = claims?.entries[id] {
                if let by = e.by { claim = Claim(by: by, at: e.at, source: .claims) }
                if let p = b.spec.claimedBy, e.by.map({ Identity.person($0) }) != Identity.person(p) {
                    graph.claimConflicts.append(.init(build: id, plan: p, claims: e.by))
                }
            } else if let by = b.spec.claimedBy {
                claim = Claim(by: by, at: b.spec.claimedAt, source: .plan)
            } else if let by = row?.claimedBy {
                // Whoever cut the branch (its claim commit, or its first commit of its own).
                claim = Claim(by: by, at: row?.claimedAt.map { ISO8601DateFormatter().string(from: $0) }, source: .branch)
            }
            if claim != nil, l.closed, row == nil {
                if claims?.entries[id]?.by != nil { graph.claimsOnClosed += 1 }
                claim = nil
            }
            if var c = claim {
                c.mine = me?.matches(c.by) ?? false
                status.claim = c
            }

            // The swimlane: the first that applies.
            let stage: Stage
            if row == nil && l.finished {
                stage = .done
            } else if row == nil && l == .dropped {
                stage = .dropped
            } else if let row, !row.waitingGates.isEmpty {
                stage = .inReview
            } else if row?.started == false || (row == nil && ready.status == .true && claim != nil) {
                stage = .claimed
            } else if row != nil {
                stage = .inProgress
            } else if ready.status == .true {
                stage = .ready
            } else if l == .backlog {
                stage = .backlog
            } else {
                stage = .planned
            }
            status.stage = stage
            // Taken on, not started: what can go stale. A build claimed before it's ready is
            // waiting on the plan, not on its claimant.
            if stage == .claimed {
                // An empty branch's last commit is main's, not the claim's: only `at` dates it.
                let since = claim?.at.flatMap(LooseDate.parse)
                graph.unstarted.append(.init(build: id, claim: status.claim, since: since, branch: row?.branch))
            }
            graph.builds[i].status = status
            graph.builds[i].metadata.namespace = repoID
            if let a = plan?.annotations, inPlan.contains(id) {
                graph.builds[i].metadata.annotations = (b.metadata.annotations ?? [:]).merging(a) { _, new in new }
            }
        }
        if let claims {
            let ids = Set(graph.builds.map(\.id))
            graph.claimsNotInPlan = claims.entries.values.filter { !ids.contains($0.build) && $0.by != nil }
                .sorted { $0.line < $1.line }.map(\.build)
        }
        return graph
    }

    /// "012", "012 and 014", "012, 014 and 016".
    static func list(_ ids: [String]) -> String {
        guard ids.count > 1 else { return ids.first ?? "" }
        return ids.dropLast().joined(separator: ", ") + " and " + ids.last!
    }

    /// Strongly connected components with more than one member, or a build that depends on
    /// itself (Tarjan's algorithm). Each cycle and the list are in plan order.
    static func cycles(_ order: [String], _ edges: [String: [String]]) -> [[String]] {
        var index: [String: Int] = [:]
        var low: [String: Int] = [:]
        var onStack = Set<String>()
        var stack: [String] = []
        var next = 0
        var out: [[String]] = []
        let position = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })

        func visit(_ v: String) {
            index[v] = next
            low[v] = next
            next += 1
            stack.append(v)
            onStack.insert(v)
            for w in edges[v] ?? [] {
                if index[w] == nil {
                    visit(w)
                    low[v] = min(low[v]!, low[w]!)
                } else if onStack.contains(w) {
                    low[v] = min(low[v]!, index[w]!)
                }
            }
            if low[v] == index[v] {
                var component: [String] = []
                while let w = stack.popLast() {
                    onStack.remove(w)
                    component.append(w)
                    if w == v { break }
                }
                if component.count > 1 || (edges[v] ?? []).contains(v) {
                    out.append(component.sorted { position[$0, default: 0] < position[$1, default: 0] })
                }
            }
        }
        for v in order where index[v] == nil { visit(v) }
        return out.sorted { position[$0[0], default: 0] < position[$1[0], default: 0] }
    }
}
