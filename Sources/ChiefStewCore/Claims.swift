import Foundation

// Claims (contract § 4d, from v0.2.22): who has taken a build on. A layer over the plan: `Ready`
// stays the same for everyone, and `chiefstew ready` uses claims to show each person theirs and
// the unclaimed. A claim comes from the plan (`spec.claimedBy`, `roadmap.columns.claimedBy`) or
// from a claims source of its own, since claims change faster than the plan.

/// The top-level `"claims"` of `.chiefstew.json`.
public struct ClaimsSpec: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// JSON Lines (`{"build": "012", "by": "sam"}`), or a markdown table with `columns`.
        case file(String)
        /// Prints JSON Lines. Read-only, like a status command.
        case command([String])

        public var description: String {
            switch self {
            case .file(let f): f
            case .command(let argv): "the command \(RepoConfig.display(argv))"
            }
        }
    }

    /// A markdown table's headers: the build's ID, who claimed it, and when (optional).
    public struct Columns: Sendable, Equatable {
        public var num: String
        public var by: String
        public var at: String?
    }

    public var source: Source
    /// Set for a markdown table; nil for JSON Lines.
    public var columns: Columns?
    /// A regex (case-insensitive) on `by`: values that mean nobody (`unassigned`).
    public var unclaimed: String?
    /// A claim with no work on it this many days after it was made is stale (`chiefstew check`).
    public var staleAfterDays = 14
    /// Read the file from the working tree (the CLI's `--worktree`). Never set from the file.
    public var fromWorktree = false

    public static let defaultStaleAfterDays = 14

    public static func parse(_ any: Any) -> Result<(spec: ClaimsSpec, warnings: [WorkflowSpec.Problem]), WorkflowSpec.Problems> {
        var problems: [WorkflowSpec.Problem] = []
        func fail(_ path: String, _ message: String) { problems.append(.init(path: path, message: message)) }
        guard let o = any as? [String: Any] else {
            return .failure(.init(list: [.init(path: "claims", message: "must be an object: { \"file\": \"docs/claims.jsonl\" } or { \"command\": [\"./scripts/claims.sh\"] }")]))
        }
        let known: Set<String> = ["file", "command", "columns", "unclaimed", "staleAfterDays"]
        let warnings = o.keys.sorted().filter { !known.contains($0) }
            .map { WorkflowSpec.Problem(path: "claims.\($0)", message: WorkflowSpec.unknownKey(known)) }
        var source: Source?
        switch (o["file"], o["command"]) {
        case (.some, .some): fail("claims", "use either \"file\" or \"command\", not both")
        case (nil, nil): fail("claims", "needs \"file\" (a JSONL file or markdown table in the repo) or \"command\" (an argv list)")
        case (let f?, nil):
            if let file = f as? String, !file.isEmpty, !file.hasPrefix("/"), !file.contains("..") {
                source = .file(file)
            } else {
                fail("claims.file", "a path relative to the repo root is required")
            }
        case (nil, let c?):
            if let argv = c as? [String], !argv.isEmpty, !argv[0].isEmpty {
                source = .command(argv)
            } else {
                fail("claims.command", "must be a non-empty array of strings")
            }
        }
        var columns: Columns?
        if let c = o["columns"] {
            func header(_ key: String) -> String? {
                guard let h = (c as? [String: Any])?[key] as? String, !h.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                return h
            }
            if case .command? = source {
                fail("claims.columns", "only for a markdown file; a command prints JSON Lines")
            } else if let num = header("num"), let by = header("by") {
                columns = Columns(num: num, by: by, at: header("at"))
            } else {
                fail("claims.columns", "needs num and by: the headers of the ID and claimed-by columns, e.g. { \"num\": \"#\", \"by\": \"Claimed by\" }")
            }
        } else if case .file(let f)? = source, f.lowercased().hasSuffix(".md") {
            fail("claims.columns", "a markdown claims file needs columns: { \"num\": \"#\", \"by\": \"Claimed by\", \"at\": \"Claimed\" }")
        }
        var unclaimed: String?
        if let u = o["unclaimed"] {
            if let u = u as? String, (try? NSRegularExpression(pattern: u, options: [.caseInsensitive])) != nil {
                unclaimed = u
            } else {
                fail("claims.unclaimed", "must be a regex on the claimed-by text, e.g. \"^(unassigned|tbd)$\"")
            }
        }
        var days = defaultStaleAfterDays
        if let d = o["staleAfterDays"] {
            if let n = d as? Int, n > 0 { days = n } else { fail("claims.staleAfterDays", "must be a whole number of days, more than 0") }
        }
        guard problems.isEmpty, let source else { return .failure(.init(list: problems)) }
        var spec = ClaimsSpec(source: source, columns: columns, unclaimed: unclaimed)
        spec.staleAfterDays = days
        return .success((spec, warnings))
    }
}

/// A claims source as read: the latest claim for each build.
public struct Claims: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var build: String
        /// Nil: the source says nobody has it (blank, `—`, or a `claims.unclaimed` value), which
        /// releases a claim the plan makes.
        public var by: String?
        public var at: String?
        /// The 1-based line (file) or output line (command).
        public var line: Int
    }

    public var source: ClaimsSpec.Source
    /// By build ID. A later line for the same build replaces an earlier one, so an append-only
    /// file can reassign or release a build.
    public var entries: [String: Entry] = [:]
    /// Lines read as claims (including those saying nobody).
    public var read = 0
    /// Lines that weren't read, and why.
    public var skipped: [Plan.Note] = []
    public var warnings: [Plan.Note] = []

    /// Where a file was read from.
    public var ref = ""
    public var bytes = 0
    public var fromOrigin = false
    public var fetchedAt: Date?

    public init(source: ClaimsSpec.Source) { self.source = source }

    mutating func add(build: String, by raw: String, at: String?, line: Int, unclaimed: NSRegularExpression?) {
        var by = Build.holdReason(raw)
        if let b = by, let unclaimed, unclaimed.firstMatch(in: b, range: NSRange(b.startIndex..., in: b)) != nil { by = nil }
        entries[build] = Entry(build: build, by: by, at: at, line: line)
        read += 1
    }
}

public enum ClaimsParser {
    static func regex(_ spec: ClaimsSpec) -> NSRegularExpression? {
        spec.unclaimed.flatMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    }

    /// One claim per line: `{"build": "012", "by": "sam", "at": "2026-11-20"}`. `at` is optional.
    public static func jsonl(_ text: String, spec: ClaimsSpec) -> Claims {
        var claims = Claims(source: spec.source)
        let unclaimed = regex(spec)
        for (i, raw) in text.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
                claims.skipped.append(.init(line: i + 1, message: "not a JSON object"))
                continue
            }
            guard let build = o["build"] as? String, RoadmapParser.matches(RoadmapParser.idPattern, build) else {
                claims.skipped.append(.init(line: i + 1, message: "\"build\" must be a build's ID, as a string (\"012\", not 12)"))
                continue
            }
            guard let by = o["by"] as? String else {
                claims.skipped.append(.init(line: i + 1, message: "\(build): \"by\" is required, as a string (\"\" says nobody)"))
                continue
            }
            var at = o["at"] as? String
            if let a = at, a.isEmpty { at = nil }
            if let a = at, LooseDate.parse(a) == nil {
                claims.warnings.append(.init(line: i + 1, message: "\(build): \"at\" \"\(a)\" isn't ISO 8601 or YYYY-MM-DD; ignored"))
                at = nil
            }
            claims.add(build: build, by: by, at: at, line: i + 1, unclaimed: unclaimed)
        }
        return claims
    }

    static let day = try! NSRegularExpression(pattern: #"\d{4}-\d{2}-\d{2}"#)

    /// Every markdown table with the `num` and `by` columns. Rows whose ID cell isn't an ID are
    /// skipped; `at` is the first `YYYY-MM-DD` in its cell.
    public static func table(_ text: String, spec: ClaimsSpec) -> Claims {
        var claims = Claims(source: spec.source)
        guard let columns = spec.columns else { return claims }
        let unclaimed = regex(spec)
        let lines = text.components(separatedBy: "\n")
        var i = 0
        var tables = 0
        while i < lines.count {
            guard lines[i].contains("|"), i + 1 < lines.count, RoadmapParser.isDelimiter(lines[i + 1]) else {
                i += 1
                continue
            }
            let header = RoadmapParser.cells(lines[i]).map { RoadmapParser.plain($0).lowercased() }
            func index(_ name: String) -> Int? { header.firstIndex(of: name.trimmingCharacters(in: .whitespaces).lowercased()) }
            var j = i + 2
            guard let numCol = index(columns.num), let byCol = index(columns.by) else {
                while j < lines.count, lines[j].contains("|"), !lines[j].trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
                i = j
                continue
            }
            tables += 1
            let atCol = columns.at.flatMap(index)
            while j < lines.count {
                let l = lines[j]
                if l.trimmingCharacters(in: .whitespaces).isEmpty || !l.contains("|") { break }
                let c = RoadmapParser.cells(l).map(RoadmapParser.plain)
                let num = c.indices.contains(numCol) ? c[numCol] : ""
                if RoadmapParser.matches(RoadmapParser.idPattern, num) {
                    let cell = atCol.flatMap { c.indices.contains($0) ? c[$0] : nil } ?? ""
                    let at = day.firstMatch(in: cell, range: NSRange(cell.startIndex..., in: cell))
                        .flatMap { Range($0.range, in: cell) }.map { String(cell[$0]) }
                    claims.add(build: num, by: c.indices.contains(byCol) ? c[byCol] : "", at: at, line: j + 1, unclaimed: unclaimed)
                } else {
                    claims.skipped.append(.init(line: j + 1, message: num.isEmpty ? "no ID" : "\"\(num)\" isn't an ID"))
                }
                j += 1
            }
            i = j
        }
        if tables == 0 {
            claims.skipped.append(.init(line: 1, message: "no table has both a \"\(columns.num)\" and a \"\(columns.by)\" column"))
        }
        return claims
    }

    static func parse(_ text: String, spec: ClaimsSpec) -> Claims {
        spec.columns == nil ? jsonl(text, spec: spec) : table(text, spec: spec)
    }
}

public enum ClaimsReader {
    /// Reads the claims source: a file from git on the roadmap's branch (or the working tree with
    /// `--worktree`), or a command run like a status command. Call off the main thread.
    public static func read(repo: String, spec: ClaimsSpec, client: StatusClient) -> Result<Claims, RoadmapProblem> {
        switch spec.source {
        case .file(let file):
            return PlanReader.gitText(repo: repo, file: file, worktree: spec.fromWorktree, what: "The claims file").map { t in
                var claims = ClaimsParser.parse(t.text, spec: spec)
                claims.ref = t.ref
                claims.bytes = t.bytes
                claims.fromOrigin = t.fromOrigin
                claims.fetchedAt = t.fetchedAt
                return claims
            }
        case .command(let argv):
            switch client.output(repo: repo, argv: argv, timeout: client.statusTimeout) {
            case .failure(let e):
                return .failure(.init(message: e.description, hint: "The claims command must print JSON Lines: {\"build\": \"012\", \"by\": \"sam\"} (contract § 4d)."))
            case .success(let text):
                return .success(ClaimsParser.jsonl(text, spec: spec))
            }
        }
    }
}

/// Who "me" is in a repo: its git `user.name` and `user.email`, the login in a GitHub noreply
/// email, and the person's aliases (Chief Stew's own setting, never the repo's).
public struct Identity: Sendable, Equatable {
    public var name: String?
    public var email: String?
    public var aliases: [String]

    public init(name: String? = nil, email: String? = nil, aliases: [String] = []) {
        self.name = name.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        self.email = email.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        self.aliases = aliases
    }

    /// Nothing to match a claim against.
    public var isEmpty: Bool { keys.isEmpty }

    /// Everything `by` may say to mean this person, normalised.
    var keys: Set<String> {
        var out = Set<String>()
        for v in [name, email].compactMap({ $0 }) + aliases { out.insert(Self.normalize(v)) }
        if let login = email.flatMap(Self.noreplyLogin) { out.insert(Self.normalize(login)) }
        out.remove("")
        return out
    }

    /// `123+sam-l@users.noreply.github.com` (or without the number) → `sam-l`.
    static func noreplyLogin(_ email: String) -> String? {
        let e = email.lowercased()
        guard e.hasSuffix("@users.noreply.github.com"), let local = e.split(separator: "@").first else { return nil }
        return local.split(separator: "+").last.map(String.init)
    }

    /// Trimmed, lowercased, without a leading `@`.
    public static func normalize(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.hasPrefix("@") { t.removeFirst() }
        return t
    }

    /// Whether a claim's `by` names this person: a name, a login, an email, or `Name <email>`.
    public func matches(_ by: String) -> Bool {
        let keys = self.keys
        guard !keys.isEmpty else { return false }
        if let lt = by.firstIndex(of: "<"), let gt = by.lastIndex(of: ">"), lt < gt {
            let email = String(by[by.index(after: lt)..<gt])
            let name = String(by[..<lt])
            return keys.contains(Self.normalize(email)) || keys.contains(Self.normalize(name))
        }
        return keys.contains(Self.normalize(by))
    }

    /// The same person's claims compare equal: for grouping `--everyone` by person.
    static func person(_ by: String) -> String { normalize(by) }

    /// For people: `Sam Lee, sam@example.com (aliases: sam-l)`.
    public var description: String {
        let parts = [name, email].compactMap { $0 }
        let base = parts.isEmpty ? "no git identity" : parts.joined(separator: ", ")
        return aliases.isEmpty ? base : "\(base) (aliases: \(aliases.joined(separator: ", ")))"
    }

    /// The repo's git identity (its own config, else the global one) plus `aliases`.
    public static func read(repo: String, aliases: [String]) -> Identity {
        let git = GitReader(repo: PathMatch.normalize(repo))
        func config(_ key: String) -> String? {
            git.run(["config", key]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return Identity(name: config("user.name"), email: config("user.email"), aliases: aliases)
    }
}

/// The person's aliases for claims: Chief Stew's own setting (its defaults domain), one list
/// for every repo, written by `chiefstew me add` and the Settings window. Never the repo's.
public enum Aliases {
    public static let key = "aliases"

    public static func load(_ defaults: UserDefaults?) -> [String] {
        (defaults?.stringArray(forKey: key) ?? []).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    public static func save(_ list: [String], to defaults: UserDefaults?) {
        var seen = Set<String>()
        let clean = list.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert(Identity.normalize($0)).inserted }
        if clean.isEmpty { defaults?.removeObject(forKey: key) } else { defaults?.set(clean, forKey: key) }
    }
}

/// A repo's definition of ready: `"ready": { "requires": ["summary", "labels.size"] }`. Each
/// criterion is a field a build must have, present and not blank.
public enum ReadyCriteria {
    /// `summary`, `rank`, `labels.<key>` or `annotations.<key>`.
    public static func isKnown(_ field: String) -> Bool {
        if field == "summary" || field == "rank" { return true }
        for prefix in ["labels.", "annotations."] where field.hasPrefix(prefix) {
            return field.count > prefix.count
        }
        return false
    }

    public static func parse(_ any: Any) -> (requires: [String], warnings: [WorkflowSpec.Problem]) {
        guard let o = any as? [String: Any] else {
            return ([], [.init(path: "ready", message: "must be an object: { \"requires\": [\"summary\", \"labels.size\"] }; ignored")])
        }
        var warnings = o.keys.sorted().filter { $0 != "requires" }
            .map { WorkflowSpec.Problem(path: "ready.\($0)", message: WorkflowSpec.unknownKey(["requires"])) }
        guard let list = o["requires"] as? [Any] else {
            if o["requires"] != nil { warnings.append(.init(path: "ready.requires", message: "must be a list of fields; ignored")) }
            return ([], warnings)
        }
        var out: [String] = []
        for f in list {
            guard let f = f as? String, isKnown(f) else {
                warnings.append(.init(path: "ready.requires", message: "\(f) isn't a field this copy checks (summary, rank, labels.<key>, annotations.<key>); ignored"))
                continue
            }
            if !out.contains(f) { out.append(f) }
        }
        return (out, warnings)
    }

    /// The criteria a build misses, in the order given.
    public static func missing(_ requires: [String], _ b: Build) -> [String] {
        func has(_ v: String?) -> Bool { v.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false }
        return requires.filter { f in
            if f == "summary" { return !has(b.spec.summary) }
            if f == "rank" { return b.spec.rank == nil }
            if f.hasPrefix("labels.") { return !has(b.metadata.labels?[String(f.dropFirst(7))]) }
            if f.hasPrefix("annotations.") { return !has(b.metadata.annotations?[String(f.dropFirst(12))]) }
            return false
        }
    }
}
