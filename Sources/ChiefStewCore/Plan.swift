import Foundation

// A repo's plan (contract § 4d, docs/workflow.md § Plan): `Build` objects from a plan file
// (JSONL, read from git), a plan command (argv printing a `BuildList`), or the markdown roadmap.

/// The top-level `"plan"` of `.chiefstew.json`: a file or a command.
public enum PlanSpec: Sendable, Equatable {
    case file(String)
    case command([String])

    /// Parses `plan`, reporting every problem with its path. Unknown keys are warnings.
    public static func parse(_ any: Any) -> Result<(spec: PlanSpec, warnings: [WorkflowSpec.Problem]), WorkflowSpec.Problems> {
        func failure(_ path: String, _ message: String) -> Result<(spec: PlanSpec, warnings: [WorkflowSpec.Problem]), WorkflowSpec.Problems> {
            .failure(.init(list: [.init(path: path, message: message)]))
        }
        guard let o = any as? [String: Any] else {
            return failure("plan", "must be an object: { \"file\": \"docs/plan.jsonl\" } or { \"command\": [\"./scripts/plan.sh\"] }")
        }
        let known: Set<String> = ["file", "command"]
        let warnings = o.keys.sorted().filter { !known.contains($0) }
            .map { WorkflowSpec.Problem(path: "plan.\($0)", message: WorkflowSpec.unknownKey(known)) }
        switch (o["file"], o["command"]) {
        case (.some, .some): return failure("plan", "use either \"file\" or \"command\", not both")
        case (nil, nil): return failure("plan", "needs \"file\" (a JSONL file in the repo) or \"command\" (an argv list)")
        case (let f?, nil):
            guard let file = f as? String, !file.isEmpty, !file.hasPrefix("/"), !file.contains("..") else {
                return failure("plan.file", "a path relative to the repo root is required")
            }
            return .success((.file(file), warnings))
        case (nil, let c?):
            guard let argv = c as? [String], !argv.isEmpty, !argv[0].isEmpty else {
                return failure("plan.command", "must be a non-empty array of strings")
            }
            return .success((.command(argv), warnings))
        }
    }
}

/// A repo's plan as read: builds in the source's order, and everything not read and why.
public struct Plan: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        case file(String)
        case command([String])
        /// The markdown roadmap (contract § 4c), its rows read as builds.
        case roadmap(String)

        public var description: String {
            switch self {
            case .file(let f): f
            case .command(let argv): RepoConfig.display(argv)
            case .roadmap(let f): "the roadmap, \(f)"
            }
        }
    }

    /// Something said about one line of a plan file, one item of a command's list, or one row.
    public struct Note: Sendable, Equatable {
        /// The 1-based line (file, roadmap) or item (command).
        public var line: Int
        public var message: String
    }

    public var source: Source
    public var builds: [Build] = []
    /// Where each build is, by ID: its line in the file or roadmap, or its item in the list.
    public var lines: [String: Int] = [:]
    /// The roadmap archive file a build is in, by ID; absent for the roadmap file itself.
    public var files: [String: String] = [:]
    /// Lines or items that weren't read, and why.
    public var skipped: [Note] = []
    /// Read, with something worth fixing (an unknown lifecycle, an unknown key).
    public var warnings: [Note] = []
    /// An ID seen again: the first wins.
    public var duplicates: [Roadmap.Duplicate] = []
    /// From the roadmap: the dependencies each build got from `depends.match` (prose), so
    /// `check` can tell those from a `depends` column.
    public var fromProse: [String: [String]] = [:]
    /// The roadmap it came from, when it did.
    public var roadmap: Roadmap?

    /// Where a file plan was read from in git.
    public var ref = ""
    public var commit = ""
    public var blob = ""
    public var bytes = 0
    public var fromOrigin = false
    public var fetchedAt: Date?

    public init(source: Source) { self.source = source }

    /// The revision a file plan was read at, as `metadata.annotations` (contract § 4d).
    public var annotations: [String: String]? {
        guard case .file = source, !blob.isEmpty, ref != RoadmapReader.worktreeRef else { return nil }
        return ["chiefstew/ref": ref, "chiefstew/commit": commit, "chiefstew/blob": blob]
    }

    mutating func add(_ parsed: Build.Parsed, line: Int) {
        for w in parsed.warnings { warnings.append(.init(line: line, message: w)) }
        guard let build = parsed.build else {
            skipped.append(.init(line: line, message: parsed.problem ?? "not a Build"))
            return
        }
        if let first = lines[build.id] {
            duplicates.append(.init(num: build.id, line: line, firstLine: first))
            return
        }
        lines[build.id] = line
        builds.append(build)
    }
}

public enum PlanParser {
    /// A plan file: one `Build` per line. Blank lines are fine; anything else that isn't a
    /// `chiefstew/v1` `Build` is skipped with its reason.
    public static func jsonl(_ text: String) -> Plan {
        var plan = Plan(source: .file(""))
        for (i, raw) in text.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            guard let any = try? JSONSerialization.jsonObject(with: Data(line.utf8), options: [.fragmentsAllowed]) else {
                plan.skipped.append(.init(line: i + 1, message: "not JSON"))
                continue
            }
            plan.add(Build.parse(any), line: i + 1)
        }
        return plan
    }

    /// A roadmap's numbered rows as builds. Unnumbered rows aren't builds (`check` lists them).
    public static func builds(from roadmap: Roadmap) -> Plan {
        var plan = Plan(source: .roadmap(roadmap.file))
        plan.roadmap = roadmap
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = .current
        day.dateFormat = "yyyy-MM-dd"
        let numbered = Set(roadmap.rows.compactMap(\.num))
        for group in roadmap.groups {
            for row in group.rows {
                guard let num = row.num else { continue }
                var deps = row.depends
                for d in (roadmap.links[num] ?? []) + row.statusDepends where !deps.contains(d) { deps.append(d) }
                // A word with no digit is only an ID if it's a build's ("replaced by 013" isn't
                // two links), so prose in a cell can't invent dependencies.
                deps = deps.filter { Build.isDependency($0) && ($0.contains(where: \.isNumber) || $0.contains(":") || numbered.contains($0)) }
                // An order that's also a dependency is only a dependency; a build isn't after itself.
                var after: [String] = []
                for a in row.after + (roadmap.afterLinks[num] ?? [])
                where Build.isDependency(a) && !deps.contains(a) && a != num && !after.contains(a) { after.append(a) }
                var spec = BuildSpec(
                    title: row.name.isEmpty ? num : row.name, summary: row.summary.isEmpty ? nil : row.summary,
                    lifecycle: Lifecycle(row.status), note: row.text.isEmpty ? nil : row.text,
                    doneAt: row.date.map(day.string(from:)), group: group.name.isEmpty ? nil : group.name,
                    dependsOn: deps.isEmpty ? nil : deps, after: after.isEmpty ? nil : after,
                    hold: Build.holdReason([row.hold, roadmap.holds[num] ?? ""].filter { !$0.isEmpty }.joined(separator: "; ")),
                    claimedBy: row.claimedBy.isEmpty ? roadmap.claimedBy[num] : row.claimedBy,
                    claimedAt: row.claimedAt ?? roadmap.claimedAt[num])
                spec.rank = row.rank ?? roadmap.ranks[num]
                plan.lines[num] = row.line
                if let f = row.file { plan.files[num] = f }
                plan.builds.append(Build(num, spec, labels: row.labels.isEmpty ? nil : row.labels))
                if !row.statusDepends.isEmpty { plan.fromProse[num] = row.statusDepends }
            }
        }
        // The roadmap reader already kept the first of each duplicate.
        plan.duplicates = roadmap.duplicates
        return plan
    }
}

public enum PlanReader {
    /// Whether the repo has a plan to read: `plan`, else a `roadmap`.
    public static func configured(_ config: RepoConfig) -> Bool {
        config.plan != nil || config.planProblem != nil || config.roadmap != nil || config.roadmapProblem != nil
    }

    /// Reads the repo's plan: from `plan` when set (it wins over `roadmap`), else from the
    /// roadmap's rows. Nil when the repo has neither. A plan command is run blocking, through
    /// `client` (its PATH, environment and status timeout); call this off the main thread.
    public static func read(repo: String, config: RepoConfig, client: StatusClient) -> Result<Plan, RoadmapProblem>? {
        if let p = config.planProblem { return .failure(.init(message: p, hint: "Fix \"plan\" in .chiefstew.json (docs/workflow.md § Plan).")) }
        switch config.plan {
        case .file(let file)?: return readFile(repo: repo, file: file, worktree: config.fromWorktree)
        case .command(let argv)?: return runCommand(repo: repo, argv: argv, client: client)
        case nil: break
        }
        if let p = config.roadmapProblem { return .failure(.init(message: p, hint: nil)) }
        guard let spec = config.roadmap else { return nil }
        return RoadmapReader.read(repo: repo, spec: spec).map(PlanParser.builds(from:))
    }

    /// A plan file, read from git on the roadmap's branch (contract § 4c), 256 KB at most.
    public static func readFile(repo: String, file: String, worktree: Bool = false) -> Result<Plan, RoadmapProblem> {
        gitText(repo: repo, file: file, worktree: worktree, what: "The plan").map { t in
            var plan = PlanParser.jsonl(t.text)
            plan.source = .file(file)
            plan.ref = t.ref
            plan.commit = t.commit
            plan.blob = t.blob
            plan.bytes = t.bytes
            plan.fromOrigin = t.fromOrigin
            plan.fetchedAt = t.fetchedAt
            return plan
        }
    }

    /// One file is read, so splitting doesn't help; moving finished entries out does.
    static let tooBigHint = "Move finished entries to a file the config doesn't read, and remove every link to them in what's left: a link to a build that isn't listed reads as unknown, and blocks a build still to do."

    /// A file's text as committed on the roadmap's branch (contract § 4c), or on disk with
    /// `worktree`; 256 KB at most. `what` names it in a hint ("The plan").
    static func gitText(repo: String, file: String, worktree: Bool, what: String) -> Result<(text: String, ref: String, commit: String, blob: String, bytes: Int, fromOrigin: Bool, fetchedAt: Date?), RoadmapProblem> {
        if worktree {
            return RoadmapReader.worktreeText(repo: repo, file: file, limit: WorkflowEngine.maxFile, hint: tooBigHint).map { t in
                (t.text, RoadmapReader.worktreeRef, "", t.blob, t.bytes, false, nil)
            }
        }
        let git = GitReader(repo: PathMatch.normalize(repo))
        guard let (ref, fromOrigin) = RoadmapReader.ref(git) else {
            return .failure(.init(
                message: "no default branch to read \(file) from",
                hint: "\(what) is read from main (or master, or origin's default branch), and this repo has none."))
        }
        guard let blob = git.run(["rev-parse", "--verify", "--quiet", "\(ref):\(file)"])?
            .trimmingCharacters(in: .whitespacesAndNewlines), !blob.isEmpty
        else {
            return .failure(.init(
                message: "\(file) isn't on \(ref)",
                hint: "\(what) is read from \(ref) in git, so it must be committed there. Check the path in .chiefstew.json."))
        }
        let bytes = git.run(["cat-file", "-s", blob]).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        guard bytes <= WorkflowEngine.maxFile else {
            return .failure(RoadmapReader.tooBig(file, bytes, limit: WorkflowEngine.maxFile, hint: tooBigHint))
        }
        guard let text = git.run(["cat-file", "blob", blob]) else {
            return .failure(.init(message: "couldn't read \(file) from \(ref)", hint: nil))
        }
        let commit = git.run(["rev-parse", "--verify", "--quiet", "\(ref)^{commit}"])?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .success((text, ref, commit, blob, bytes, fromOrigin, fromOrigin ? git.fetchedAt() : nil))
    }

    /// The blob ID of a plan file: what a caller keys a re-read on.
    public static func fileBlob(repo: String, file: String) -> String? {
        let git = GitReader(repo: PathMatch.normalize(repo))
        guard let (ref, _) = RoadmapReader.ref(git) else { return nil }
        return git.run(["rev-parse", "--verify", "--quiet", "\(ref):\(file)"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A plan command (contract § 6: read-only, the status environment and timeout).
    public static func runCommand(repo: String, argv: [String], client: StatusClient) -> Result<Plan, RoadmapProblem> {
        switch client.output(repo: repo, argv: argv, timeout: client.statusTimeout) {
        case .failure(let e): return .failure(.init(message: e.description, hint: "The plan command must print a chiefstew/v1 BuildList (contract § 4d)."))
        case .success(let text):
            switch BuildList.parse(Data(text.utf8)) {
            case .failure(let p): return .failure(p)
            case .success(let list):
                var plan = Plan(source: .command(argv))
                for (n, parsed) in list.builds { plan.add(parsed, line: n) }
                return .success(plan)
            }
        }
    }
}
