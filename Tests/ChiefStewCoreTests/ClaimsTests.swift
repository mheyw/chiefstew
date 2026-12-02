@testable import ChiefStewCore
import Foundation
import Testing

// Claims (contract § 4d, from v0.2.22): who has a build, from the plan or a claims source; who
// "me" is; `ready` per person; claimed-but-not-started builds; stale claims in `check`. Every
// name and ID here is invented.

private func git(_ dir: URL, _ args: String...) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", dir.path] + args
    p.environment = [
        "GIT_AUTHOR_NAME": "Sam Lee", "GIT_AUTHOR_EMAIL": "sam@example.com", "GIT_COMMITTER_NAME": "Sam Lee",
        "GIT_COMMITTER_EMAIL": "sam@example.com", "HOME": NSTemporaryDirectory(),
    ]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
}

private func write(_ dir: URL, _ path: String, _ text: String) throws {
    let url = dir.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func commit(_ repo: URL, _ message: String) throws {
    try git(repo, "add", ".")
    try git(repo, "commit", "-q", "-m", message)
}

private func line(_ name: String, _ title: String, _ extra: String = "") -> String {
    #"{"apiVersion":"chiefstew/v1","kind":"Build","metadata":{"name":"\#(name)"},"spec":{"title":"\#(title)"\#(extra)}}"#
}

private func claimsSpec(_ json: [String: Any]) throws -> ClaimsSpec { try ClaimsSpec.parse(json).get().spec }

private func row(_ num: String, started: Bool? = nil, lastCommitAt: String = "2026-11-01T10:00:00Z") throws -> BuildRow {
    let s = started.map { #","started":\#($0)"# } ?? ""
    let json = #"{"num":"\#(num)","slug":"s\#(num)","branch":"feature/\#(num)","state":"Build","lastCommitAt":"\#(lastCommitAt)","merged":false\#(s)}"#
    return try JSONDecoder().decode(BuildRow.self, from: Data(json.utf8))
}

private func snapshot(_ rows: [BuildRow]) -> RepoSnapshot {
    var s = RepoSnapshot(path: "/Users/you/my-app")
    s.status = StatusReport(builds: rows)
    return s
}

private let sam = Identity(name: "Sam Lee", email: "sam@example.com", aliases: ["sammy"])

// MARK: - The claims key

@Test func claimsSpecIsAFileACommandOrATable() throws {
    let file = try ClaimsSpec.parse(["file": "docs/claims.jsonl"]).get()
    #expect(file.spec.source == .file("docs/claims.jsonl") && file.spec.columns == nil && file.spec.staleAfterDays == 14)
    #expect(file.warnings.isEmpty)
    #expect(try claimsSpec(["command": ["./scripts/claims.sh"]]).source == .command(["./scripts/claims.sh"]))
    let table = try claimsSpec([
        "file": "docs/claims.md", "columns": ["num": "#", "by": "Claimed by", "at": "Claimed"],
        "unclaimed": "^(unassigned|tbd)$", "staleAfterDays": 30,
    ])
    #expect(table.columns == .init(num: "#", by: "Claimed by", at: "Claimed"))
    #expect(table.unclaimed == "^(unassigned|tbd)$" && table.staleAfterDays == 30)
    #expect(try ClaimsSpec.parse(["file": "c.jsonl", "owner": "x"]).get().warnings.map(\.path) == ["claims.owner"])

    func paths(_ json: Any) -> [String] {
        guard case .failure(let e) = ClaimsSpec.parse(json) else { return [] }
        return e.list.map(\.path)
    }
    #expect(paths(["file": "a", "command": ["b"]]) == ["claims"])
    #expect(paths([String: Any]()) == ["claims"])
    #expect(paths(["file": "/abs/claims.jsonl"]) == ["claims.file"])
    #expect(paths(["file": "docs/claims.md"]) == ["claims.columns"])
    #expect(paths(["command": ["./c.sh"], "columns": ["num": "#", "by": "By"]]) == ["claims.columns"])
    #expect(paths(["file": "c.md", "columns": ["num": "#"]]) == ["claims.columns"])
    #expect(paths(["file": "c.jsonl", "unclaimed": "("]) == ["claims.unclaimed"])
    #expect(paths(["file": "c.jsonl", "staleAfterDays": 0]) == ["claims.staleAfterDays"])
}

@Test func repoConfigReadsClaimsAndABadOneNeverFailsTheLoad() throws {
    let dir = try tempDir()
    try write(dir, ".chiefstew.json", ##"{ v: 1, roadmap: { file: "r.md", columns: { num: "#" } }, claims: { file: "docs/claims.jsonl" } }"##)
    let c = try RepoConfig.load(repo: dir.path).get()
    #expect(c.claims?.source == .file("docs/claims.jsonl") && c.unknownKeys.isEmpty)
    var w = c
    w.fromWorktree = true
    #expect(w.claims?.fromWorktree == true)

    try write(dir, ".chiefstew.json", #"{ v: 1, claims: { file: "docs/claims.md" } }"#)
    let bad = try RepoConfig.load(repo: dir.path).get()
    #expect(bad.claims == nil && bad.claimsProblem?.contains("claims.columns") == true)
}

// MARK: - Reading claims

@Test func claimsLinesTheLastWinsAndNobodyReleases() throws {
    let spec = try claimsSpec(["file": "c.jsonl", "unclaimed": "^unassigned$"])
    let text = """
        {"build": "012", "by": "kai", "at": "2026-11-20"}
        {"build": "013", "by": "Sam Lee"}
        {"build": "012", "by": "ana"}
        {"build": "014", "by": "—"}
        {"build": "015", "by": "Unassigned"}
        {"build": "016", "by": "kai", "at": "soon"}
        {"build": 17, "by": "kai"}
        {"build": "018"}
        not json

        """
    let c = ClaimsParser.jsonl(text, spec: spec)
    #expect(c.read == 6)
    #expect(c.entries["012"] == .init(build: "012", by: "ana", at: nil, line: 3))
    #expect(c.entries["013"]?.by == "Sam Lee")
    #expect(c.entries["014"]?.by == nil && c.entries["015"]?.by == nil)
    #expect(c.entries["016"]?.by == "kai" && c.entries["016"]?.at == nil)
    #expect(c.warnings.map(\.line) == [6])
    #expect(c.skipped.map(\.line) == [7, 8, 9])
}

@Test func aClaimsTableIsReadByItsColumns() throws {
    let spec = try claimsSpec(["file": "c.md", "columns": ["num": "#", "by": "Claimed by", "at": "Claimed"], "unclaimed": "^tbd$"])
    let text = """
        # Claims

        | Note | Other |
        | ---- | ----- |
        | x    | y     |

        | #   | Slug          | Claimed          | Claimed by |
        | --- | ------------- | ---------------- | ---------- |
        | 012 | checkout_flow | ~2026-11-20      | kai        |
        | 013 | saved_cards   | 2026-11-21 10:00 | **Sam**    |
        | 014 | gift_wrap     |                  | TBD        |
        | —   | (reserved)    |                  | ana        |
        """
    let c = ClaimsParser.table(text, spec: spec)
    #expect(c.entries["012"] == .init(build: "012", by: "kai", at: "2026-11-20", line: 9))
    #expect(c.entries["013"]?.by == "Sam" && c.entries["013"]?.at == "2026-11-21")
    #expect(c.entries["014"] != nil && c.entries["014"]?.by == nil)
    #expect(c.read == 3 && c.skipped.map(\.line) == [12])

    let none = ClaimsParser.table("| a | b |\n| - | - |\n| 1 | 2 |\n", spec: spec)
    #expect(none.read == 0 && none.skipped.first?.message.contains("no table has") == true)
}

private func claimsRepo(_ claims: String, file: String = "docs/claims.jsonl", workflow: Bool = true) throws -> URL {
    let repo = try tempDir().appendingPathComponent("my-app")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    try git(repo, "config", "user.name", "Sam Lee")
    try git(repo, "config", "user.email", "sam@example.com")
    try write(repo, "docs/plan.jsonl", [
        line("011", "Cart summary", #","lifecycle":"done""#),
        line("012", "Checkout flow"),
        line("013", "Saved cards", #","claimedBy":"ana""#),
        line("014", "Gift wrap", #","dependsOn":["012"]"#),
        line("015", "Coupons"),
    ].joined(separator: "\n") + "\n")
    try write(repo, file, claims)
    let wf = workflow ? #", workflow: { builds: { from: "branches", branch: "feature/{num}-{slug}" } }"# : ""
    try write(repo, ".chiefstew.json", #"{ v: 1, plan: { file: "docs/plan.jsonl" }, claims: { file: "\#(file)" }\#(wf) }"#)
    try commit(repo, "init")
    return repo
}

@Test func theClaimsFileIsReadFromGitOrTheWorkingTreeAndACommandPrintsLines() throws {
    let repo = try claimsRepo(#"{"build": "012", "by": "kai"}"# + "\n")
    try write(repo, "docs/claims.jsonl", #"{"build": "012", "by": "ana"}"# + "\n")
    var spec = try claimsSpec(["file": "docs/claims.jsonl"])
    let client = StatusClient(login: LoginEnvironment(node: nil, path: "/usr/bin:/bin", nodeVersion: nil), base: ["HOME": "/tmp"])
    let committed = try ClaimsReader.read(repo: repo.path, spec: spec, client: client).get()
    #expect(committed.entries["012"]?.by == "kai" && committed.ref == "main")
    spec.fromWorktree = true
    #expect(try ClaimsReader.read(repo: repo.path, spec: spec, client: client).get().entries["012"]?.by == "ana")

    guard case .failure(let missing) = ClaimsReader.read(repo: repo.path, spec: try claimsSpec(["file": "docs/nope.jsonl"]), client: client) else {
        Issue.record("expected a problem"); return
    }
    #expect(missing.message == "docs/nope.jsonl isn't on main")

    try write(repo, "scripts/claims.sh", "#!/bin/sh\necho '{\"build\": \"013\", \"by\": \"kai\"}'\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.appendingPathComponent("scripts/claims.sh").path)
    let out = try ClaimsReader.read(repo: repo.path, spec: try claimsSpec(["command": ["./scripts/claims.sh"]]), client: client).get()
    #expect(out.entries["013"]?.by == "kai")
}

// MARK: - Who "me" is

@Test func meIsTheGitNameAndEmailTheNoreplyLoginAndAliases() throws {
    #expect(sam.matches("Sam Lee") && sam.matches("sam lee ") && sam.matches("SAM@example.com"))
    #expect(sam.matches("sammy") && sam.matches("@Sammy"))
    #expect(sam.matches("Sam Lee <someone@else.com>") && sam.matches("S. Lee <sam@example.com>"))
    #expect(!sam.matches("kai") && !sam.matches("Sam"))
    let noreply = Identity(name: "Sam", email: "123+sam-l@users.noreply.github.com")
    #expect(noreply.matches("sam-l") && noreply.matches("@sam-l"))
    #expect(Identity(email: "sam-l@users.noreply.github.com").matches("sam-l"))
    #expect(Identity().isEmpty && !Identity().matches(""))
    #expect(sam.description == "Sam Lee, sam@example.com (aliases: sammy)")

    let repo = try tempDir()
    try git(repo, "init", "-q")
    try git(repo, "config", "user.name", "Kai Moss")
    let read = Identity.read(repo: repo.path, aliases: ["kai"])
    #expect(read.name == "Kai Moss" && read.aliases == ["kai"])
}

@Test func aliasesAreChiefStewsOwnSetting() throws {
    let suite = "chiefstew-tests-\(UUID().uuidString)"
    let d = try #require(UserDefaults(suiteName: suite))
    defer { d.removePersistentDomain(forName: suite) }
    #expect(Aliases.load(d).isEmpty)
    Aliases.save(["sammy", " Sammy ", "", "sam-l"], to: d)
    #expect(Aliases.load(d) == ["sammy", "sam-l"])
    Aliases.save([], to: d)
    #expect(d.object(forKey: Aliases.key) == nil)
}

// MARK: - From the plan

@Test func thePlanCanSayWhoClaimedABuild() throws {
    let p = PlanParser.jsonl([
        line("012", "Checkout flow", #","claimedBy":"kai","claimedAt":"2026-11-20""#),
        line("013", "Saved cards", #","claimedBy":"—","claimedAt":"later""#),
    ].joined(separator: "\n"))
    #expect(p.builds[0].spec.claimedBy == "kai" && p.builds[0].spec.claimedAt == "2026-11-20")
    #expect(p.builds[1].spec.claimedBy == nil)
    #expect(p.warnings.map(\.message) == ["spec.claimedAt \"later\" isn't ISO 8601 or YYYY-MM-DD"])

    let text = """
        ## Order of work

        | #   | Claimed by |
        | --- | ---------- |
        | 013 | ana        |
        | 014 | ana        |

        ## Stage 2

        | #   | Build | Status  | Claimed by |
        | --- | ----- | ------- | ---------- |
        | 012 | b     | Planned | kai        |
        | 013 | c     | Planned | —          |
        | 014 | d     | Planned | **lee**    |
        """
    let json: [String: Any] = [
        "file": "r.md", "columns": ["num": "#", "name": "Build", "status": "Status", "claimedBy": "Claimed by"],
        "status": ["planned": "^Planned"], "depends": ["section": "Order of work"],
    ]
    let r = RoadmapParser.parse(text, try RoadmapSpec.parse(json).get())
    #expect(r.claimedBy == ["013": "ana", "014": "ana"])
    let by = PlanParser.builds(from: r).builds.map(\.spec.claimedBy)
    // A row's own cell wins; a blank one falls back to the links tables.
    #expect(by == ["kai", "ana", "lee"])
}

@Test func aRoadmapClaimedAtColumnDatesTheClaim() throws {
    let text = """
        ## Order of work

        | #   | Claimed by | Claimed on |
        | --- | ---------- | ---------- |
        | 013 | ana        | 2026-11-02 |

        ## Stage 2

        | #   | Build | Status  | Claimed by | Claimed on       |
        | --- | ----- | ------- | ---------- | ---------------- |
        | 012 | b     | Planned | kai        | since 2026-11-20 |
        | 013 | c     | Planned |            |                  |
        | 014 | d     | Planned | lee        | soon             |
        """
    let json: [String: Any] = [
        "file": "r.md",
        "columns": ["num": "#", "name": "Build", "status": "Status", "claimedBy": "Claimed by", "claimedAt": "Claimed on"],
        "status": ["planned": "^Planned"], "depends": ["section": "Order of work"],
    ]
    let r = RoadmapParser.parse(text, try RoadmapSpec.parse(json).get())
    let builds = PlanParser.builds(from: r).builds
    // The cell's first date; none, no date. A blank row cell falls back to the links tables.
    #expect(builds.map(\.spec.claimedAt) == ["2026-11-20", "2026-11-02", nil])
    #expect(builds.map(\.spec.claimedBy) == ["kai", "ana", "lee"])
}

// MARK: - The graph

private func claimsGraph(me: Identity? = sam, rows: [BuildRow] = []) throws -> BuildGraph {
    let p = PlanParser.jsonl([
        line("010", "Cart", #","lifecycle":"done""#),
        line("011", "Search", #","lifecycle":"done","claimedBy":"kai""#),
        line("012", "Checkout flow"),
        line("013", "Saved cards", #","claimedBy":"ana""#),
        line("014", "Gift wrap", #","claimedBy":"Sam Lee""#),
        line("015", "Coupons", #","claimedBy":"kai""#),
        line("016", "Refunds", #","dependsOn":["012"]"#),
        line("017", "Wallets"),
        line("018", "Invoices", #","lifecycle":"backlog""#),
    ].joined(separator: "\n"))
    let claims = ClaimsParser.jsonl([
        #"{"build": "012", "by": "kai", "at": "2026-10-01"}"#,
        #"{"build": "015", "by": ""}"#,
        #"{"build": "016", "by": "sammy", "at": "2026-11-28"}"#,
        #"{"build": "017", "by": "Ana"}"#,
        #"{"build": "018", "by": "kai", "at": "2026-09-01"}"#,
        #"{"build": "010", "by": "ana"}"#,
        #"{"build": "099", "by": "kai"}"#,
        #"{"build": "098", "by": ""}"#,
    ].joined(separator: "\n"), spec: try claimsSpec(["file": "c.jsonl"]))
    return BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot(rows), claims: claims, me: me)
}

@Test func claimsAreALayerOverReadyAndTheSourceWins() throws {
    let g = try claimsGraph()
    func claim(_ id: String) -> Claim? { g.build(id)?.status?.claim }
    #expect(claim("012") == Claim(by: "kai", at: "2026-10-01", source: .claims, mine: false))
    #expect(claim("013") == Claim(by: "ana", source: .plan, mine: false))
    #expect(claim("014") == Claim(by: "Sam Lee", source: .plan, mine: true))
    // The source says nobody: that releases the plan's claim.
    #expect(claim("015") == nil)
    #expect(claim("016")?.mine == true && claim("016")?.source == .claims)
    // Done builds carry no claim, from either side.
    #expect(claim("010") == nil && claim("011") == nil)
    #expect(g.claimsOnClosed == 1)
    #expect(g.claimsNotInPlan == ["099"])
    #expect(g.claimConflicts == [.init(build: "015", plan: "kai", claims: nil)])

    // Ready is the same for everyone.
    #expect(g.ready.map(\.id) == ["012", "013", "014", "015", "017"])
    #expect(g.ready(everyone: false).map(\.id) == ["014", "015"])
    #expect(g.ready(everyone: true).map(\.id) == ["014", "015", "013", "017", "012"])
    #expect(g.claimNotes(everyone: false, me: sam) == [
        "3 ready builds are claimed by others (ana 2, kai 1): chiefstew ready --everyone lists them.",
    ])
    #expect(g.claimNotes(everyone: true, me: sam, repoLabel: "my-app") == [
        "my-app: Yours (1): 014 Gift wrap",
        "my-app: Unclaimed (1): 015 Coupons",
        "my-app: ana (2): 013 Saved cards, 017 Wallets",
        "my-app: kai (1): 012 Checkout flow",
    ])
}

@Test func withNoIdentityNothingIsMineAndItSaysSo() throws {
    let g = try claimsGraph(me: Identity())
    #expect(g.ready(everyone: false).map(\.id) == ["015"])
    #expect(g.claimNotes(everyone: false, me: Identity()).first == "No git identity here (user.name, user.email), so no claim counts as yours.")
}

@Test func withNoClaimsReadyIsUnchanged() throws {
    let p = PlanParser.jsonl([line("012", "Checkout flow"), line("013", "Saved cards")].joined(separator: "\n"))
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([]), me: sam)
    #expect(g.ready(everyone: false) == g.ready && g.ready(everyone: true) == g.ready)
    #expect(g.claimNotes(everyone: false, me: sam).isEmpty && g.unstarted.isEmpty)
    #expect(!BuildList(items: g.builds).json().contains("claim"))
}

@Test func aBranchWithNothingOfItsOwnIsClaimedNotStarted() throws {
    let g = try claimsGraph(rows: [try row("013", started: false, lastCommitAt: "2026-10-15T09:00:00Z"), try row("017")])
    let s = try #require(g.build("013")?.status)
    #expect(s.started == false && s.live)
    #expect(s.condition("Ready") == Condition(type: "Ready", status: .false, reason: "Live", message: "claimed, not started"))
    #expect(g.build("017")?.status?.started == nil)
    #expect(g.build("017")?.status?.condition("Ready")?.message == "in progress: Build")
    let json = BuildList(items: [g.build("013")!]).json()
    #expect(json.contains(#""started" : false"#) && json.contains(#""source" : "plan""#))
}

@Test func staleClaimsAreClaimsWithNoWorkOlderThanTheThreshold() throws {
    // 012 (kai, dated) has no branch; 013 (ana, undated) has a branch with nothing of its own;
    // 014 is live and started; 016 is mine but waits on 012, so it isn't taken on yet; 017 has
    // no date; 018 is in the backlog. Only the claimed stage can go stale.
    let g = try claimsGraph(rows: [try row("013", started: false, lastCommitAt: "2026-10-15T09:00:00Z"), try row("014")])
    #expect(g.unstarted.map(\.build) == ["012", "013", "017"])
    #expect(g.build("016")?.status?.stage == .planned && g.build("016")?.status?.claim?.mine == true)
    let now = iso("2026-12-02T12:00:00Z")
    // An empty branch's last commit is main's, so only a claim's `at` dates it: 013 can't be aged.
    #expect(g.unstarted[1].branch == "feature/013" && g.unstarted[1].since == nil)
    #expect(g.staleClaims(after: 14, now: now).map(\.build) == ["012"])
    #expect(g.staleClaims(after: 70, now: now).isEmpty)
}

@Test func aLiveBranchWithNothingOfItsOwnIsUnstartedEvenUnclaimed() throws {
    let p = PlanParser.jsonl(line("012", "Checkout flow"))
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([try row("012", started: false)]))
    #expect(g.unstarted == [.init(build: "012", claim: nil, since: nil, branch: "feature/012")])
    #expect(g.build("012")?.status?.stage == .claimed)
}

// MARK: - check

@Test func checkExplainsClaimsAndListsStaleOnes() throws {
    let repo = try claimsRepo([
        #"{"build": "012", "by": "kai", "at": "2026-10-01"}"#,
        #"{"build": "014", "by": "sammy", "at": "2026-11-30"}"#,
        #"{"build": "011", "by": "kai"}"#,
        #"{"build": "099", "by": "kai"}"#,
        #"{"build": "013", "by": "kai"}"#,
        #"{"build": "015", "by": "Sam Lee"}"#,
        "not json",
    ].joined(separator: "\n") + "\n")
    let r = WorkflowCheck.run(repo: repo.path, aliases: ["sammy"], now: iso("2026-12-02T12:00:00Z"))
    let text = r.text
    #expect(text.contains("Claims · from docs/claims.jsonl on main"))
    #expect(text.contains("✓ 6 lines read, for 6 builds; 1 not read"))
    #expect(text.contains("line 7: not a JSON object"))
    #expect(text.contains("You: Sam Lee, sam@example.com (aliases: sammy)"))
    #expect(text.contains("4 builds claimed: 2 yours, 2 others'"))
    #expect(text.contains("1 claim names a build not in the plan (ignored): 099"))
    #expect(text.contains("1 claim is on builds that are done, folded or dropped (ignored)"))
    #expect(text.contains("013: the plan says ana, the claims source says kai"))
    #expect(text.contains("⚠ Claimed over 14 days ago, not started (1):"))
    #expect(text.contains("012 Checkout flow: kai, since 2026-10-01 (62 days), no branch"))
    #expect(text.contains("2 claims with no work on them have no date"))
    // A line that isn't a claim fails check; stale claims alone don't.
    #expect(!r.ok)

    try write(repo, "docs/claims.jsonl", #"{"build": "012", "by": "kai", "at": "2026-10-01"}"# + "\n")
    try commit(repo, "fix")
    #expect(WorkflowCheck.run(repo: repo.path, now: iso("2026-12-02T12:00:00Z")).ok)
}

@Test func withoutAWorkflowCheckDoesntGuessWhichClaimsAreStale() throws {
    let repo = try claimsRepo(#"{"build": "012", "by": "kai", "at": "2026-10-01"}"# + "\n", workflow: false)
    let r = WorkflowCheck.run(repo: repo.path, now: iso("2026-12-02T12:00:00Z"))
    #expect(r.ok)
    #expect(r.text.contains("Stale claims aren't listed: check reads status only from a workflow description"))
    #expect(!r.text.contains("Claimed over"))
}

@Test func aClaimsKeyWithNoPlanIsReported() throws {
    let dir = try tempDir()
    try write(dir, ".chiefstew.json", #"{ v: 1, claims: { file: "docs/claims.jsonl" } }"#)
    #expect(WorkflowCheck.run(repo: dir.path).text.contains("⚠ claims is set, but there's no plan or roadmap"))
    try write(dir, ".chiefstew.json", #"{ v: 1, claims: { file: "docs/claims.md" } }"#)
    let r = WorkflowCheck.run(repo: dir.path)
    #expect(!r.ok && r.text.contains("✗ claims in .chiefstew.json: claims.columns"))
}

@Test func checkReportsABrokenClaimsKey() throws {
    let repo = try claimsRepo("")
    try write(repo, ".chiefstew.json", #"{ v: 1, plan: { file: "docs/plan.jsonl" }, claims: { file: "docs/claims.md" } }"#)
    let r = WorkflowCheck.run(repo: repo.path)
    #expect(!r.ok && r.text.contains("✗ claims in .chiefstew.json: claims.columns"))
}

// MARK: - The engine and the panel

@Test func theEngineMarksABranchWithNothingOfItsOwnNotStarted() throws {
    let repo = try tempDir().appendingPathComponent("my-app")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    try write(repo, "README.md", "x")
    try commit(repo, "init")
    // A branch with no commits of its own looks merged to git, so only a checked-out one (or a
    // repo with a `merged` rule) is in flight at all.
    let claimed = repo.deletingLastPathComponent().appendingPathComponent("wt-012")
    try git(repo, "worktree", "add", "-q", "-b", "feature/012-claimed", claimed.path, "main")
    try git(repo, "checkout", "-q", "-b", "feature/013-working", "main")
    try write(repo, "work.txt", "work")
    try commit(repo, "work")
    try git(repo, "checkout", "-q", "main")
    // Checked out, nothing committed, but an edit to a tracked file: that's work.
    let wt = repo.deletingLastPathComponent().appendingPathComponent("wt-014")
    try git(repo, "worktree", "add", "-q", "-b", "feature/014-editing", wt.path, "main")
    try write(wt, "README.md", "edited")

    let spec = try WorkflowSpec.parse(["builds": ["from": "branches", "branch": "feature/{num}-{slug}"]]).get()
    let rows = Dictionary(WorkflowEngine(repo: repo.path, spec: spec).run().report.builds.map { ($0.num, $0) }, uniquingKeysWith: { a, _ in a })
    #expect(rows["012"]?.started == false)
    #expect(rows["013"]?.started == nil)
    #expect(rows["014"]?.started == nil)
}

@Test func thePanelListsClaimedNotStartedApart() throws {
    let snap = snapshot([try row("012", started: false), try row("013")])
    let board = Board.make(repos: [snap], agents: [], now: iso("2026-12-02T12:00:00Z"))
    #expect(board.claimed.map(\.num) == ["012"])
    #expect(board.inProgress.map(\.num) == ["013"])
}

// MARK: - Stage

@Test func everyBuildHasAStageTheFirstThatApplies() throws {
    var review = try row("019")
    review.gates = [GateInfo(gate: "review", status: "waiting")]
    let p = PlanParser.jsonl([
        line("010", "Cart", #","lifecycle":"done""#),
        line("011", "Search", #","lifecycle":"dropped""#),
        line("012", "Checkout flow"),
        line("013", "Saved cards", #","claimedBy":"kai""#),
        line("014", "Gift wrap", #","dependsOn":["012"],"claimedBy":"kai""#),
        line("015", "Coupons", #","lifecycle":"backlog""#),
        line("016", "Refunds"),
        line("017", "Wallets", #","lifecycle":"done""#),
        line("019", "Receipts"),
    ].joined(separator: "\n"))
    let g = BuildGraph.make(
        plan: p, repoID: "my-app", snapshot: snapshot([try row("016", started: false), try row("017"), review]), me: sam)
    let stages = Dictionary(g.builds.map { ($0.id, $0.status?.stage) }, uniquingKeysWith: { a, _ in a })
    #expect(stages == [
        "010": .done, "011": .dropped, "012": .ready, "013": .claimed,
        // Claimed before it's ready: still waiting on the plan.
        "014": .planned, "015": .backlog, "016": .claimed,
        // Live wins over the plan's done.
        "017": .inProgress, "019": .inReview,
    ])
    #expect(BuildList(items: [g.build("013")!]).json().contains(#""stage" : "claimed""#))
}

// MARK: - The branch as a claim

@Test func theBranchIsTheLastSourceOfAClaim() throws {
    // A status command can name who claimed an empty branch; the engine doesn't guess.
    var theirs = try row("012", started: false)
    theirs.claimedBy = "Kai Moss"
    // `mine` says who wrote any commit; the claim is mine only if it names me.
    theirs.mine = true
    var mine = try row("013")
    mine.claimedBy = "Sam Lee"
    var named = try row("014", started: false)
    named.claimedBy = "Kai Moss"
    let p = PlanParser.jsonl([
        line("012", "Checkout flow"), line("013", "Saved cards"), line("014", "Gift wrap", #","claimedBy":"ana""#),
    ].joined(separator: "\n"))
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([theirs, mine, named]), me: sam)
    #expect(g.build("012")?.status?.claim == Claim(by: "Kai Moss", source: .branch, mine: false))
    #expect(g.build("013")?.status?.claim == Claim(by: "Sam Lee", source: .branch, mine: true))
    // The plan wins over the branch.
    #expect(g.build("014")?.status?.claim?.by == "ana")
}

@Test func theEngineNamesWhoStartedABranchButNotAnEmptyOne() throws {
    let repo = try tempDir().appendingPathComponent("my-app")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    try git(repo, "config", "user.email", "sam@example.com")
    func commitAs(_ name: String, _ email: String, _ message: String) throws {
        try git(repo, "add", ".")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", repo.path, "-c", "user.name=\(name)", "-c", "user.email=\(email)", "commit", "-q", "-m", message]
        p.environment = ["HOME": NSTemporaryDirectory(), "GIT_COMMITTER_NAME": name, "GIT_COMMITTER_EMAIL": email]
        try p.run()
        p.waitUntilExit()
    }
    // Kai's commit is main's last; Sam then cuts 012 from it and commits nothing.
    try write(repo, "README.md", "x")
    try commitAs("Kai Moss", "kai@example.com", "docs")
    let wt = repo.deletingLastPathComponent().appendingPathComponent("wt-012")
    try git(repo, "worktree", "add", "-q", "-b", "feature/012-checkout", wt.path, "main")
    // Kai starts 013 with a commit of its own.
    try git(repo, "checkout", "-q", "-b", "feature/013-cards", "main")
    try write(repo, "cards.txt", "x")
    try commitAs("Kai Moss", "kai@example.com", "cards")
    try git(repo, "checkout", "-q", "main")

    let spec = try WorkflowSpec.parse(["builds": ["from": "branches", "branch": "feature/{num}-{slug}"]]).get()
    let rows = Dictionary(WorkflowEngine(repo: repo.path, spec: spec).run().report.builds.map { ($0.num, $0) }, uniquingKeysWith: { a, _ in a })
    // An empty branch's tip is main's, so it names no one: not Kai, who only wrote main's commit.
    #expect(rows["012"]?.started == false && rows["012"]?.claimedBy == nil && rows["012"]?.mine == nil)
    #expect(rows["013"]?.started == nil && rows["013"]?.claimedBy == "Kai Moss" && rows["013"]?.mine == false)
}

@Test func aRepoThatCommitsClaimsNamesAndDatesEmptyBranches() throws {
    let repo = try tempDir().appendingPathComponent("my-app")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    try git(repo, "config", "user.email", "sam@example.com")
    try write(repo, "README.md", "x")
    try commit(repo, "init")
    // Kai claims 012 with a commit on main and cuts the branch from it.
    try write(repo, "docs/claims.md", "012\n")
    try git(repo, "add", ".")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", repo.path, "-c", "user.name=Kai Moss", "-c", "user.email=kai@example.com", "commit", "-q", "-m", "claim 012 checkout"]
    p.environment = ["HOME": NSTemporaryDirectory(), "GIT_COMMITTER_NAME": "Kai Moss", "GIT_COMMITTER_EMAIL": "kai@example.com",
                     "GIT_AUTHOR_DATE": "2026-11-20T09:00:00Z", "GIT_COMMITTER_DATE": "2026-11-20T09:00:00Z"]
    try p.run()
    p.waitUntilExit()
    let wt = repo.deletingLastPathComponent().appendingPathComponent("wt-012")
    try git(repo, "worktree", "add", "-q", "-b", "feature/012-checkout", wt.path, "main")

    let base: [String: Any] = ["builds": ["from": "branches", "branch": "feature/{num}-{slug}"]]
    func row012(_ extra: [String: Any]) throws -> BuildRow? {
        let spec = try WorkflowSpec.parse(base.merging(extra) { _, n in n }).get()
        return WorkflowEngine(repo: repo.path, spec: spec).run().report.builds.first { $0.num == "012" }
    }
    // Without the rule, the tip says nothing; with it, the claim commit is the claim.
    #expect(try row012([:])?.claimedBy == nil)
    let r = try #require(try row012(["claimCommit": ["subject": "^claim \\d+"]]))
    #expect(r.started == false && r.claimedBy == "Kai Moss" && r.mine == false)
    #expect(r.claimedAt == iso("2026-11-20T09:00:00Z"))
    // A subject that doesn't match: still no one.
    #expect(try row012(["claimCommit": ["subject": "^take "]])?.claimedBy == nil)

    // Dated, so it can go stale.
    let g = BuildGraph.make(plan: PlanParser.jsonl(line("012", "Checkout flow")), repoID: "my-app", snapshot: snapshot([r]), me: sam)
    #expect(g.build("012")?.status?.claim?.source == .branch && g.build("012")?.status?.claim?.at != nil)
    #expect(g.staleClaims(after: 7, now: iso("2026-12-02T12:00:00Z")).map(\.build) == ["012"])
}

@Test func claimCommitIsForBranchBuildsAndNeedsASubject() {
    func paths(_ extra: [String: Any], from: [String: Any] = ["from": "branches", "branch": "feature/{num}-{slug}"]) -> [String] {
        guard case .failure(let e) = WorkflowSpec.parse((["builds": from] as [String: Any]).merging(extra) { _, n in n }) else { return [] }
        return e.list.map(\.path)
    }
    #expect(paths(["claimCommit": ["subject": "^claim"]]).isEmpty)
    #expect(paths(["claimCommit": [String: Any]()]) == ["workflow.claimCommit"])
    #expect(paths(["claimCommit": ["subject": "("]]) == ["workflow.claimCommit.subject"])
    #expect(paths(["claimCommit": ["subject": "^claim"]], from: ["from": "folders", "folder": "docs/{num}_{slug}"]) == ["workflow.claimCommit"])
}

// MARK: - Definition of ready

@Test func theDefinitionOfReadyIsFieldsABuildMustHave() throws {
    let parsed = ReadyCriteria.parse(["requires": ["summary", "labels.size", "estimate", "labels."], "when": "x"])
    #expect(parsed.requires == ["summary", "labels.size"])
    #expect(parsed.warnings.map(\.path) == ["ready.when", "ready.requires", "ready.requires"])

    let p = PlanParser.jsonl([
        line("012", "Checkout flow", #","summary":"Pay in one step""#).replacingOccurrences(of: #""name":"012"}"#, with: #""name":"012","labels":{"size":"M"}}"#),
        line("013", "Saved cards", #","summary":" ""#),
        line("014", "Gift wrap", #","hold":"waits for the sandbox""#),
        line("015", "Coupons", #","dependsOn":["013"]"#),
    ].joined(separator: "\n"))
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([]), requires: parsed.requires)
    #expect(g.build("012")?.status?.condition("Ready")?.status == .true)
    #expect(g.build("013")?.status?.condition("Ready") == Condition(
        type: "Ready", status: .false, reason: "NotRefined", message: "not refined: no summary, no labels.size"))
    // A hold is the reason the owner stated, so it comes first; Blocked is untouched.
    #expect(g.build("014")?.status?.condition("Ready")?.reason == "Held")
    #expect(g.build("015")?.status?.condition("Ready")?.reason == "NotRefined")
    #expect(g.build("015")?.status?.condition("Blocked")?.status == .true)
    #expect(g.build("013")?.status?.stage == .planned)
}

@Test func aRoadmapMeetsTheDefinitionOfReadyThroughLabelColumns() throws {
    let text = """
        | #   | Build | Status  | Size |
        | --- | ----- | ------- | ---- |
        | 012 | a     | Planned | M    |
        | 013 | b     | Planned | —    |
        """
    let json: [String: Any] = [
        "file": "r.md", "columns": ["num": "#", "name": "Build", "status": "Status", "labels": ["size": "Size"]],
        "status": ["planned": "^Planned"],
    ]
    let builds = PlanParser.builds(from: RoadmapParser.parse(text, try RoadmapSpec.parse(json).get())).builds
    #expect(builds.map(\.metadata.labels) == [["size": "M"], nil])
    guard case .failure(let e) = RoadmapSpec.parse(json.merging(["columns": ["num": "#", "labels": ["size": ""]]]) { _, n in n }) else {
        Issue.record("expected a problem"); return
    }
    #expect(e.list.map(\.path) == ["roadmap.columns.labels"])
}

@Test func checkShowsTheDefinitionOfReadyAndStages() throws {
    let repo = try claimsRepo("")
    try write(repo, ".chiefstew.json", #"{ v: 1, plan: { file: "docs/plan.jsonl" }, ready: { requires: ["summary"] }, workflow: { builds: { from: "branches", branch: "feature/{num}-{slug}" } } }"#)
    let text = WorkflowCheck.run(repo: repo.path).text
    #expect(text.contains("Definition of ready: every build needs summary"))
    #expect(text.contains("Not refined, so not ready (4):"))
    #expect(text.contains("012 Checkout flow: not refined: no summary"))
    #expect(text.contains("Stages: 4 planned, 1 done"))
    #expect(Stage.allCases.count == 8)
}

// MARK: - Rank (v0.2.23)

@Test func rankIsANumberLowerFirst() {
    let p = PlanParser.jsonl([
        line("012", "Checkout flow", #","rank":2"#),
        line("013", "Saved cards", #","rank":1.5"#),
        line("014", "Gift wrap", #","rank":"high""#),
        line("015", "Coupons", #","rank":true"#),
    ].joined(separator: "\n"))
    #expect(p.builds.map(\.spec.rank) == [2, 1.5, nil, nil])
    #expect(p.warnings.map(\.line) == [3, 4])
    #expect(BuildList(items: [p.builds[1]]).json().contains(#""rank" : 1.5"#))
}

@Test func readySortsByRankEqualRanksKeepPlanOrderAndTheUnrankedGoLast() throws {
    let p = PlanParser.jsonl([
        line("011", "Search"),
        line("012", "Checkout flow", #","rank":2"#),
        line("013", "Saved cards", #","rank":1"#),
        line("014", "Gift wrap", #","rank":2"#),
        line("015", "Coupons", #","rank":1,"claimedBy":"kai""#),
        line("016", "Refunds", #","claimedBy":"Sam Lee""#),
    ].joined(separator: "\n"))
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([]), me: sam)
    // Ready itself stays in plan order; the list `ready` prints is by rank.
    #expect(g.ready.map(\.id) == ["011", "012", "013", "014", "015", "016"])
    #expect(g.ready(everyone: false).map(\.id) == ["013", "012", "014", "011", "016"])
    // Grouped first (yours, unclaimed, each person), then by rank.
    #expect(g.ready(everyone: true).map(\.id) == ["016", "013", "012", "014", "011", "015"])
    // Rank is for choosing: a claimed build (016, mine) has been chosen, so it isn't untriaged.
    #expect(g.untriaged.map(\.id) == ["011"])
    #expect(g.readyNotes().contains("1 unclaimed ready build has no rank, so it's listed last: 011."))
    // The grouping on stderr follows the same order.
    #expect(g.claimNotes(everyone: true, me: sam).prefix(2) == [
        "Yours (1): 016 Refunds",
        "Unclaimed (4): 013 Saved cards, 012 Checkout flow, 014 Gift wrap, 011 Search",
    ])
}

@Test func noRankAnywhereSaysNothingAndKeepsPlanOrder() {
    let p = PlanParser.jsonl([line("012", "Checkout flow"), line("013", "Saved cards")].joined(separator: "\n"))
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([]))
    #expect(g.ready(everyone: false).map(\.id) == ["012", "013"])
    #expect(g.readyNotes().isEmpty)
}

@Test func aRoadmapRankColumnReadsTheFirstNumber() throws {
    let text = """
        ## Order of work

        | #   | Rank |
        | --- | ---- |
        | 013 | 3    |
        | 014 | 9    |

        ## Stage 2

        | #   | Build | Status  | Rank |
        | --- | ----- | ------- | ---- |
        | 012 | a     | Planned | P1   |
        | 013 | b     | Planned |      |
        | 014 | c     | Planned | 2.5  |
        | 015 | d     | Planned | —    |
        """
    let json: [String: Any] = [
        "file": "r.md", "columns": ["num": "#", "name": "Build", "status": "Status", "rank": "Rank"],
        "status": ["planned": "^Planned"], "depends": ["section": "Order of work"],
    ]
    let builds = PlanParser.builds(from: RoadmapParser.parse(text, try RoadmapSpec.parse(json).get())).builds
    // A row's own cell wins; a blank one falls back to the links tables.
    #expect(builds.map(\.spec.rank) == [1, 3, 2.5, nil])
}

@Test func rankCanBePartOfTheDefinitionOfReadyAndCheckCountsTheUnranked() throws {
    let p = PlanParser.jsonl([line("012", "Checkout flow", #","rank":1"#), line("013", "Saved cards")].joined(separator: "\n"))
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([]), requires: ReadyCriteria.parse(["requires": ["rank"]]).requires)
    #expect(g.build("013")?.status?.condition("Ready")?.message == "not refined: no rank")
    #expect(g.ready.map(\.id) == ["012"])

    let repo = try claimsRepo("")
    try write(repo, "docs/plan.jsonl", [line("012", "Checkout flow", #","rank":1"#), line("013", "Saved cards")].joined(separator: "\n") + "\n")
    try commit(repo, "rank")
    let text = WorkflowCheck.run(repo: repo.path).text
    #expect(text.contains("Rank: 1 build ranked; 1 unclaimed ready build without one (untriaged)"))
    #expect(text.contains("· 013 Saved cards"))
}
