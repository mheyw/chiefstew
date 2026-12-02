import Foundation

/// How Chief Stew reads a repo's build status (docs/event-contract.md § 4a).
///
/// 0. `.chiefstew.json` (JSON5) with a `"workflow"`: a description the built-in engine turns
///    into status. Nothing from the repo runs (docs/workflow.md).
/// 1. `.chiefstew.json` with a `"status"` command (argv) that prints contract JSON, and
///    optionally a `"sweep"` command: the escape hatch for processes a description can't express.
/// 2. No `.chiefstew.json`: Chief Stew shows the repo's agents only.
public struct RepoConfig: Sendable, Equatable {
    public enum Source: String, Sendable, Equatable {
        case workflow = ".chiefstew.json (workflow)"
        case file = ".chiefstew.json"
        case none = "agents only"
    }

    public var name: String?
    public var status: [String]?
    public var sweep: [String]?
    public var workflow: WorkflowSpec?
    public var source: Source
    /// The plan around the builds (contract § 4c). Optional, and next to any source.
    public var roadmap: RoadmapSpec?
    /// A broken `roadmap` is reported on its own: it never stops status.
    public var roadmapProblem: String?
    /// The plan (contract § 4d): a plan file or command. It wins over `roadmap` as the source
    /// of `Build` objects.
    public var plan: PlanSpec?
    /// A broken `plan` is reported on its own, like `roadmapProblem`.
    public var planProblem: String?
    /// Who has taken builds on (contract § 4d, from v0.2.22): a claims file or command.
    public var claims: ClaimsSpec?
    /// A broken `claims` is reported on its own, like `planProblem`.
    public var claimsProblem: String?
    /// The repo's definition of ready (contract § 4d, from v0.2.22): fields a build must have,
    /// beyond what the plan's links say, before it's `Ready`. Criteria this copy doesn't know are
    /// dropped (and reported), so a newer one never holds every build back.
    public var readyRequires: [String] = []
    /// The repo's stable `id` as written (a slug such as `my-app`); see `repoID(repo:)`.
    public var id: String?
    /// Top-level keys Chief Stew doesn't know (a misspelt `roadmp`, say), for `chiefstew check`.
    public var unknownKeys: [String] = []
    /// Keys inside `workflow` and `roadmap` this copy doesn't know: ignored, and reported by
    /// `chiefstew check`. A description that uses a newer copy's keys still works here.
    public var warnings: [WorkflowSpec.Problem] {
        (workflow?.warnings ?? []) + (roadmap?.warnings ?? []) + planWarnings
    }
    var planWarnings: [WorkflowSpec.Problem] = []
    /// Read the roadmap and plan file from the working tree (the CLI's `--worktree`), not the
    /// default branch. Never set from the file.
    public var fromWorktree = false {
        didSet {
            roadmap?.fromWorktree = fromWorktree
            claims?.fromWorktree = fromWorktree
        }
    }

    /// The repo's stable ID (contract § 4a): `id`, else the repo folder's name.
    public func repoID(repo: String) -> String {
        id ?? URL(fileURLWithPath: repo).lastPathComponent
    }

    public static let fileName = ".chiefstew.json"
    static let knownKeys: Set<String> = ["v", "name", "id", "status", "sweep", "workflow", "roadmap", "plan", "claims", "ready"]

    public init(name: String? = nil, status: [String]?, sweep: [String]?, source: Source) {
        self.name = name
        self.status = status
        self.sweep = sweep
        self.source = source
    }

    /// Reads the repo's config. A broken `.chiefstew.json` is an error, not a silent fallback.
    /// - Parameter file: read this config instead of the repo's own (`chiefstew check --workflow`).
    public static func load(repo: String, file override: String? = nil) -> Result<RepoConfig, StatusError> {
        let fm = FileManager.default
        let file = override ?? (repo as NSString).appendingPathComponent(fileName)
        if override != nil, !fm.fileExists(atPath: file) { return .failure(.badConfig(file, "not found")) }
        if fm.fileExists(atPath: file) {
            guard let data = fm.contents(atPath: file), data.count < 64 * 1024,
                let json = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])
                    as? [String: Any]
            else { return .failure(.badConfig(file, "not a JSON (or JSON5) object")) }
            if let v = json["v"] as? Int, v != 1 {
                return .failure(.badConfig(file, "unsupported v \(v)"))
            }
            func command(_ key: String) -> Result<[String]?, StatusError> {
                guard let value = json[key], !(value is NSNull) else { return .success(nil) }
                guard let argv = value as? [String], !argv.isEmpty, !argv[0].isEmpty else {
                    return .failure(.badConfig(file, "\"\(key)\" must be a non-empty array of strings"))
                }
                return .success(argv)
            }
            let status: [String]?
            let sweep: [String]?
            switch (command("status"), command("sweep")) {
            case (.failure(let e), _), (_, .failure(let e)): return .failure(e)
            case (.success(let s), .success(let w)): (status, sweep) = (s, w)
            }
            var c = RepoConfig(name: json["name"] as? String, status: status, sweep: sweep, source: .file)
            if let w = json["workflow"] {
                if status != nil {
                    return .failure(.badConfig(file, "use either \"workflow\" or \"status\", not both"))
                }
                switch WorkflowSpec.parse(w) {
                case .failure(let problems): return .failure(.badConfig(file, problems.description))
                case .success(let spec):
                    c.source = .workflow
                    c.workflow = spec
                }
            }
            if let r = json["roadmap"] {
                switch RoadmapSpec.parse(r) {
                case .success(let spec): c.roadmap = spec
                case .failure(let problems): c.roadmapProblem = problems.description
                }
            }
            if let p = json["plan"] {
                switch PlanSpec.parse(p) {
                case .success(let r):
                    c.plan = r.spec
                    c.planWarnings = r.warnings
                case .failure(let problems): c.planProblem = problems.description
                }
            }
            if let x = json["claims"] {
                switch ClaimsSpec.parse(x) {
                case .success(let r):
                    c.claims = r.spec
                    c.planWarnings += r.warnings
                case .failure(let problems): c.claimsProblem = problems.description
                }
            }
            if let r = json["ready"] {
                let parsed = ReadyCriteria.parse(r)
                c.readyRequires = parsed.requires
                c.planWarnings += parsed.warnings
            }
            // Like `plan`, a bad `id` never fails the load: older copies ignore the key.
            if let id = json["id"] {
                if let id = id as? String, RoadmapParser.matches(RoadmapParser.idPattern, id), !id.contains(":") {
                    c.id = id
                } else {
                    c.planWarnings.append(.init(path: "id", message: "must be a slug such as \"my-app\" (letters, digits, . _ -); the folder's name is used instead"))
                }
            }
            c.unknownKeys = json.keys.filter { !knownKeys.contains($0) }.sorted()
            return .success(c)
        }
        return .success(RepoConfig(status: nil, sweep: nil, source: .none))
    }

    /// Shell-style display of a command, for the UI and error messages.
    public static func display(_ argv: [String]) -> String {
        argv.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " ")
    }
}
