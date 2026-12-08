import Foundation

// The roadmap: where a repo's plan is written down (contract § 4c, docs/workflow.md § Roadmap).
// Status covers builds in flight; the roadmap supplies the rest: what's finished, what's marked
// next and what's still to come. Like `workflow`, it's data and nothing in the repo runs.

/// What a roadmap row's status text says, in the order the rules are tried. Text that matches
/// no rule, or an empty cell, is `planned` too; a `planned` rule only says that's meant, so
/// `chiefstew check` doesn't list it as unexplained.
public enum RowStatus: String, Sendable, Equatable, CaseIterable, Codable {
    case dropped, folded, done, active, next, planned
    /// Planned but not yet placed: from a `backlog` rule, or a planned row in a backlog group.
    case backlog

    /// The rules a description can give, in the order they're tried.
    static let ruled: [RowStatus] = [.dropped, .folded, .done, .active, .next, .backlog, .planned]
}

/// The top-level `"roadmap"` of `.chiefstew.json`.
public struct RoadmapSpec: Sendable, Equatable {
    public struct Columns: Sendable, Equatable {
        public var num: String
        public var name: String?
        public var status: String?
        /// The header of a cell listing the IDs a row depends on (`012, 014`), or several
        /// headers, any of which counts. Optional per table: a table without it is still read.
        public var depends: [String]?
        /// A cell with the build's summary. Optional per table, like `depends`.
        public var summary: String?
        /// The header of a cell listing the IDs a row is ordered after (`020`), read like
        /// `depends`. An order, not a dependency. Optional per table.
        public var after: [String]?
        /// The header of a cell saying why a row is held (a trigger, someone else's build). Any
        /// text in it holds the build; blank or `—` doesn't. Optional per table.
        public var hold: [String]?
        /// The header of a cell naming who has claimed the row's build. Blank or `—` is nobody.
        /// Optional per table.
        public var claimedBy: [String]?
        /// The header of a cell with the date a row's build was claimed: its first `YYYY-MM-DD`.
        /// Optional per table; read with `claimedBy`, so a claim can be aged.
        public var claimedAt: [String]?
        /// Label → header: cells copied into each row's build as `metadata.labels`, so a
        /// roadmap can meet a definition of ready (`"size": "Size"`). Row tables only.
        public var labels: [String: String]?
        /// The header of a cell with the build's rank: its first number (`2`, `P1`, `1.5`).
        /// Blank or `—` is no rank. Optional per table.
        public var rank: [String]?
    }

    public var file: String
    public var section: String?
    /// A regex on heading text: a table belongs to the closest heading above it that matches.
    public var groupMatch: String?
    /// `group.backlog`: a regex on a group's heading text. Its planned rows are backlog: a
    /// milestone stays backlog until its heading no longer matches.
    public var groupBacklog: String?
    public var columns: Columns
    public var status: [RowStatus: String] = [:]
    /// `depends.match`: a regex on the status text with a named group `ids`, for links the file
    /// states in prose ("waits for 012 and 014").
    public var dependsMatch: String?
    /// `depends.section`: a heading whose tables only supply links. Each row with an ID and a
    /// `columns.depends` cell adds its IDs to the build with that ID read elsewhere.
    public var dependsSection: String?
    /// Keys this copy doesn't know: ignored, and reported by `chiefstew check`.
    public var warnings: [WorkflowSpec.Problem] = []
    /// Read the file from the working tree, not the default branch: the CLI's `--worktree`, to
    /// preview an edit before it's committed. Never set from `.chiefstew.json`.
    public var fromWorktree = false

    public init(file: String, columns: Columns) {
        self.file = file
        self.columns = columns
    }

    /// Parses and checks the `roadmap` object, reporting every problem with its path.
    public static func parse(_ any: Any) -> Result<RoadmapSpec, WorkflowSpec.Problems> {
        var problems: [WorkflowSpec.Problem] = []
        var warnings: [WorkflowSpec.Problem] = []
        func fail(_ path: String, _ message: String) { problems.append(.init(path: path, message: message)) }
        guard let o = any as? [String: Any] else {
            return .failure(.init(list: [.init(path: "roadmap", message: "must be an object")]))
        }
        func unknown(_ object: [String: Any], _ known: Set<String>, _ path: String) {
            for key in object.keys.sorted() where !known.contains(key) {
                warnings.append(.init(path: "\(path).\(key)", message: WorkflowSpec.unknownKey(known)))
            }
        }
        func regex(_ value: Any?, _ path: String) -> String? {
            guard let value else { return nil }
            guard let pattern = value as? String, !pattern.isEmpty else {
                fail(path, "must be a regular expression")
                return nil
            }
            guard (try? NSRegularExpression(pattern: pattern)) != nil else {
                fail(path, "not a valid regular expression")
                return nil
            }
            return pattern
        }
        unknown(o, ["file", "section", "group", "columns", "status", "depends"], "roadmap")

        let file = o["file"] as? String ?? ""
        if file.isEmpty || file.hasPrefix("/") || file.contains("..") {
            fail("roadmap.file", "a path relative to the repo root is required")
        }

        var columns = Columns(num: "")
        if let c = o["columns"] as? [String: Any] {
            unknown(c, ["num", "name", "status", "depends", "summary", "after", "hold", "claimedBy", "claimedAt", "labels", "rank"], "roadmap.columns")
            if let num = c["num"] as? String, !num.trimmingCharacters(in: .whitespaces).isEmpty {
                columns.num = num
            } else {
                fail("roadmap.columns.num", "the header text of the column holding each row's ID is required")
            }
            columns.name = c["name"] as? String
            columns.status = c["status"] as? String
            func header(_ v: Any) -> String? {
                guard let h = v as? String, !h.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                return h
            }
            if let v = c["summary"] {
                if let h = header(v) { columns.summary = h } else { fail("roadmap.columns.summary", "must be a column's header text") }
            }
            func headers(_ key: String) -> [String]? {
                guard let v = c[key] else { return nil }
                let list = (v as? [Any])?.compactMap(header) ?? header(v).map { [$0] }
                if let list, !list.isEmpty, (v as? [Any]).map({ $0.count == list.count }) ?? true { return list }
                fail("roadmap.columns.\(key)", "must be a column's header text, or a list of them")
                return nil
            }
            columns.depends = headers("depends")
            columns.after = headers("after")
            columns.hold = headers("hold")
            columns.claimedBy = headers("claimedBy")
            columns.claimedAt = headers("claimedAt")
            columns.rank = headers("rank")
            if let v = c["labels"] {
                if let d = v as? [String: String], !d.isEmpty, d.values.allSatisfy({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    columns.labels = d
                } else {
                    fail("roadmap.columns.labels", "must map each label to a column's header, e.g. { \"size\": \"Size\" }")
                }
            }
        } else {
            fail("roadmap.columns", "required: the header text of the table columns, e.g. { \"num\": \"#\", \"status\": \"Status\" }")
        }

        var spec = RoadmapSpec(file: file, columns: columns)
        if let s = o["section"] {
            if let s = s as? String { spec.section = s } else { fail("roadmap.section", "must be a heading's text") }
        }
        if let g = o["group"] {
            if let g = g as? [String: Any] {
                unknown(g, ["match", "backlog"], "roadmap.group")
                spec.groupMatch = regex(g["match"], "roadmap.group.match")
                if g["match"] == nil { fail("roadmap.group.match", "required: a regular expression on heading text") }
                spec.groupBacklog = regex(g["backlog"], "roadmap.group.backlog")
            } else {
                fail("roadmap.group", "must be an object, e.g. { \"match\": \"^Stage \\\\d\" }")
            }
        }
        if let s = o["status"] {
            if let s = s as? [String: Any] {
                unknown(s, Set(RowStatus.ruled.map(\.rawValue)), "roadmap.status")
                for status in RowStatus.ruled {
                    if let r = regex(s[status.rawValue], "roadmap.status.\(status.rawValue)") { spec.status[status] = r }
                }
            } else {
                fail("roadmap.status", "must be an object of regular expressions")
            }
        }
        if let d = o["depends"] {
            if let d = d as? [String: Any] {
                unknown(d, ["match", "section"], "roadmap.depends")
                if let pattern = regex(d["match"], "roadmap.depends.match") {
                    if pattern.contains("(?<ids>") {
                        spec.dependsMatch = pattern
                    } else {
                        fail("roadmap.depends.match", "needs a named group ids, e.g. \"waits for (?<ids>.+)\"")
                    }
                }
                if let sec = d["section"] {
                    if let sec = sec as? String, !sec.trimmingCharacters(in: .whitespaces).isEmpty {
                        spec.dependsSection = sec
                        if columns.depends == nil && columns.after == nil && columns.hold == nil && columns.claimedBy == nil && columns.rank == nil {
                            fail("roadmap.depends.section", "needs roadmap.columns.depends (or columns.after, columns.hold or columns.claimedBy): the header of the links tables' depends column")
                        }
                    } else {
                        fail("roadmap.depends.section", "must be a heading's text")
                    }
                }
                if d["match"] == nil && d["section"] == nil {
                    fail("roadmap.depends", "needs match (a regex on the status text with a named group ids) or section (a heading whose tables list links)")
                }
            } else {
                fail("roadmap.depends", "must be an object, e.g. { \"match\": \"waits for (?<ids>.+)\" } or { \"section\": \"Order of work\" }")
            }
        }
        spec.warnings = warnings
        return problems.isEmpty ? .success(spec) : .failure(.init(list: problems))
    }
}

/// A repo's roadmap as read from its file: groups of rows, in the file's order.
public struct Roadmap: Sendable, Equatable {
    public struct Row: Sendable, Equatable {
        /// The row's ID, or nil when its cell doesn't look like one (`—`, empty, `TBD`).
        public var num: String?
        public var name: String
        public var status: RowStatus
        /// The status cell as plain text, as the file writes it.
        public var text: String
        /// From the `done` rule's `date` group.
        public var date: Date?
        /// 1-based line in the file.
        public var line: Int
        /// IDs from `columns.depends`.
        public var depends: [String] = []
        /// IDs `depends.match` found in the status text.
        public var statusDepends: [String] = []
        /// IDs from `columns.after`: builds this row is ordered after.
        public var after: [String] = []
        /// From `columns.hold`, as plain text: why the row is held. Empty when it isn't.
        public var hold: String = ""
        /// From `columns.claimedBy`, as plain text: who has the build. Empty when nobody.
        public var claimedBy: String = ""
        /// From `columns.claimedAt`: the cell's first date, `YYYY-MM-DD`.
        public var claimedAt: String?
        /// From `columns.labels`: non-blank cells, by label.
        public var labels: [String: String] = [:]
        /// From `columns.rank`: the cell's first number.
        public var rank: Double?
        /// From `columns.summary`.
        public var summary: String = ""
        /// The depends cell as written, resolved into `depends` once every row is known.
        var dependsText: String = ""
        /// The after cell as written, resolved into `after` likewise.
        var afterText: String = ""
    }

    public struct Group: Sendable, Equatable {
        /// The name shown: the `group.match` named group `name`, else the whole heading. Empty
        /// when the description has no `group` (every table is one group).
        public var name: String
        public var line: Int
        public var rows: [Row]
    }

    /// A table that wasn't read, and why.
    public struct Skipped: Sendable, Equatable {
        public var line: Int
        public var reason: String
    }

    public struct Duplicate: Sendable, Equatable {
        public var num: String
        public var line: Int
        public var firstLine: Int
    }

    public var groups: [Group] = []
    public var skipped: [Skipped] = []
    public var duplicates: [Duplicate] = []
    /// Status text that matched no rule (not even `planned`), so its row counts as planned.
    public var unmatched: [Row] = []
    /// From the `depends.section` tables: each ID's dependencies (`columns.depends`) and orders
    /// (`columns.after`), and the line that said so.
    public var links: [String: [String]] = [:]
    public var afterLinks: [String: [String]] = [:]
    /// Holds from the links tables' `columns.hold` cells; several for one ID are joined with `; `.
    public var holds: [String: String] = [:]
    /// Claims from the links tables' `columns.claimedBy` cells; a row's own cell wins.
    public var claimedBy: [String: String] = [:]
    /// Claim dates from the links tables' `columns.claimedAt` cells; a row's own cell wins.
    public var claimedAt: [String: String] = [:]
    /// Ranks from the links tables' `columns.rank` cells; a row's own cell wins.
    public var ranks: [String: Double] = [:]
    public var linkLines: [String: Int] = [:]
    /// Rows the links tables read (with an ID and a depends, after or hold cell).
    public var linkRows = 0
    /// The links tables' cells as written, resolved into `links` and `afterLinks` once every row
    /// is known.
    var linkTexts: [String: [String]] = [:]
    var afterLinkTexts: [String: [String]] = [:]

    /// Where it was read from (set by `RoadmapReader`).
    public var file = ""
    public var ref = ""
    public var blob = ""
    public var bytes = 0
    /// The ref is origin's: the roadmap is as fresh as this clone's last fetch.
    public var fromOrigin = false
    public var fetchedAt: Date?

    public var rows: [Row] { groups.flatMap(\.rows) }

    public init() {}
}

/// A roadmap that couldn't be read: shown on its own, never in place of status.
public struct RoadmapProblem: Error, Sendable, Equatable, CustomStringConvertible {
    public var message: String
    public var hint: String?
    public var description: String { message }
}

// MARK: - Reading the markdown

public enum RoadmapParser {
    static let idPattern = try! NSRegularExpression(pattern: "^[A-Za-z0-9][A-Za-z0-9._-]*$")

    /// Reads a roadmap from markdown text, as `spec` describes it.
    public static func parse(_ text: String, _ spec: RoadmapSpec) -> Roadmap {
        var roadmap = Roadmap()
        let lines = text.components(separatedBy: "\n")
        var range = 0..<lines.count
        if let section = spec.section {
            guard let r = sectionRange(lines, section) else {
                roadmap.skipped.append(.init(line: 1, reason: "no \"\(section)\" section"))
                return roadmap
            }
            range = r
        }
        let groupRe = spec.groupMatch.flatMap { try? NSRegularExpression(pattern: $0) }
        let backlogRe = spec.groupBacklog.flatMap { try? NSRegularExpression(pattern: $0) }
        let dependsRe = spec.dependsMatch.flatMap { try? NSRegularExpression(pattern: $0) }
        let linkRange = spec.dependsSection.flatMap { sectionRange(lines, $0) }
        if let linkRange { readLinks(lines, linkRange, spec, into: &roadmap) }
        if spec.dependsSection != nil && linkRange == nil {
            roadmap.skipped.append(.init(line: 1, reason: "no \"\(spec.dependsSection!)\" section for roadmap.depends.section"))
        }
        let statusRes = RowStatus.ruled.compactMap { s in
            spec.status[s].flatMap { try? NSRegularExpression(pattern: $0) }.map { (s, $0) }
        }
        var stack: [(level: Int, text: String, line: Int)] = []
        var fence: Substring?
        var firstLine: [String: Int] = [:]
        var i = range.lowerBound
        while i < range.upperBound {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // Fenced code blocks: nothing inside them is a heading or a table.
            if let marker = fenceMarker(trimmed) {
                if let open = fence {
                    if marker.first == open.first && marker.count >= open.count { fence = nil }
                } else {
                    fence = marker
                }
                i += 1
                continue
            }
            if fence != nil {
                i += 1
                continue
            }
            if let (level, heading) = heading(line) {
                while let last = stack.last, last.level >= level { stack.removeLast() }
                stack.append((level, heading, i + 1))
                i += 1
                continue
            }
            guard trimmed.contains("|"), i + 1 < range.upperBound, isDelimiter(lines[i + 1]) else {
                i += 1
                continue
            }
            // A table: header, delimiter, then rows up to a blank line or a line with no pipe.
            let header = cells(line).map { plain($0).lowercased() }
            var body: [(line: Int, cells: [String])] = []
            var j = i + 2
            while j < range.upperBound {
                let l = lines[j]
                if l.trimmingCharacters(in: .whitespaces).isEmpty || !l.contains("|") { break }
                body.append((j + 1, cells(l)))
                j += 1
            }
            defer { i = j }
            let tableLine = i + 1
            let under = stack.last.map { "under \"\(plain($0.text))\"" } ?? "before any heading"

            // A links table supplies dependencies only (read above).
            if let linkRange, linkRange.contains(i) {
                roadmap.skipped.append(.init(line: tableLine, reason: "\(under): a links table (roadmap.depends.section)"))
                continue
            }
            // Its group: the closest heading above it that matches.
            var group = (name: "", line: 0, heading: "")
            if let groupRe {
                guard let found = stack.reversed().lazy.compactMap({ h -> (name: String, line: Int, heading: String)? in
                    groupName(plain(h.text), groupRe).map { ($0, h.line, plain(h.text)) }
                }).first else {
                    roadmap.skipped.append(.init(line: tableLine, reason: "\(under): no heading above it matches group.match"))
                    continue
                }
                group = found
            }

            func index(_ name: String) -> Int? { header.firstIndex(of: name.trimmingCharacters(in: .whitespaces).lowercased()) }
            let missing = [spec.columns.num, spec.columns.name, spec.columns.status].compactMap { $0 }.filter { index($0) == nil }
            if !missing.isEmpty {
                let has = header.filter { !$0.isEmpty }.joined(separator: ", ")
                roadmap.skipped.append(.init(
                    line: tableLine,
                    reason: "\(under): no \(missing.map { "\"\($0)\"" }.joined(separator: " or ")) column (has \(has))"))
                continue
            }
            let numCol = index(spec.columns.num)
            let nameCol = spec.columns.name.flatMap(index)
            let statusCol = spec.columns.status.flatMap(index)
            // Optional per table: a table without these columns is read all the same.
            let dependsCol = spec.columns.depends?.lazy.compactMap(index).first
            let summaryCol = spec.columns.summary.flatMap(index)
            let afterCol = spec.columns.after?.lazy.compactMap(index).first
            let holdCol = spec.columns.hold?.lazy.compactMap(index).first
            let claimedCol = spec.columns.claimedBy?.lazy.compactMap(index).first
            let claimedAtCol = spec.columns.claimedAt?.lazy.compactMap(index).first
            let labelCols = (spec.columns.labels ?? [:]).compactMapValues(index)
            let rankCol = spec.columns.rank?.lazy.compactMap(index).first

            var rows: [Roadmap.Row] = []
            for (n, cells) in body {
                func cell(_ c: Int?) -> String { c.flatMap { cells.indices.contains($0) ? plain(cells[$0]) : nil } ?? "" }
                let rawNum = cell(numCol)
                let num = matches(idPattern, rawNum) ? rawNum : nil
                let text = cell(statusCol)
                var status = RowStatus.planned
                var date: Date?
                var matched = false
                for (s, re) in statusRes {
                    let ns = text as NSString
                    guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { continue }
                    status = s
                    matched = true
                    if s == .done {
                        let r = m.range(withName: "date")
                        if r.location != NSNotFound { date = LooseDate.parse(ns.substring(with: r)) }
                    }
                    break
                }
                // A backlog group's planned rows (by rule, or by no rule) are backlog.
                if status == .planned, let backlogRe, matches(backlogRe, group.heading) { status = .backlog }
                var row = Roadmap.Row(num: num, name: cell(nameCol), status: status, text: text, date: date, line: n)
                row.summary = cell(summaryCol)
                if let dependsCol, cells.indices.contains(dependsCol) { row.dependsText = cells[dependsCol] }
                if let dependsRe { row.statusDepends = proseIDs(text, dependsRe) }
                if let afterCol, cells.indices.contains(afterCol) { row.afterText = cells[afterCol] }
                row.hold = Build.holdReason(cell(holdCol)) ?? ""
                row.claimedBy = Build.holdReason(cell(claimedCol)) ?? ""
                row.claimedAt = day(cell(claimedAtCol))
                for (label, col) in labelCols { if let v = Build.holdReason(cell(col)) { row.labels[label] = v } }
                row.rank = rankNumber(cell(rankCol))
                if let num {
                    if let first = firstLine[num] {
                        roadmap.duplicates.append(.init(num: num, line: n, firstLine: first))
                        continue
                    }
                    firstLine[num] = n
                }
                if !matched && !text.isEmpty { roadmap.unmatched.append(row) }
                rows.append(row)
            }
            // Tables under the same group heading add to it.
            if let last = roadmap.groups.last, last.name == group.name, last.line == group.line {
                roadmap.groups[roadmap.groups.count - 1].rows += rows
            } else {
                roadmap.groups.append(.init(name: group.name, line: group.line, rows: rows))
            }
        }
        // Depends and after cells, now that every ID in the file is known.
        let known = Set(roadmap.rows.compactMap(\.num))
        for g in roadmap.groups.indices {
            for r in roadmap.groups[g].rows.indices {
                let row = roadmap.groups[g].rows[r]
                if !row.dependsText.isEmpty { roadmap.groups[g].rows[r].depends = dependsCell(row.dependsText, known: known) }
                if !row.afterText.isEmpty { roadmap.groups[g].rows[r].after = dependsCell(row.afterText, known: known) }
            }
        }
        func resolve(_ texts: [String: [String]]) -> [String: [String]] {
            texts.mapValues { list in
                var ids: [String] = []
                for t in list { for d in dependsCell(t, known: known) where !ids.contains(d) { ids.append(d) } }
                return ids
            }
        }
        roadmap.links = resolve(roadmap.linkTexts)
        roadmap.afterLinks = resolve(roadmap.afterLinkTexts)
        return roadmap
    }

    /// The `depends.section` tables: each row with an ID and a depends or after cell adds its IDs
    /// to that build. Rows repeated across tables add up.
    static func readLinks(_ lines: [String], _ range: Range<Int>, _ spec: RoadmapSpec, into roadmap: inout Roadmap) {
        var fence: Substring?
        var i = range.lowerBound
        while i < range.upperBound {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            if let marker = fenceMarker(trimmed) {
                if let open = fence { if marker.first == open.first && marker.count >= open.count { fence = nil } } else { fence = marker }
                i += 1
                continue
            }
            guard fence == nil, trimmed.contains("|"), i + 1 < range.upperBound, isDelimiter(lines[i + 1]) else {
                i += 1
                continue
            }
            let header = cells(lines[i]).map { plain($0).lowercased() }
            func index(_ name: String) -> Int? { header.firstIndex(of: name.trimmingCharacters(in: .whitespaces).lowercased()) }
            let numCol = index(spec.columns.num)
            let depCol = spec.columns.depends?.lazy.compactMap(index).first
            let afterCol = spec.columns.after?.lazy.compactMap(index).first
            let holdCol = spec.columns.hold?.lazy.compactMap(index).first
            let claimedCol = spec.columns.claimedBy?.lazy.compactMap(index).first
            let claimedAtCol = spec.columns.claimedAt?.lazy.compactMap(index).first
            let rankCol = spec.columns.rank?.lazy.compactMap(index).first
            var j = i + 2
            while j < range.upperBound {
                let l = lines[j]
                if l.trimmingCharacters(in: .whitespaces).isEmpty || !l.contains("|") { break }
                let c = cells(l)
                let dep = depCol.flatMap { c.indices.contains($0) ? c[$0] : nil }
                let after = afterCol.flatMap { c.indices.contains($0) ? c[$0] : nil }
                let hold = holdCol.flatMap { c.indices.contains($0) ? Build.holdReason(plain(c[$0])) : nil }
                let claimed = claimedCol.flatMap { c.indices.contains($0) ? Build.holdReason(plain(c[$0])) : nil }
                let rank = rankCol.flatMap { c.indices.contains($0) ? rankNumber(plain(c[$0])) : nil }
                let claimedAt = claimedAtCol.flatMap { c.indices.contains($0) ? day(plain(c[$0])) : nil }
                if let numCol, c.indices.contains(numCol), dep != nil || after != nil || hold != nil || claimed != nil || claimedAt != nil || rank != nil {
                    let num = plain(c[numCol])
                    if matches(idPattern, num) {
                        roadmap.linkRows += 1
                        if let dep { roadmap.linkTexts[num, default: []].append(dep) }
                        if let after { roadmap.afterLinkTexts[num, default: []].append(after) }
                        if let hold { roadmap.holds[num] = roadmap.holds[num].map { "\($0); \(hold)" } ?? hold }
                        if let claimed, roadmap.claimedBy[num] == nil { roadmap.claimedBy[num] = claimed }
                        if let rank, roadmap.ranks[num] == nil { roadmap.ranks[num] = rank }
                        if let claimedAt, roadmap.claimedAt[num] == nil { roadmap.claimedAt[num] = claimedAt }
                        if roadmap.linkLines[num] == nil { roadmap.linkLines[num] = j + 1 }
                    }
                }
                j += 1
            }
            i = j
        }
    }

    static let number = try! NSRegularExpression(pattern: #"\d+(?:\.\d+)?"#)
    static let isoDay = try! NSRegularExpression(pattern: #"\b\d{4}-\d{2}-\d{2}\b"#)

    /// A cell's first date (`2026-11-03`, `since 2026-11-03`); nil when it has none.
    static func day(_ cell: String) -> String? {
        isoDay.firstMatch(in: cell, range: NSRange(cell.startIndex..., in: cell))
            .flatMap { Range($0.range, in: cell) }.map { String(cell[$0]) }
    }

    /// A rank cell's first number (`2`, `P1`, `1.5`); nil when it has none.
    static func rankNumber(_ cell: String) -> Double? {
        number.firstMatch(in: cell, range: NSRange(cell.startIndex..., in: cell))
            .flatMap { Range($0.range, in: cell) }.flatMap { Double(cell[$0]) }
    }

    static let struck = try! NSRegularExpression(pattern: #"~~.*?~~"#)
    static let parenthesised = try! NSRegularExpression(pattern: #"\([^()]*\)"#)

    /// A depends cell: the IDs listed at its start. Struck-through text and `(…)` notes are
    /// dropped first; then IDs are read until the first word that isn't one. A word with no digit
    /// (and no `other-id:`) counts only if it's in `known`, so "replaced by 013" is no link.
    /// Commas, `and` and
    /// `✓` marks between them are fine. So `011✓ 014✓ — ready` is 011 and 014, and
    /// `012 (order: after 020)` is 012.
    public static func dependsCell(_ raw: String, known: Set<String> = []) -> [String] {
        var text = raw
        for re in [struck, parenthesised] {
            // Nested notes: strip until nothing changes.
            var prev = ""
            while prev != text {
                prev = text
                text = re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: " ")
            }
        }
        var out: [String] = []
        let words = plain(text).replacingOccurrences(of: ",", with: " ").split(separator: " ")
        for w in words {
            var word = String(w)
            while word.hasSuffix("✓") || word.hasSuffix(".") { word.removeLast() }
            if word.isEmpty || word == "and" || word == "&" { continue }
            guard Build.isDependency(word),
                word.contains(where: \.isNumber) || word.contains(":") || known.contains(word)
            else { break }
            if !out.contains(word) { out.append(word) }
        }
        return out
    }

    static let dateShaped = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}"#)

    /// IDs a regex's `ids` group finds in prose, over every match, in order. Only words with a
    /// digit count ("012 and 014" is two), and never a date.
    static func proseIDs(_ text: String, _ re: NSRegularExpression) -> [String] {
        let ns = text as NSString
        var out: [String] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let r = m.range(withName: "ids")
            guard r.location != NSNotFound else { continue }
            for id in ids(in: ns.substring(with: r))
            where id.contains(where: \.isNumber) && !matches(dateShaped, id) && !out.contains(id) {
                out.append(id)
            }
        }
        return out
    }

    static let idToken = try! NSRegularExpression(
        pattern: "[A-Za-z0-9][A-Za-z0-9._-]*(?::[A-Za-z0-9][A-Za-z0-9._-]*)?")

    /// The IDs written in a piece of text, in order and once each: runs of letters, digits,
    /// `.`, `_` and `-` (starting with a letter or digit), with an optional `other-id:` prefix
    /// for a build in another repo. A trailing `.` (the end of a sentence) isn't part of one.
    public static func ids(in text: String) -> [String] {
        let ns = text as NSString
        var out: [String] = []
        for m in idToken.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var id = ns.substring(with: m.range)
            while id.hasSuffix(".") { id.removeLast() }
            if !id.isEmpty && !out.contains(id) { out.append(id) }
        }
        return out
    }

    /// The heading's display name if it matches: the named group `name`, else the heading.
    static func groupName(_ heading: String, _ re: NSRegularExpression) -> String? {
        let ns = heading as NSString
        guard let m = re.firstMatch(in: heading, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let r = m.range(withName: "name")
        return r.location != NSNotFound ? ns.substring(with: r).trimmingCharacters(in: .whitespaces) : heading
    }

    /// A heading whose text starts with `name` and the lines under it, up to the next heading of
    /// the same or a higher level (as `WorkflowEngine.section`), as a range of line indices. The
    /// heading is included: it can be the group its tables belong to.
    static func sectionRange(_ lines: [String], _ name: String) -> Range<Int>? {
        let want = name.lowercased().trimmingCharacters(in: .whitespaces)
        guard let start = lines.firstIndex(where: { heading($0).map { $0.text.lowercased().hasPrefix(want) } ?? false }),
            let level = heading(lines[start])?.level
        else { return nil }
        var end = start + 1
        while end < lines.count {
            if let h = heading(lines[end]), h.level <= level { break }
            end += 1
        }
        return start..<end
    }

    static func heading(_ line: String) -> (level: Int, text: String)? {
        let hashes = line.prefix { $0 == "#" }.count
        guard hashes > 0, hashes <= 6, line.dropFirst(hashes).first == " " else { return nil }
        return (hashes, line.dropFirst(hashes).trimmingCharacters(in: .whitespaces))
    }

    /// "```" or "~~~" (or longer) opening or closing a fenced block.
    static func fenceMarker(_ trimmed: String) -> Substring? {
        for c in ["`", "~"] as [Character] {
            let run = trimmed.prefix { $0 == c }
            if run.count >= 3 { return run }
        }
        return nil
    }

    static let delimiter = try! NSRegularExpression(pattern: #"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"#)

    static func isDelimiter(_ line: String) -> Bool { line.contains("-") && matches(delimiter, line) }

    /// A table row's cells: split on `|`, except `\|` and pipes inside a code span.
    static func cells(_ line: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var code = false
        var escaped = false
        for ch in line.trimmingCharacters(in: .whitespaces) {
            if escaped {
                cur.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "`" {
                code.toggle()
                cur.append(ch)
            } else if ch == "|" && !code {
                out.append(cur)
                cur = ""
            } else {
                cur.append(ch)
            }
        }
        if escaped { cur.append("\\") }
        out.append(cur)
        // Outer pipes are optional: drop the empty cells they leave.
        if out.count > 1, out.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { out.removeFirst() }
        if out.count > 1, out.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { out.removeLast() }
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static let link = try! NSRegularExpression(pattern: #"!?\[([^\]]*)\]\([^)]*\)"#)

    /// A cell or heading as plain text: links become their text; emphasis, strikethrough and
    /// code marks go; whitespace is collapsed.
    public static func plain(_ s: String) -> String {
        let ns = s as NSString
        let unlinked = link.stringByReplacingMatches(
            in: s, range: NSRange(location: 0, length: ns.length), withTemplate: "$1")
        return unlinked.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "~~", with: "").replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "`", with: "")
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }
}

// MARK: - Reading it from git

public enum RoadmapReader {
    /// The ref to read the roadmap from: the branch status judges "merged" against. That's
    /// origin's default when it contains the local default (it's fresher: nobody pulls main
    /// while on a build branch), else the local default. Never what's checked out.
    static func ref(_ git: GitReader) -> (ref: String, fromOrigin: Bool)? {
        let local = git.mainBranch()
        let hasLocal = local != "HEAD"
        let upstream = git.originDefault()
        switch (hasLocal, upstream) {
        case (true, let up?): return git.isMerged(local, into: up) ? (up, true) : (local, false)
        case (true, nil): return (local, false)
        case (false, let up?): return (up, true)
        case (false, nil): return nil
        }
    }

    /// Where the roadmap would be read from, and the file's blob ID there (nil when it's
    /// missing). Cheap: a caller re-reads only when the blob changes.
    public struct Source: Sendable, Equatable {
        public var ref: String
        public var fromOrigin: Bool
        public var blob: String?
    }

    public static func source(repo: String, spec: RoadmapSpec) -> Source? {
        let git = GitReader(repo: PathMatch.normalize(repo))
        guard let (ref, fromOrigin) = ref(git) else { return nil }
        let blob = git.run(["rev-parse", "--verify", "--quiet", "\(ref):\(spec.file)"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Source(ref: ref, fromOrigin: fromOrigin, blob: blob.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// When the clone last fetched: how fresh a roadmap read from origin is.
    public static func fetchedAt(repo: String) -> Date? { GitReader(repo: PathMatch.normalize(repo)).fetchedAt() }

    /// The ref shown for a file read with `--worktree`.
    public static let worktreeRef = "the working tree"

    /// The most a roadmap file may hold. More than other files (`WorkflowEngine.maxFile`): a
    /// roadmap keeps every build, done ones too, so it only grows. Parsing it and building the
    /// graph takes about a third of a second per MB, and the app does that off the main thread,
    /// only when the file's blob changes.
    public static let maxFile = 1024 * 1024

    /// What to do about a roadmap over `maxFile`. `section` doesn't help: the limit is on the
    /// whole file, which is read before any section is taken.
    static let tooBigHint = "Move finished builds to a file the roadmap config doesn't read, and remove every link to or from them in what's left (depends and order cells, links-table rows): a link to a build that isn't in the file reads as unknown, and blocks a build still to do."

    static func tooBig(_ file: String, _ bytes: Int, limit: Int, hint: String) -> RoadmapProblem {
        .init(message: "\(file) is \(bytes / 1024) KB; the limit is \(limit / 1024) KB", hint: hint)
    }

    /// A file as it is on disk (`--worktree`): its text, the blob ID git would give it, and its size.
    static func worktreeText(
        repo: String, file: String, limit: Int, hint: String
    ) -> Result<(text: String, blob: String, bytes: Int), RoadmapProblem> {
        let path = (PathMatch.normalize(repo) as NSString).appendingPathComponent(file)
        guard let data = FileManager.default.contents(atPath: path) else {
            return .failure(.init(message: "\(file) isn't in the working tree", hint: "Check the path in .chiefstew.json."))
        }
        guard data.count <= limit else { return .failure(tooBig(file, data.count, limit: limit, hint: hint)) }
        let blob = GitReader(repo: PathMatch.normalize(repo)).run(["hash-object", "--", file])?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .success((String(decoding: data, as: UTF8.self), blob, data.count))
    }

    public static func read(repo: String, spec: RoadmapSpec) -> Result<Roadmap, RoadmapProblem> {
        if spec.fromWorktree {
            return worktreeText(repo: repo, file: spec.file, limit: maxFile, hint: tooBigHint).map { t in
                var roadmap = RoadmapParser.parse(t.text, spec)
                roadmap.file = spec.file
                roadmap.ref = worktreeRef
                roadmap.blob = t.blob
                roadmap.bytes = t.bytes
                return roadmap
            }
        }
        let git = GitReader(repo: PathMatch.normalize(repo))
        guard let (ref, fromOrigin) = ref(git) else {
            return .failure(.init(
                message: "no default branch to read \(spec.file) from",
                hint: "The roadmap is read from main (or master, or origin's default branch), and this repo has none."))
        }
        guard let blob = git.run(["rev-parse", "--verify", "--quiet", "\(ref):\(spec.file)"])?
            .trimmingCharacters(in: .whitespacesAndNewlines), !blob.isEmpty
        else {
            return .failure(.init(
                message: "\(spec.file) isn't on \(ref)",
                hint: "The roadmap is read from \(ref) in git, so it must be committed there. Check the path in .chiefstew.json."))
        }
        let bytes = git.run(["cat-file", "-s", blob]).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        guard bytes <= maxFile else { return .failure(tooBig(spec.file, bytes, limit: maxFile, hint: tooBigHint)) }
        guard let text = git.run(["cat-file", "blob", blob]) else {
            return .failure(.init(message: "couldn't read \(spec.file) from \(ref)", hint: nil))
        }
        var roadmap = RoadmapParser.parse(text, spec)
        roadmap.file = spec.file
        roadmap.ref = ref
        roadmap.blob = blob
        roadmap.bytes = bytes
        roadmap.fromOrigin = fromOrigin
        if fromOrigin { roadmap.fetchedAt = git.fetchedAt() }
        return .success(roadmap)
    }
}

// MARK: - Joined with status

/// The roadmap with what status knows laid over it: what the window shows. Status wins for any
/// build it reports; the file supplies the rest. Nothing is inferred: groups keep the file's
/// order, and no group is labelled beyond its own name and counts.
public struct RoadmapPlan: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public var row: Roadmap.Row
        /// Status reports this build, so it's shown live from status, whatever the file says.
        public var live: Bool
    }

    public struct Group: Sendable, Equatable {
        public var name: String
        public var entries: [Entry]
        public var done: Int
        /// Planned, next and in progress (live or not).
        public var toDo: Int
        /// The newest `done` date in the group.
        public var latest: Date?
    }

    /// Builds status reports that are on the roadmap, by `num`, in the file's order.
    public var live: [String] = []
    /// Rows the file marks in progress that status doesn't report: the two disagree.
    public var disagreements: [Roadmap.Row] = []
    public var upNext: [Roadmap.Row] = []
    /// Groups with something still to do, in the file's order.
    public var groups: [Group] = []
    /// Groups with nothing to do and something done, newest first.
    public var shipped: [Group] = []
    /// Folded and dropped rows: hidden unless asked for.
    public var hidden: [Roadmap.Row] = []

    /// `liveNums`: the `num` of every build status reports (not merged).
    public static func join(_ roadmap: Roadmap, liveNums: Set<String>) -> RoadmapPlan {
        var plan = RoadmapPlan()
        for group in roadmap.groups {
            var g = Group(name: group.name, entries: [], done: 0, toDo: 0, latest: nil)
            for row in group.rows {
                let live = row.num.map(liveNums.contains) ?? false
                switch row.status {
                case .folded where !live, .dropped where !live:
                    plan.hidden.append(row)
                    continue
                case .done where !live:
                    g.done += 1
                    if let d = row.date, d > (g.latest ?? .distantPast) { g.latest = d }
                default:
                    g.toDo += 1
                }
                if live, let num = row.num { plan.live.append(num) }
                if !live && row.status == .active { plan.disagreements.append(row) }
                if !live && row.status == .next { plan.upNext.append(row) }
                g.entries.append(Entry(row: row, live: live))
            }
            if g.entries.isEmpty { continue }
            if g.toDo == 0 { plan.shipped.append(g) } else { plan.groups.append(g) }
        }
        // Newest first; groups without dates keep the file's order, after the dated ones.
        let dated = plan.shipped.enumerated().sorted { a, b in
            switch (a.element.latest, b.element.latest) {
            case let (x?, y?): return x != y ? x > y : a.offset < b.offset
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return a.offset < b.offset
            }
        }
        plan.shipped = dated.map(\.element)
        return plan
    }
}
