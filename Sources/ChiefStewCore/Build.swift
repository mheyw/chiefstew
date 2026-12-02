import Foundation

// The plan model (contract § 4d): KRM-shaped `Build` objects. `spec` is what the plan's author
// wrote; `status` is what Chief Stew computed (`BuildGraph`), never written back. Decoding is per
// line or per item: a bad one is skipped with its reason, never fatal.

/// Where a build stands, as its author wrote it. The same words as a roadmap row's status.
public enum Lifecycle: String, Sendable, Equatable, Codable, CaseIterable {
    case planned, next, active, done, folded, dropped
    /// Planned but not yet placed: never `Ready`, and listed apart (`chiefstew ready --backlog`)
    /// so it can be triaged in bulk.
    case backlog

    init(_ status: RowStatus) { self = Lifecycle(rawValue: status.rawValue) ?? .planned }

    /// Done or folded into another build: what a dependency needs to be.
    public var finished: Bool { self == .done || self == .folded }
    /// Finished or dropped: nothing left to pick up.
    public var closed: Bool { finished || self == .dropped }
}

public struct ObjectMeta: Sendable, Equatable, Codable {
    /// The build's ID, joined to status `num`.
    public var name: String
    /// The repo's `id`, set on every item `chiefstew plan` and `chiefstew ready` print.
    public var namespace: String?
    public var labels: [String: String]?
    public var annotations: [String: String]?

    public init(name: String, namespace: String? = nil, labels: [String: String]? = nil, annotations: [String: String]? = nil) {
        self.name = name
        self.namespace = namespace
        self.labels = labels
        self.annotations = annotations
    }
}

public struct BuildSpec: Sendable, Equatable, Codable {
    public var title: String
    public var summary: String?
    public var lifecycle: Lifecycle
    public var note: String?
    /// ISO 8601 or `YYYY-MM-DD`, as written.
    public var doneAt: String?
    public var group: String?
    /// IDs in this repo; `other-id:012` names a build in another repo (not followed in v1).
    public var dependsOn: [String]?
    /// An order, not a dependency: builds this one should start after, though nothing in it
    /// needs them. A build ordered after an unfinished one isn't `Ready` (reason `Ordered`), but
    /// isn't `Blocked` either.
    public var after: [String]?
    /// A hold: why this build shouldn't start yet, for a reason that isn't another build (a
    /// trigger outside the plan, someone else's build). A held build isn't `Ready` (reason
    /// `Held`), but isn't `Blocked` either.
    public var hold: String?
    /// Who has taken the build on, as the plan says (a name, a login or an email). A claims
    /// source (`claims` in `.chiefstew.json`) wins over it. Claims never change `Ready`.
    public var claimedBy: String?
    /// When it was claimed: ISO 8601 or `YYYY-MM-DD`, as written.
    public var claimedAt: String?
    /// Priority: lower goes first. Equal ranks are interchangeable on purpose; no rank means not
    /// yet triaged. `chiefstew ready` sorts by it (from v0.2.23).
    public var rank: Double?

    public init(
        title: String, summary: String? = nil, lifecycle: Lifecycle = .planned, note: String? = nil,
        doneAt: String? = nil, group: String? = nil, dependsOn: [String]? = nil, after: [String]? = nil,
        hold: String? = nil, claimedBy: String? = nil, claimedAt: String? = nil
    ) {
        self.title = title
        self.summary = summary
        self.lifecycle = lifecycle
        self.note = note
        self.doneAt = doneAt
        self.group = group
        self.dependsOn = dependsOn
        self.after = after
        self.hold = hold
        self.claimedBy = claimedBy
        self.claimedAt = claimedAt
    }
}

/// Who has a build, resolved from the plan and the claims source (contract § 4d). A layer over
/// `Ready`, never part of it.
public struct Claim: Sendable, Equatable, Codable {
    /// Where the claim came from, in the order they win: a claims source, the plan, the branch
    /// (who cut it, from status `claimedBy`).
    public enum Source: String, Sendable, Equatable, Codable { case claims, plan, branch }

    /// As written.
    public var by: String
    /// As written; nil when the source didn't say.
    public var at: String?
    public var source: Source
    /// `by` names this clone's git user or one of their aliases.
    public var mine: Bool

    public init(by: String, at: String? = nil, source: Source, mine: Bool = false) {
        self.by = by
        self.at = at
        self.source = source
        self.mine = mine
    }
}

/// A KRM condition: `Ready`, `Blocked`, `NeedsReview`.
public struct Condition: Sendable, Equatable, Codable {
    public enum State: String, Sendable, Equatable, Codable {
        case `true` = "True", `false` = "False", unknown = "Unknown"
    }

    public var type: String
    public var status: State
    /// CamelCase, e.g. `DependsOn`.
    public var reason: String
    public var message: String
    /// When Chief Stew saw the change. Left out until something records transitions.
    public var lastTransitionTime: String?

    public init(type: String, status: State, reason: String, message: String) {
        self.type = type
        self.status = status
        self.reason = reason
        self.message = message
    }
}

/// A build's swimlane: where it is between being written down and being done. The first that
/// applies, in this order: done, dropped, inReview, claimed, inProgress, ready, backlog, planned.
public enum Stage: String, Sendable, Equatable, Codable, CaseIterable {
    /// Done or folded, and not live.
    case done
    /// Dropped, and not live.
    case dropped
    /// Live, with a gate waiting.
    case inReview
    /// Taken on but not started: live with nothing of its own yet, or `Ready` and claimed.
    case claimed
    /// Live, with work on it.
    case inProgress
    /// `Ready`, and nobody has it.
    case ready
    /// In the backlog: not yet placed.
    case backlog
    /// Everything else: written down, not ready yet.
    case planned

    /// For people: `in progress`.
    public var words: String {
        switch self {
        case .inReview: "in review"
        case .inProgress: "in progress"
        default: rawValue
        }
    }
}

/// What Chief Stew computed about a build: never written by a plan's author.
public struct BuildStatus: Sendable, Equatable, Codable {
    /// Status (contract § 4) reports it: it's in flight, whatever the plan says.
    public var live: Bool
    /// False for a live build the plan doesn't list.
    public var inPlan: Bool
    public var state: String?
    /// The active phase's name.
    public var phase: String?
    public var gatesWaiting: Int?
    /// Agent sessions Chief Stew has seen on the build (from events). Left out when Chief Stew
    /// isn't installed, rather than claiming none.
    public var agents: Int?
    /// Builds that depend on this one, in plan order.
    public var unlocks: [String]
    /// Builds ordered after this one (`spec.after` read backwards), in plan order. Left out
    /// when there are none.
    public var followedBy: [String]?
    /// Who has the build, when someone does (from v0.2.22).
    public var claim: Claim?
    /// `false` for a live build whose branch has nothing of its own yet: claimed, not started.
    /// Left out otherwise (from v0.2.22).
    public var started: Bool?
    /// The build's swimlane, computed from everything above (from v0.2.22).
    public var stage: Stage?
    public var conditions: [Condition]

    public init(live: Bool = false, inPlan: Bool = true, unlocks: [String] = [], conditions: [Condition] = []) {
        self.live = live
        self.inPlan = inPlan
        self.unlocks = unlocks
        self.conditions = conditions
    }

    public func condition(_ type: String) -> Condition? { conditions.first { $0.type == type } }
}

public struct Build: Sendable, Equatable, Codable {
    public static let apiVersion = "chiefstew/v1"

    public var apiVersion: String = Build.apiVersion
    public var kind: String = "Build"
    public var metadata: ObjectMeta
    public var spec: BuildSpec
    public var status: BuildStatus?

    public var id: String { metadata.name }

    public init(_ name: String, _ spec: BuildSpec, labels: [String: String]? = nil) {
        metadata = ObjectMeta(name: name, labels: labels)
        self.spec = spec
    }

    /// A parsed object, or why it was skipped, plus anything worth saying about it.
    public struct Parsed: Sendable, Equatable {
        public var build: Build?
        public var problem: String?
        public var warnings: [String] = []
    }

    /// Reads one object. Any `status` on it is ignored: status is computed, never read.
    public static func parse(_ any: Any) -> Parsed {
        guard let o = any as? [String: Any] else { return .init(problem: "not a JSON object") }
        let api = o["apiVersion"] as? String
        let kind = o["kind"] as? String
        guard api == apiVersion, kind == "Build" else {
            return .init(problem: "apiVersion \(api.map { "\"\($0)\"" } ?? "missing"), kind \(kind.map { "\"\($0)\"" } ?? "missing"): only \(apiVersion) Build is read")
        }
        guard let meta = o["metadata"] as? [String: Any] else { return .init(problem: "metadata is required") }
        guard let name = meta["name"] as? String else { return .init(problem: "metadata.name is required, as a string (\"012\", not 12)") }
        guard RoadmapParser.matches(RoadmapParser.idPattern, name) else {
            return .init(problem: "metadata.name \"\(name)\" isn't an ID (letters, digits, . _ -, starting with a letter or digit)")
        }
        guard let s = o["spec"] as? [String: Any] else { return .init(problem: "\(name): spec is required") }
        guard let title = s["title"] as? String, !title.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .init(problem: "\(name): spec.title is required")
        }
        var warnings: [String] = []
        func strings(_ value: Any?, _ path: String) -> [String: String]? {
            guard let value else { return nil }
            guard let d = value as? [String: Any] else {
                warnings.append("\(path) must be an object of strings; ignored")
                return nil
            }
            var out: [String: String] = [:]
            for (k, v) in d {
                if let v = v as? String { out[k] = v } else { warnings.append("\(path).\(k) must be a string; ignored") }
            }
            return out.isEmpty ? nil : out
        }
        func text(_ key: String) -> String? {
            guard let v = s[key] else { return nil }
            guard let t = v as? String else {
                warnings.append("spec.\(key) must be a string; ignored")
                return nil
            }
            return t.isEmpty ? nil : t
        }
        var spec = BuildSpec(title: title, summary: text("summary"), note: text("note"), doneAt: text("doneAt"), group: text("group"))
        spec.hold = text("hold").flatMap(holdReason)
        spec.claimedBy = text("claimedBy").flatMap(holdReason)
        spec.claimedAt = text("claimedAt")
        if let r = s["rank"] {
            if let n = r as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite {
                spec.rank = n.doubleValue
            } else {
                warnings.append("spec.rank must be a number (lower goes first); ignored")
            }
        }
        if let d = spec.claimedAt, LooseDate.parse(d) == nil {
            warnings.append("spec.claimedAt \"\(d)\" isn't ISO 8601 or YYYY-MM-DD")
        }
        if let raw = s["lifecycle"] {
            if let l = (raw as? String).flatMap(Lifecycle.init(rawValue:)) {
                spec.lifecycle = l
            } else {
                warnings.append("spec.lifecycle \(raw) isn't one of \(Lifecycle.allCases.map(\.rawValue).joined(separator: ", ")); read as planned")
            }
        }
        if let d = spec.doneAt, LooseDate.parse(d) == nil {
            warnings.append("spec.doneAt \"\(d)\" isn't ISO 8601 or YYYY-MM-DD")
        }
        for key in ["dependsOn", "after"] {
            guard let value = s[key] else { continue }
            guard let list = value as? [Any] else {
                return .init(problem: "\(name): spec.\(key) must be a list of IDs")
            }
            var out: [String] = []
            for d in list {
                guard let id = d as? String, isDependency(id) else {
                    warnings.append("spec.\(key) entry \(d) isn't an ID or other-id:ID; ignored")
                    continue
                }
                if !out.contains(id) { out.append(id) }
            }
            if key == "dependsOn" { spec.dependsOn = out.isEmpty ? nil : out } else { spec.after = out.isEmpty ? nil : out }
        }
        // A dependency already orders: the same ID in both is only a dependency.
        if let deps = spec.dependsOn, let after = spec.after {
            let rest = after.filter { !deps.contains($0) }
            spec.after = rest.isEmpty ? nil : rest
        }
        var build = Build(name, spec)
        build.metadata.labels = strings(meta["labels"], "metadata.labels")
        build.metadata.annotations = strings(meta["annotations"], "metadata.annotations")
        let known: Set<String> = ["title", "summary", "lifecycle", "note", "doneAt", "group", "dependsOn", "after", "hold", "claimedBy", "claimedAt", "rank"]
        for key in s.keys.sorted() where !known.contains(key) {
            warnings.append("spec.\(key) isn't a key this copy knows; ignored")
        }
        return .init(build: build, warnings: warnings)
    }

    /// `012`, or `other-id:012` for a build in another repo.
    /// A hold's reason, or nil when the text says nothing: blank, or only marks such as `—` or
    /// `-` (how tables write an empty cell), so a placeholder never holds a build.
    public static func holdReason(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.contains(where: { $0.isLetter || $0.isNumber }) ? t : nil
    }

    static func isDependency(_ s: String) -> Bool {
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return false }
        return parts.allSatisfy { RoadmapParser.matches(RoadmapParser.idPattern, String($0)) }
    }
}

/// The plan command's output, and what `chiefstew plan` and `chiefstew ready` print.
public struct BuildList: Sendable, Equatable, Codable {
    public struct Meta: Sendable, Equatable, Codable {
        public var generatedAt: String?
        public var annotations: [String: String]?
    }

    public var apiVersion: String = Build.apiVersion
    public var kind: String = "BuildList"
    public var metadata: Meta
    public var items: [Build]

    public init(items: [Build], generatedAt: Date? = nil) {
        self.items = items
        metadata = Meta(generatedAt: generatedAt.map { ISO8601DateFormatter().string(from: $0) })
    }

    /// Contract JSON: keys sorted, nothing left out of the shape but empty optionals.
    public func json() -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// A plan command's output. The list itself must be a `chiefstew/v1` `BuildList`; each item
    /// that isn't a valid `Build` is skipped with its reason (`line` is its 1-based position).
    public static func parse(_ data: Data) -> Result<(builds: [(Int, Build.Parsed)], count: Int), RoadmapProblem> {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(.init(message: "the plan command didn't print a JSON object", hint: "It must print a chiefstew/v1 BuildList (contract § 4d)."))
        }
        guard o["apiVersion"] as? String == Build.apiVersion, o["kind"] as? String == "BuildList" else {
            return .failure(.init(message: "the plan command printed something other than a \(Build.apiVersion) BuildList", hint: "Set \"apiVersion\": \"\(Build.apiVersion)\" and \"kind\": \"BuildList\" (contract § 4d)."))
        }
        guard let items = o["items"] as? [Any] else {
            return .failure(.init(message: "the plan command's BuildList has no items list", hint: nil))
        }
        return .success((items.enumerated().map { ($0.offset + 1, Build.parse($0.element)) }, items.count))
    }
}
