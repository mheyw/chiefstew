@testable import ChiefStewCore
import Foundation
import Testing

// The plan (contract § 4d, docs/workflow.md § Plan): Build objects, the three sources, the
// graph joined with status, `check`'s Plan section and `prompt plan`.

private func git(_ dir: URL, _ args: String...) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", dir.path] + args
    p.environment = [
        "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t",
        "GIT_COMMITTER_EMAIL": "t@t", "HOME": NSTemporaryDirectory(),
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

private func build(_ id: String, _ lifecycle: Lifecycle = .planned, _ deps: [String]? = nil) -> Build {
    Build(id, BuildSpec(title: id, lifecycle: lifecycle, dependsOn: deps))
}

private func plan(_ builds: [Build]) -> Plan {
    var p = Plan(source: .file("docs/plan.jsonl"))
    for (i, b) in builds.enumerated() {
        p.builds.append(b)
        p.lines[b.id] = i + 1
    }
    return p
}

private func row(_ num: String, state: String = "Build", gates: [GateInfo] = [], branch: String? = nil) throws -> BuildRow {
    let gatesJSON = gates.map { #"{"gate":"\#($0.gate)","status":"\#($0.status)"}"# }.joined(separator: ",")
    let json = """
        {"num":"\(num)","slug":"s\(num)","branch":"\(branch ?? "build/\(num)")","state":"\(state)","lastCommitAt":"2026-12-01T10:00:00Z","merged":false,
         "phases":[{"n":1,"name":"Plan","status":"done"},{"n":2,"name":"Build","status":"active"}],"gates":[\(gatesJSON)]}
        """
    return try JSONDecoder().decode(BuildRow.self, from: Data(json.utf8))
}

private func snapshot(_ rows: [BuildRow]) -> RepoSnapshot {
    var s = RepoSnapshot(path: "/Users/you/my-app")
    s.status = StatusReport(builds: rows)
    return s
}

private func ready(_ g: BuildGraph, _ id: String) -> Condition? { g.build(id)?.status?.condition("Ready") }
private func blocked(_ g: BuildGraph, _ id: String) -> Condition? { g.build(id)?.status?.condition("Blocked") }

// MARK: - Decoding

@Test func theContractsExampleBuildDecodes() throws {
    // The exact line in docs/event-contract.md § 4d, so the doc and the decoder can't drift.
    let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("docs/event-contract.md")
    let text = try String(contentsOf: docs, encoding: .utf8)
    let example = try #require(text.components(separatedBy: "\n").first { $0.hasPrefix(#"{"apiVersion":"chiefstew/v1","kind":"Build""#) })
    let p = PlanParser.jsonl(example)
    #expect(p.skipped.isEmpty && p.warnings.isEmpty)
    let b = try #require(p.builds.first)
    #expect(b.id == "013")
    #expect(b.spec.title == "Saved cards")
    #expect(b.spec.lifecycle == .next)
    #expect(b.spec.dependsOn == ["012"])
    #expect(b.metadata.labels == ["area": "checkout"])
}

@Test func everyFieldOfABuildIsRead() throws {
    let text = #"""
        {"apiVersion":"chiefstew/v1","kind":"Build","metadata":{"name":"012","labels":{"area":"checkout"},"annotations":{"owner":"you"}},"spec":{"title":"Checkout flow","summary":"Pay in one step","lifecycle":"done","note":"Shipped early","doneAt":"2026-09-12","group":"Stage 2 · Checkout","dependsOn":["011","other-app:007","011"]},"status":{"live":true}}
        """#
    let b = try #require(PlanParser.jsonl(text).builds.first)
    #expect(b.metadata == ObjectMeta(name: "012", labels: ["area": "checkout"], annotations: ["owner": "you"]))
    #expect(b.spec == BuildSpec(
        title: "Checkout flow", summary: "Pay in one step", lifecycle: .done, note: "Shipped early",
        doneAt: "2026-09-12", group: "Stage 2 · Checkout", dependsOn: ["011", "other-app:007"]))
    // Status is computed, never read.
    #expect(b.status == nil)
}

@Test func badLinesAreSkippedWithTheirReasonNeverFatal() {
    let text = [
        line("011", "Cart summary"),
        "",
        "not json",
        #"{"apiVersion":"chiefstew/v2","kind":"Build","metadata":{"name":"x"},"spec":{"title":"x"}}"#,
        #"{"apiVersion":"chiefstew/v1","kind":"Gate","metadata":{"name":"x"},"spec":{"title":"x"}}"#,
        #"{"apiVersion":"chiefstew/v1","kind":"Build","metadata":{"name":12},"spec":{"title":"x"}}"#,
        #"{"apiVersion":"chiefstew/v1","kind":"Build","metadata":{"name":"—"},"spec":{"title":"x"}}"#,
        #"{"apiVersion":"chiefstew/v1","kind":"Build","metadata":{"name":"013"},"spec":{}}"#,
        #"{"apiVersion":"chiefstew/v1","kind":"Build","metadata":{"name":"014"},"spec":{"title":"x","dependsOn":"011"}}"#,
        line("015", "Gift wrap", #","lifecycle":"someday","dependsOn":["011","not an id"],"doneAt":"soon","colour":"red""#),
        line("011", "Again"),
    ].joined(separator: "\n")
    let p = PlanParser.jsonl(text)
    #expect(p.builds.map(\.id) == ["011", "015"])
    #expect(p.lines == ["011": 1, "015": 10])
    #expect(p.skipped.map(\.line) == [3, 4, 5, 6, 7, 8, 9])
    #expect(p.skipped[0].message == "not JSON")
    #expect(p.skipped[1].message.contains("only chiefstew/v1 Build is read"))
    #expect(p.skipped[3].message.contains("as a string"))
    #expect(p.skipped[5].message == "013: spec.title is required")
    #expect(p.skipped[6].message.contains("dependsOn must be a list"))
    // An unknown lifecycle is read as planned and reported, not dropped.
    let gift = try! #require(p.builds.last)
    #expect(gift.spec.lifecycle == .planned)
    #expect(gift.spec.dependsOn == ["011"])
    #expect(p.warnings.count == 4)
    #expect(p.warnings.allSatisfy { $0.line == 10 })
    #expect(p.duplicates == [Roadmap.Duplicate(num: "011", line: 11, firstLine: 1)])
}

@Test func aBuildListEncodesAsTheContractShape() throws {
    var b = build("013", .next, ["012"])
    b.metadata.namespace = "my-app"
    b.status = BuildStatus(live: false, unlocks: ["016"], conditions: [.init(type: "Ready", status: .false, reason: "DependsOn", message: "waits for 012")])
    let json = BuildList(items: [b], generatedAt: iso("2026-12-02T10:00:00Z")).json()
    let o = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    #expect(o["apiVersion"] as? String == "chiefstew/v1" && o["kind"] as? String == "BuildList")
    #expect((o["metadata"] as? [String: Any])?["generatedAt"] as? String == "2026-12-02T10:00:00Z")
    let item = try #require((o["items"] as? [[String: Any]])?.first)
    #expect((item["metadata"] as? [String: Any])?["namespace"] as? String == "my-app")
    let status = try #require(item["status"] as? [String: Any])
    #expect(status["unlocks"] as? [String] == ["016"])
    // Nothing that isn't known is printed as a placeholder.
    #expect(status["agents"] == nil && status["state"] == nil)
    let cond = try #require((status["conditions"] as? [[String: Any]])?.first)
    #expect(cond["status"] as? String == "False" && cond["reason"] as? String == "DependsOn")
    // And it reads back as a plan command's output.
    let back = try BuildList.parse(Data(json.utf8)).get()
    #expect(back.builds.first?.1.build?.id == "013")
}

// MARK: - The description

@Test func planSpecIsAFileOrACommand() throws {
    #expect(try PlanSpec.parse(["file": "docs/plan.jsonl"]).get().spec == .file("docs/plan.jsonl"))
    let c = try PlanSpec.parse(["command": ["./scripts/plan.sh", "--json"], "colour": 1]).get()
    #expect(c.spec == .command(["./scripts/plan.sh", "--json"]))
    #expect(c.warnings.map(\.path) == ["plan.colour"])
    for bad: Any in [["file": "a", "command": ["b"]], [:] as [String: Any], ["file": "/abs.jsonl"], ["file": "../x"], ["command": []], "docs/plan.jsonl"] {
        guard case .failure = PlanSpec.parse(bad) else { Issue.record("expected a problem for \(bad)"); continue }
    }
}

@Test func repoConfigReadsPlanAndIdWithoutBreakingAnythingElse() throws {
    let repo = try tempDir().appendingPathComponent("my-app")
    try write(repo, ".chiefstew.json", #"{ v: 1, id: "my-app-id", workflow: { builds: { from: "worktrees" } }, plan: { file: "docs/plan.jsonl" } }"#)
    let c = try RepoConfig.load(repo: repo.path).get()
    #expect(c.plan == .file("docs/plan.jsonl"))
    #expect(c.repoID(repo: repo.path) == "my-app-id")
    #expect(c.unknownKeys.isEmpty)

    // A bad plan or id is reported, and status still works.
    try write(repo, ".chiefstew.json", #"{ v: 1, id: "My App!", workflow: { builds: { from: "worktrees" } }, plan: { file: "/x" } }"#)
    let bad = try RepoConfig.load(repo: repo.path).get()
    #expect(bad.workflow != nil && bad.plan == nil)
    #expect(bad.planProblem?.contains("plan.file") == true)
    #expect(bad.warnings.map(\.path) == ["id"])
    #expect(bad.repoID(repo: repo.path) == "my-app")
}

// MARK: - The markdown roadmap

private let roadmapText = """
    ## Stage 2 · Checkout

    | #   | Build          | Status                          | Depends     | Summary              |
    | --- | -------------- | ------------------------------- | ----------- | -------------------- |
    | 011 | cart_summary   | Done 2026-09-12                 |             | A total before paying |
    | 012 | checkout_flow  | In progress                     | 011         |                      |
    | 013 | saved_cards    | Next (waits for 012 and 014.)   |             |                      |
    | 014 | gift_wrap      | Planned                         | 011, other-app:007 |               |
    | —   | promo_codes    | an idea                         |             |                      |

    ## Stage 3 · Accounts

    | #   | Build          | Status                          |
    | --- | -------------- | ------------------------------- |
    | 020 | sign_in        | Planned, after 999              |
    """

private func roadmapSpec(depends: Bool = true, match: Bool = true) throws -> RoadmapSpec {
    var columns: [String: Any] = ["num": "#", "name": "Build", "status": "Status", "summary": "Summary"]
    if depends { columns["depends"] = "Depends" }
    var json: [String: Any] = [
        "file": "docs/roadmap.md", "group": ["match": "^(?<name>Stage \\d+)"], "columns": columns,
        "status": ["done": "^Done(?: (?<date>[\\d-]+))?", "active": "^In progress", "next": "^Next", "planned": "^Planned"],
    ]
    if match { json["depends"] = ["match": "(?:waits for|after) (?<ids>.+)"] }
    return try RoadmapSpec.parse(json).get()
}

@Test func idsInTextAreReadByTheIdRule() {
    #expect(RoadmapParser.ids(in: "012, 014") == ["012", "014"])
    #expect(RoadmapParser.ids(in: "012 and 014.") == ["012", "and", "014"])
    #expect(RoadmapParser.ids(in: "other-app:007; R07 + 012") == ["other-app:007", "R07", "012"])
    #expect(RoadmapParser.ids(in: "—").isEmpty)
}

@Test func roadmapDependsAndSummaryColumnsAndProse() throws {
    let r = RoadmapParser.parse(roadmapText, try roadmapSpec())
    // A table without the optional columns is still read.
    #expect(r.groups.map(\.name) == ["Stage 2", "Stage 3"])
    #expect(r.skipped.isEmpty)
    let rows = Dictionary(r.rows.compactMap { row in row.num.map { ($0, row) } }, uniquingKeysWith: { a, _ in a })
    #expect(rows["011"]?.summary == "A total before paying")
    #expect(rows["012"]?.depends == ["011"])
    #expect(rows["014"]?.depends == ["011", "other-app:007"])
    // In prose, only words with a digit are IDs.
    #expect(rows["013"]?.statusDepends == ["012", "014"])
    #expect(rows["020"]?.statusDepends == ["999"])

    let p = PlanParser.builds(from: r)
    #expect(p.builds.map(\.id) == ["011", "012", "013", "014", "020"])
    let b = Dictionary(p.builds.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    #expect(b["011"]?.spec == BuildSpec(title: "cart_summary", summary: "A total before paying", lifecycle: .done, note: "Done 2026-09-12", doneAt: "2026-09-12", group: "Stage 2"))
    #expect(b["013"]?.spec.dependsOn == ["012", "014"])
    #expect(b["013"]?.spec.lifecycle == .next)
    #expect(p.fromProse == ["013": ["012", "014"], "020": ["999"]])
    #expect(p.lines["020"] == 15)
}

@Test func dependsMatchNeedsAnIdsGroup() {
    let json: [String: Any] = ["file": "r.md", "columns": ["num": "#", "depends": " "], "depends": ["match": "waits for (.+)"]]
    guard case .failure(let p) = RoadmapSpec.parse(json) else { Issue.record("expected problems"); return }
    #expect(p.list.map(\.path) == ["roadmap.columns.depends", "roadmap.depends.match"])
}

// MARK: - The plan file and command

private func planRepo(_ planText: String, config: String? = nil) throws -> URL {
    let repo = try tempDir().appendingPathComponent("my-app")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    try write(repo, "docs/plan.jsonl", planText)
    try write(repo, ".chiefstew.json", config ?? #"{ v: 1, plan: { file: "docs/plan.jsonl" } }"#)
    try commit(repo, "init")
    return repo
}

private let planText = [
    line("011", "Cart summary", #","lifecycle":"done""#),
    line("012", "Checkout flow", #","lifecycle":"active","dependsOn":["011"]"#),
    line("013", "Saved cards", #","lifecycle":"next","dependsOn":["012"]"#),
    line("014", "Gift wrap", #","dependsOn":["011"]"#),
].joined(separator: "\n") + "\n"

@Test func thePlanFileIsReadFromGitWithItsRevision() throws {
    let repo = try planRepo(planText)
    // Uncommitted edits don't change what's read.
    try write(repo, "docs/plan.jsonl", "junk\n")
    let p = try PlanReader.readFile(repo: repo.path, file: "docs/plan.jsonl").get()
    #expect(p.builds.map(\.id) == ["011", "012", "013", "014"])
    #expect(p.ref == "main" && !p.blob.isEmpty && p.commit.count == 40 && p.bytes > 0)
    #expect(p.annotations == ["chiefstew/ref": "main", "chiefstew/commit": p.commit, "chiefstew/blob": p.blob])
    #expect(PlanReader.fileBlob(repo: repo.path, file: "docs/plan.jsonl") == p.blob)

    guard case .failure(let missing) = PlanReader.readFile(repo: repo.path, file: "docs/nope.jsonl") else { Issue.record("expected a problem"); return }
    #expect(missing.message == "docs/nope.jsonl isn't on main")

    try write(repo, "docs/plan.jsonl", String(repeating: "x", count: WorkflowEngine.maxFile + 1))
    try commit(repo, "big")
    guard case .failure(let big) = PlanReader.readFile(repo: repo.path, file: "docs/plan.jsonl") else { Issue.record("expected a problem"); return }
    #expect(big.message.contains("the limit is 256 KB"))
}

private func commandClient(_ dir: URL, script: String, timeout: TimeInterval = 20) throws -> StatusClient {
    try write(dir, "scripts/plan.sh", "#!/bin/sh\n" + script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.appendingPathComponent("scripts/plan.sh").path)
    var c = StatusClient(login: LoginEnvironment(node: nil, path: "/usr/bin:/bin", nodeVersion: nil), base: ["HOME": "/tmp"])
    c.statusTimeout = timeout
    return c
}

@Test func thePlanCommandPrintsABuildList() throws {
    let dir = try tempDir()
    let list = #"{"apiVersion":"chiefstew/v1","kind":"BuildList","items":[\#(line("012", "Checkout flow")),{"kind":"Build"},\#(line("013", "Saved cards", #","dependsOn":["012"]"#))]}"#
    try write(dir, "out.json", list)
    let client = try commandClient(dir, script: "cat \"\(dir.path)/out.json\"\n[ \"$GIT_OPTIONAL_LOCKS\" = 0 ] || exit 3\n")
    let p = try PlanReader.runCommand(repo: dir.path, argv: ["./scripts/plan.sh"], client: client).get()
    #expect(p.source == .command(["./scripts/plan.sh"]))
    #expect(p.builds.map(\.id) == ["012", "013"])
    #expect(p.lines == ["012": 1, "013": 3])
    #expect(p.skipped.map(\.line) == [2])
}

@Test func aPlanCommandThatFailsTimesOutOrPrintsTheWrongThingIsAProblem() throws {
    let dir = try tempDir()
    let text = try commandClient(dir, script: "echo hello\n")
    guard case .failure(let t) = PlanReader.runCommand(repo: dir.path, argv: ["./scripts/plan.sh"], client: text) else { Issue.record("expected a problem"); return }
    #expect(t.message.contains("printed text, not JSON"))

    let wrong = try commandClient(dir, script: #"echo '{"v":1,"builds":[]}'"# + "\n")
    guard case .failure(let w) = PlanReader.runCommand(repo: dir.path, argv: ["./scripts/plan.sh"], client: wrong) else { Issue.record("expected a problem"); return }
    #expect(w.message.contains("other than a chiefstew/v1 BuildList"))

    let slow = try commandClient(dir, script: "sleep 5\n", timeout: 0.3)
    guard case .failure(let s) = PlanReader.runCommand(repo: dir.path, argv: ["./scripts/plan.sh"], client: slow) else { Issue.record("expected a problem"); return }
    #expect(s.message.contains("timed out"))

    guard case .failure(let m) = PlanReader.runCommand(repo: dir.path, argv: ["./scripts/nope.sh"], client: slow) else { Issue.record("expected a problem"); return }
    #expect(m.message.contains("not found"))
}

@Test func planWinsOverTheRoadmapAndTheRoadmapIsTheFallback() throws {
    let repo = try planRepo(planText, config: ##"{ v: 1, plan: { file: "docs/plan.jsonl" }, roadmap: { file: "docs/roadmap.md", columns: { num: "#" } } }"##)
    try write(repo, "docs/roadmap.md", "| # |\n| - |\n| 099 |\n")
    try commit(repo, "roadmap")
    let client = StatusClient(node: nil, environment: [:])
    let c = try RepoConfig.load(repo: repo.path).get()
    #expect(try PlanReader.read(repo: repo.path, config: c, client: client)?.get().source == .file("docs/plan.jsonl"))
    var roadmapOnly = c
    roadmapOnly.plan = nil
    let r = try #require(try PlanReader.read(repo: repo.path, config: roadmapOnly, client: client)?.get())
    #expect(r.source == .roadmap("docs/roadmap.md") && r.builds.map(\.id) == ["099"])
    #expect(PlanReader.read(repo: repo.path, config: RepoConfig(status: nil, sweep: nil, source: .none), client: client) == nil)
}

// MARK: - The graph

@Test func liveWinsAndLiveBuildsNotInThePlanAreAdded() throws {
    let p = plan([build("011", .done), build("012", .planned, ["011"]), build("013", .next, ["012"])])
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([try row("012", state: "Plan ready"), try row("fix-typo")]))
    #expect(g.builds.map(\.id) == ["011", "012", "013", "fix-typo"])
    let live = try #require(g.build("012")?.status)
    #expect(live.live && live.inPlan && live.state == "Plan ready" && live.phase == "Build" && live.gatesWaiting == 0)
    #expect(live.agents == nil)
    #expect(ready(g, "012") == Condition(type: "Ready", status: .false, reason: "Live", message: "in progress: Plan ready"))
    #expect(g.build("012")?.status?.condition("NeedsReview")?.reason == "NoGateWaiting")
    let extra = try #require(g.build("fix-typo"))
    #expect(extra.status?.inPlan == false && extra.status?.live == true && extra.spec.lifecycle == .active)
    #expect(g.builds.allSatisfy { $0.metadata.namespace == "my-app" })
    // 013 waits on 012, which is live even though the plan says planned.
    #expect(blocked(g, "013") == Condition(type: "Blocked", status: .true, reason: "DependsOn", message: "012 is in progress"))
    #expect(ready(g, "013")?.message == "waits for 012")
    #expect(g.build("011")?.status?.unlocks == ["012"])
    #expect(g.ready.isEmpty)
}

@Test func everyConditionAndReason() throws {
    let p = plan([
        build("001", .done),
        build("002", .folded),
        build("003", .dropped),
        build("010", .planned),                         // nothing to wait for
        build("011", .next, ["001", "002"]),            // all done
        build("012", .planned, ["010", "099"]),         // blocked beats unknown
        build("013", .planned, ["003"]),                // a dropped dependency
        build("014", .planned, ["001", "099"]),         // unknown
        build("015", .planned, ["other-app:007"]),      // another repo
        build("016", .planned, ["my-app:001"]),         // this repo, written in full
        build("017", .active),                          // marked active, not live
        build("020", .planned, ["021"]),                // a cycle
        build("021", .planned, ["020"]),
        build("022", .planned, ["022"]),                // depends on itself
    ])
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([]))
    func r(_ id: String) -> (Condition.State?, String?) { (ready(g, id)?.status, ready(g, id)?.reason) }
    #expect(r("001") == (.false, "Lifecycle"))
    #expect(ready(g, "002")?.message == "folded")
    #expect(r("003") == (.false, "Lifecycle"))
    #expect(blocked(g, "001")?.status == .false)
    #expect(r("010") == (.true, "NoDependencies"))
    #expect(r("011") == (.true, "DependenciesDone"))
    #expect(ready(g, "011")?.message == "001 and 002 are done")
    #expect(r("012") == (.false, "DependsOn"))
    #expect(blocked(g, "012")?.message == "010 is planned")
    #expect(r("013") == (.false, "DependencyDropped"))
    #expect(blocked(g, "013") == Condition(type: "Blocked", status: .true, reason: "DependencyDropped", message: "003 was dropped"))
    #expect(r("014") == (.unknown, "UnknownDependency"))
    #expect(blocked(g, "014")?.status == .unknown)
    #expect(r("015") == (.unknown, "OtherRepo"))
    #expect(r("016") == (.true, "DependenciesDone"))
    #expect(r("017") == (.false, "Lifecycle"))
    #expect(r("020") == (.false, "Cycle") && r("021") == (.false, "Cycle") && r("022") == (.false, "Cycle"))
    #expect(ready(g, "020")?.message == "in a cycle: 020 → 021 → 020")
    #expect(g.cycles == [["020", "021"], ["022"]])
    #expect(g.unknown == [.init(from: "012", to: "099"), .init(from: "014", to: "099")])
    #expect(g.otherRepo == [.init(from: "015", to: "other-app:007")])
    #expect(g.ready.map(\.id) == ["010", "011", "016"])
    #expect(g.build("010")?.status?.unlocks == ["012"])
    // NeedsReview only says something about live builds.
    #expect(g.builds.allSatisfy { $0.status?.condition("NeedsReview") == nil })
}

@Test func aWaitingGateNeedsReview() throws {
    let gate = try JSONDecoder().decode(GateInfo.self, from: Data(#"{"gate":"review","status":"waiting"}"#.utf8))
    let g = BuildGraph.make(plan: plan([build("012")]), repoID: "my-app", snapshot: snapshot([try row("012", gates: [gate])]))
    #expect(g.build("012")?.status?.condition("NeedsReview") == Condition(type: "NeedsReview", status: .true, reason: "GateWaiting", message: "Review gate waiting"))
    #expect(g.build("012")?.status?.gatesWaiting == 1)
}

@Test func withoutStatusNothingIsCalledReady() {
    var s = RepoSnapshot(path: "/Users/you/my-app")
    s.statusError = RepoError(message: "status: timed out after 20 s", since: Date())
    let g = BuildGraph.make(plan: plan([build("010"), build("011", .done)]), repoID: "my-app", snapshot: s)
    #expect(ready(g, "010")?.status == .unknown && ready(g, "010")?.reason == "StatusUnavailable")
    #expect(ready(g, "011")?.reason == "Lifecycle")
    #expect(g.ready.isEmpty)
    // A repo with no status at all (agents only) has nothing live, so its plan decides.
    #expect(BuildGraph.make(plan: plan([build("010")]), repoID: "my-app", snapshot: RepoSnapshot(path: "/x")).ready.count == 1)
}

@Test func agentsComeFromTheBoardWhenThereIsOne() throws {
    var r = try row("012")
    r.worktree = "/Users/you/my-app/.claude/worktrees/012"
    let snap = snapshot([r, try row("013")])
    let agent = AgentState(session: "s1", repo: snap.path, path: r.worktree!, lastEventAt: Date(), lastKind: "agent.stopped")
    let board = Board.make(repos: [snap], agents: [agent], now: Date())
    let g = BuildGraph.make(plan: plan([build("012"), build("013")]), repoID: "my-app", snapshot: snap, board: board)
    #expect(g.build("012")?.status?.agents == 1)
    #expect(g.build("013")?.status?.agents == 0)
}

@Test func aFilePlansRevisionIsOnEveryItem() throws {
    var p = plan([build("012")])
    p.ref = "main"
    p.commit = "abc"
    p.blob = "def"
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([try row("fix-typo")]))
    #expect(g.build("012")?.metadata.annotations == ["chiefstew/ref": "main", "chiefstew/commit": "abc", "chiefstew/blob": "def"])
    #expect(g.build("fix-typo")?.metadata.annotations == nil)
}

// MARK: - check and prompt

@Test func checkExplainsThePlan() throws {
    let text = planText + [
        "oops",
        line("015", "Loop a", #","dependsOn":["016","099","other-app:007"]"#),
        line("016", "Loop b", #","dependsOn":["015"]"#),
    ].joined(separator: "\n")
    let repo = try planRepo(text)
    let r = WorkflowCheck.run(repo: repo.path)
    #expect(!r.ok)
    #expect(r.summary.hasSuffix("plan 6 builds, 7 links"))
    #expect(r.text.contains("Plan · my-app · from docs/plan.jsonl on main"))
    #expect(r.text.contains("✓ 6 builds, 7 links (dependsOn): 1 done, 1 in progress, 1 next, 3 planned"))
    #expect(r.text.contains("line 3  013 Saved cards · next  ← 012"))
    #expect(r.text.contains("line 5: not JSON"))
    #expect(r.text.contains("015 → 099 (line 6)"))
    #expect(r.text.contains("015 → other-app:007 (line 6)"))
    #expect(r.text.contains("015 → 016 → 015"))

    // A clean plan passes.
    let clean = try planRepo(planText)
    #expect(WorkflowCheck.run(repo: clean.path).ok)
}

@Test func checkSaysHowToAddLinksToARoadmap() throws {
    let repo = try tempDir().appendingPathComponent("my-app")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    try write(repo, "docs/roadmap.md", roadmapText)
    try write(repo, ".chiefstew.json", ##"{ v: 1, roadmap: { file: "docs/roadmap.md", columns: { num: "#", name: "Build", status: "Status" } } }"##)
    try commit(repo, "init")
    let plain = WorkflowCheck.run(repo: repo.path)
    #expect(plain.ok)
    #expect(plain.text.contains("✓ 5 builds, 0 links"))
    #expect(plain.text.contains("roadmap.columns.depends"))

    try write(repo, ".chiefstew.json", ##"{ v: 1, roadmap: { file: "docs/roadmap.md", columns: { num: "#", name: "Build", status: "Status", depends: "Depends" }, depends: { match: "(?:waits for|after) (?<ids>.+)" } } }"##)
    let linked = WorkflowCheck.run(repo: repo.path)
    #expect(!linked.ok)
    #expect(linked.text.contains("020 → 999 (line 15)"))
    #expect(linked.text.contains("014 → other-app:007"))
    #expect(linked.text.contains("roadmap.depends.match found IDs that aren't rows"))
    #expect(linked.text.contains("line 7  013 saved_cards · planned  ← 012, 014"))
}

@Test func planPromptCarriesTheFormatAndSection4d() {
    let contract = "## 4. Status\n\n### 4c. Roadmap\n\nroadmap text\n\n### 4d. Plan\n\nBuild objects\n\n#### A Build\n\nfields\n\n## 5. Sweep\n\nsweep"
    let p = SetupPrompt.plan(repo: "/Users/you/my-app", config: RepoConfig(status: nil, sweep: nil, source: .none), contract: contract, workflowDoc: "THE FORMAT", cli: "/Applications/Chief Stew.app/Contents/Helpers/chiefstew")
    #expect(p.contains("Describe this repo's (my-app) plan"))
    #expect(p.contains("THE FORMAT"))
    #expect(p.contains("### 4d. Plan\n\nBuild objects\n\n#### A Build\n\nfields"))
    #expect(!p.contains("roadmap text") && !p.contains("sweep"))
    #expect(p.contains("'/Applications/Chief Stew.app/Contents/Helpers/chiefstew' ready"))
}

@Test func registeredReposComeFromDefaultsOrTheEnvironment() throws {
    // The registration domain is never written to disk, so the test leaves no plist behind.
    let defaults = try #require(UserDefaults(suiteName: "chiefstew-tests"))
    defaults.register(defaults: [RegisteredRepos.key: ["/Users/you/my-app"]])
    #expect(RegisteredRepos.load(environment: [:], defaults: defaults) == ["/Users/you/my-app"])
    #expect(RegisteredRepos.load(environment: ["CHIEFSTEW_REPOS": "/a:/b"], defaults: defaults) == ["/a", "/b"])
    #expect(RegisteredRepos.load(environment: [:], defaults: nil).isEmpty)
}

// MARK: - Links tables and depends cells

@Test func aDependsCellIsTheIdsAtItsStart() {
    #expect(RoadmapParser.dependsCell("012, 014") == ["012", "014"])
    #expect(RoadmapParser.dependsCell("011✓ 014✓ — **good to go**; started") == ["011", "014"])
    #expect(RoadmapParser.dependsCell("012 (order: after 020)") == ["012"])
    #expect(RoadmapParser.dependsCell("011✓ ~~013~~ (merged) 015✓ — done") == ["011", "015"])
    #expect(RoadmapParser.dependsCell("016 + sign-off") == ["016"])
    #expect(RoadmapParser.dependsCell("021 ✓") == ["021"])
    #expect(RoadmapParser.dependsCell("— (none)").isEmpty)
    #expect(RoadmapParser.dependsCell("011 and other-app:007.") == ["011", "other-app:007"])
}

private let linkedRoadmap = """
    ## Order of work

    | #   | Build         | Needs                   |
    | --- | ------------- | ----------------------- |
    | 012 | checkout_flow | 011✓                    |
    | 013 | saved_cards   | 012 (order: after 020)  |

    | #   | Build         | Needs and notes                |
    | --- | ------------- | ------------------------------ |
    | 013 | saved_cards   | 014 — after the design review  |
    | 016 | ghost         | 012                            |
    | 017 | old_idea      | **replaced by 013** — skip     |

    ## Stage 2

    | #   | Build          | Status      |
    | --- | -------------- | ----------- |
    | 011 | cart_summary   | Done        |
    | 012 | checkout_flow  | Next        |
    | 013 | saved_cards    | Planned     |
    | 014 | gift_wrap      | Planned     |
    | 017 | old_idea       | Planned     |
    """

@Test func linksTablesAddDependenciesToRowsReadElsewhere() throws {
    let json: [String: Any] = [
        "file": "docs/roadmap.md", "group": ["match": "^(?<name>Stage \\d+)"],
        "columns": ["num": "#", "name": "Build", "status": "Status", "depends": ["Needs", "Needs and notes"]],
        "status": ["done": "^Done", "next": "^Next", "planned": "^Planned"],
        "depends": ["section": "Order of work"],
    ]
    let spec = try RoadmapSpec.parse(json).get()
    let r = RoadmapParser.parse(linkedRoadmap, spec)
    // The links tables are never groups or rows.
    #expect(r.groups.map(\.name) == ["Stage 2"])
    #expect(r.skipped.count == 2 && r.skipped.allSatisfy { $0.reason.contains("a links table") })
    #expect(r.linkRows == 5)
    #expect(r.links["013"] == ["012", "014"])
    let p = PlanParser.builds(from: r)
    let deps = Dictionary(p.builds.map { ($0.id, $0.spec.dependsOn ?? []) }, uniquingKeysWith: { a, _ in a })
    #expect(deps["012"] == ["011"])
    #expect(deps["013"] == ["012", "014"])
    // "replaced by 013": a word with no digit is an ID only if it's a build's.
    #expect(deps["017"] == [])
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: RepoSnapshot(path: "/x"))
    #expect(g.ready.map(\.id) == ["012", "014", "017"])

    // depends.section needs a depends column to read.
    guard case .failure(let e) = RoadmapSpec.parse(["file": "r.md", "columns": ["num": "#"], "depends": ["section": "Order"]]) else {
        Issue.record("expected a problem"); return
    }
    #expect(e.list.map(\.path) == ["roadmap.depends.section"])
}

@Test func checkListsLinksForIdsThatArentBuilds() throws {
    let repo = try tempDir().appendingPathComponent("my-app")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    try write(repo, "docs/roadmap.md", linkedRoadmap)
    try write(repo, ".chiefstew.json", ##"{ v: 1, roadmap: { file: "docs/roadmap.md", group: { match: "^(?<name>Stage \\d+)" }, columns: { num: "#", name: "Build", status: "Status", depends: ["Needs", "Needs and notes"] }, depends: { section: "Order of work" } } }"##)
    try commit(repo, "init")
    let r = WorkflowCheck.run(repo: repo.path)
    #expect(!r.ok)
    #expect(r.text.contains("Links tables (\"Order of work\"): 5 rows read, links for 4 IDs"))
    #expect(r.text.contains("line 11 016 ← 012"))
}

@Test func checkResolvesALinkToALiveBuildTheEngineFinds() throws {
    let config = ##"{ v: 1, workflow: { builds: { from: "branches", branch: "build/{num}-{slug}" } }, plan: { file: "docs/plan.jsonl" } }"##
    let repo = try planRepo(line("013", "Saved cards", #","dependsOn":["020"]"#) + "\n", config: config)
    #expect(WorkflowCheck.run(repo: repo.path).text.contains("013 → 020"))
    // A build branch makes 020 live: the link resolves, as it does in `chiefstew ready`.
    try git(repo, "checkout", "-q", "-b", "build/020-typo")
    try write(repo, "x.txt", "x")
    try commit(repo, "wip")
    try git(repo, "checkout", "-q", "main")
    let r = WorkflowCheck.run(repo: repo.path)
    #expect(!r.text.contains("Unknown IDs"))
    #expect(r.ok)
}

// MARK: - Order (after)

private func ordered(_ id: String, _ lifecycle: Lifecycle = .planned, deps: [String]? = nil, after: [String]?) -> Build {
    Build(id, BuildSpec(title: id, lifecycle: lifecycle, dependsOn: deps, after: after))
}

@Test func afterIsReadAndADependencyIsNotAlsoAnOrder() {
    let p = PlanParser.jsonl(line("013", "Saved cards", #","dependsOn":["012"],"after":["012","015","not an id"]"#))
    #expect(p.builds.first?.spec.dependsOn == ["012"])
    #expect(p.builds.first?.spec.after == ["015"])
    #expect(p.warnings.map(\.message) == ["spec.after entry not an id isn't an ID or other-id:ID; ignored"])
}

@Test func anOrderHoldsReadyButDoesntBlock() throws {
    let p = plan([
        build("010", .done), build("011", .dropped), build("012"),
        ordered("020", after: ["012"]),                    // ordered after a planned build
        ordered("021", after: ["010", "011"]),             // done and dropped both keep the order
        ordered("022", deps: ["012"], after: ["010"]),     // a dependency outranks an order
        ordered("023", after: ["099"]),                    // unknown
        ordered("024", after: ["other-app:007"]),          // another repo
        ordered("025", after: ["fix-typo"]),               // a live build
        ordered("030", after: ["031"]), ordered("031", after: ["030"]),
    ])
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([try row("fix-typo")]))
    #expect(ready(g, "020") == Condition(type: "Ready", status: .false, reason: "Ordered", message: "ordered after 012: 012 is planned"))
    #expect(blocked(g, "020")?.status == .false)
    #expect(ready(g, "021")?.status == .true)
    #expect(ready(g, "022")?.reason == "DependsOn")
    #expect(ready(g, "023")?.status == .unknown && ready(g, "023")?.reason == "UnknownOrder")
    #expect(ready(g, "024")?.status == .unknown && ready(g, "024")?.reason == "OtherRepo")
    #expect(ready(g, "025")?.message == "ordered after fix-typo: fix-typo is in progress")
    #expect(ready(g, "030")?.reason == "Cycle" && g.cycles == [["030", "031"]])
    #expect(g.build("012")?.status?.followedBy == ["020"])
    #expect(g.build("012")?.status?.unlocks == ["022"])
    #expect(g.build("013") == nil && g.build("020")?.status?.followedBy == nil)
    #expect(g.unknown == [.init(from: "023", to: "099", kind: .after)])
    #expect(g.ready.map(\.id) == ["012", "021"])
}

@Test func roadmapAfterColumnReadsOrdersInRowTables() throws {
    let text = """
        | #   | Build | Status    | Needs | After                          |
        | --- | ----- | --------- | ----- | ------------------------------ |
        | 011 | a     | Done      |       |                                |
        | 012 | b     | Planned   |       | 011, 014 (once the copy lands) |
        | 013 | c     | Planned   | 012   | 012 and 015 — owner's call     |
        | 014 | d     | Planned   |       | 014                            |
        | 015 | e     | Planned   |       | ~~012~~ later                  |
        """
    let json: [String: Any] = [
        "file": "r.md", "columns": ["num": "#", "name": "Build", "status": "Status", "depends": "Needs", "after": "After"],
        "status": ["done": "^Done", "planned": "^Planned"],
    ]
    let r = RoadmapParser.parse(text, try RoadmapSpec.parse(json).get())
    let rows = Dictionary(r.rows.compactMap { x in x.num.map { ($0, x) } }, uniquingKeysWith: { a, _ in a })
    // The leading-ID rule: notes, struck text and trailing prose are dropped.
    #expect(rows["012"]?.after == ["011", "014"])
    #expect(rows["013"]?.after == ["012", "015"])
    #expect(rows["015"]?.after == [])
    let p = PlanParser.builds(from: r)
    let spec = Dictionary(p.builds.map { ($0.id, $0.spec) }, uniquingKeysWith: { a, _ in a })
    #expect(spec["012"]?.after == ["011", "014"])
    // 013 needs 012 and is after 012 and 015: the dependency stays a dependency.
    #expect(spec["013"]?.dependsOn == ["012"] && spec["013"]?.after == ["015"])
    // A build isn't after itself.
    #expect(spec["014"]?.after == nil)
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: RepoSnapshot(path: "/x"))
    #expect(ready(g, "012")?.reason == "Ordered")
    #expect(g.ready.map(\.id) == ["014", "015"])

    // The column is optional per table, and takes a list of headers like depends.
    let list = try RoadmapSpec.parse(json.merging(["columns": ["num": "#", "name": "Build", "status": "Status", "after": ["Then", "After"]]]) { _, new in new }).get()
    #expect(list.columns.after == ["Then", "After"])
    #expect(RoadmapParser.parse(text, list).rows.first { $0.num == "012" }?.after == ["011", "014"])
    guard case .failure(let e) = RoadmapSpec.parse(json.merging(["columns": ["num": "#", "after": ["After", 3]]]) { _, new in new }) else {
        Issue.record("expected a problem"); return
    }
    #expect(e.list.map(\.path) == ["roadmap.columns.after"])
    // order.match is gone: an unknown key, warned about and ignored.
    let old = try RoadmapSpec.parse(json.merging(["order": ["match": "after (?<ids>\\d+)"]]) { _, new in new }).get()
    #expect(old.warnings.map(\.path).contains("roadmap.order"))
}

@Test func roadmapAfterColumnInLinksTables() throws {
    let text = """
        ## Order of work

        | #   | Needs | After            |
        | --- | ----- | ---------------- |
        | 012 | 011   | 014              |
        | 013 |       | 012 (if it fits) |
        | 014 | 013   | 013              |
        | 016 |       | 012              |

        ## Stage 2

        | #   | Build | Status  |
        | --- | ----- | ------- |
        | 011 | a     | Done    |
        | 012 | b     | Planned |
        | 013 | c     | Planned |
        | 014 | d     | Planned |
        """
    let json: [String: Any] = [
        "file": "r.md", "columns": ["num": "#", "name": "Build", "status": "Status", "after": "After"],
        "status": ["done": "^Done", "planned": "^Planned"],
        "depends": ["section": "Order of work"],
    ]
    // An after column alone is enough for a links section.
    let afterOnly = RoadmapParser.parse(text, try RoadmapSpec.parse(json).get())
    #expect(afterOnly.linkRows == 4 && afterOnly.links.isEmpty)
    #expect(afterOnly.afterLinks["013"] == ["012"])

    var both = json
    both["columns"] = ["num": "#", "name": "Build", "status": "Status", "depends": "Needs", "after": "After"]
    let r = RoadmapParser.parse(text, try RoadmapSpec.parse(both).get())
    #expect(r.links["012"] == ["011"] && r.afterLinks["012"] == ["014"])
    let spec = Dictionary(PlanParser.builds(from: r).builds.map { ($0.id, $0.spec) }, uniquingKeysWith: { a, _ in a })
    #expect(spec["012"]?.dependsOn == ["011"] && spec["012"]?.after == ["014"])
    #expect(spec["013"]?.after == ["012"])
    // 014 needs 013 and is after 013: only a dependency.
    #expect(spec["014"]?.dependsOn == ["013"] && spec["014"]?.after == nil)
}

@Test func checkListsAfterLinksForIdsThatArentBuilds() throws {
    let repo = try tempDir().appendingPathComponent("my-app")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    try write(repo, "docs/roadmap.md", """
        ## Order of work

        | #   | After |
        | --- | ----- |
        | 012 | 011   |
        | 016 | 012   |

        ## Stage 2

        | #   | Build | Status  |
        | --- | ----- | ------- |
        | 011 | a     | Done    |
        | 012 | b     | Planned |
        """)
    try write(repo, ".chiefstew.json", ##"{ v: 1, roadmap: { file: "docs/roadmap.md", columns: { num: "#", name: "Build", status: "Status", after: "After" }, depends: { section: "Order of work" } } }"##)
    try commit(repo, "init")
    let r = WorkflowCheck.run(repo: repo.path)
    #expect(!r.ok)
    #expect(r.text.contains("2 builds, 0 links (dependsOn), 1 order (after)"))
    #expect(r.text.contains("Links tables (\"Order of work\"): 2 rows read, links for 2 IDs"))
    #expect(r.text.contains("line 6 016 after 012"))
}

@Test func dependsMatchReadsEveryMatchAndNeverADate() throws {
    let text = """
        | #   | Build | Status                                        |
        | --- | ----- | --------------------------------------------- |
        | 011 | a     | Done                                          |
        | 012 | b     | Planned (waits for 011; waits for 2026-11-04) |
        | 013 | c     | Planned (waits for 011 and 012)               |
        """
    let json: [String: Any] = [
        "file": "r.md", "columns": ["num": "#", "name": "Build", "status": "Status"],
        "status": ["done": "^Done", "planned": "^Planned"],
        "depends": ["match": "waits for (?<ids>[^;)]+)"],
    ]
    let rows = RoadmapParser.parse(text, try RoadmapSpec.parse(json).get()).rows
    #expect(rows.first { $0.num == "012" }?.statusDepends == ["011"])
    #expect(rows.first { $0.num == "013" }?.statusDepends == ["011", "012"])
}

@Test func checkCountsOrdersAndListsUnknownOnes() throws {
    let text = planText + line("015", "Coupons", #","after":["013","099"]"#) + "\n"
    let r = WorkflowCheck.run(repo: try planRepo(text).path)
    #expect(!r.ok)
    #expect(r.text.contains("5 builds, 3 links (dependsOn), 2 orders (after)"))
    #expect(r.text.contains("line 5  015 Coupons · planned  after 013, 099"))
    #expect(r.text.contains("Unknown IDs in after (not in the plan or status):"))
    #expect(r.text.contains("015 after 099 (line 5)"))
    #expect(r.summary.hasSuffix("plan 5 builds, 3 links, 2 orders"))
}

// MARK: - Hold

@Test func aHoldKeepsABuildFromReadyButDoesntBlock() {
    let p = PlanParser.jsonl([
        line("010", "Base", #","lifecycle":"done""#),
        line("012", "Payments", #","hold":"waits for the provider's sandbox""#),
        line("013", "Refunds", #","dependsOn":["012"],"hold":"a teammate's""#),
        line("014", "Coupons", #","hold":"—""#),
        line("015", "Invoices", #","dependsOn":["010"],"hold":"  ""#),
        line("016", "Wallets", #","hold":7"#),
    ].joined(separator: "\n"))
    let spec = Dictionary(p.builds.map { ($0.id, $0.spec) }, uniquingKeysWith: { a, _ in a })
    // A placeholder or a blank isn't a hold.
    #expect(spec["014"]?.hold == nil && spec["015"]?.hold == nil)
    #expect(p.warnings.map(\.message) == ["spec.hold must be a string; ignored"])

    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: RepoSnapshot(path: "/x"))
    #expect(ready(g, "012") == Condition(type: "Ready", status: .false, reason: "Held", message: "held: waits for the provider's sandbox"))
    #expect(g.build("012")?.status?.condition("Blocked")?.status == .false)
    // A hold comes before the dependencies: it's the reason the owner stated.
    #expect(ready(g, "013")?.reason == "Held")
    #expect(g.build("013")?.status?.condition("Blocked")?.reason == "DependsOn")
    #expect(g.ready.map(\.id) == ["014", "015", "016"])
}

@Test func aLiveBuildIsLiveEvenWhenHeld() throws {
    let p = PlanParser.jsonl(line("012", "Payments", #","hold":"waits for the sandbox""#))
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([try row("012")]))
    #expect(ready(g, "012")?.reason == "Live")
}

@Test func roadmapHoldColumnInRowAndLinksTables() throws {
    let text = """
        ## Order of work

        | #   | Hold                 |
        | --- | -------------------- |
        | 013 | a teammate's         |
        | 014 | —                    |
        | 016 | after the launch     |

        ## Stage 2

        | #   | Build | Status  | Hold                          |
        | --- | ----- | ------- | ----------------------------- |
        | 012 | b     | Planned | waits for the **sandbox**     |
        | 013 | c     | Planned | until the trial ends          |
        | 014 | d     | Planned | -                             |
        """
    let json: [String: Any] = [
        "file": "r.md", "columns": ["num": "#", "name": "Build", "status": "Status", "hold": "Hold"],
        "status": ["planned": "^Planned"],
        "depends": ["section": "Order of work"],
    ]
    let r = RoadmapParser.parse(text, try RoadmapSpec.parse(json).get())
    #expect(r.linkRows == 2)
    #expect(r.holds == ["013": "a teammate's", "016": "after the launch"])
    let spec = Dictionary(PlanParser.builds(from: r).builds.map { ($0.id, $0.spec) }, uniquingKeysWith: { a, _ in a })
    // Plain text, as the cell says it; a row's own hold comes first.
    #expect(spec["012"]?.hold == "waits for the sandbox")
    #expect(spec["013"]?.hold == "until the trial ends; a teammate's")
    #expect(spec["014"]?.hold == nil)
}

@Test func checkCountsAndShowsHolds() throws {
    let text = planText + line("015", "Coupons", #","hold":"waits for the sandbox""#) + "\n"
    let r = WorkflowCheck.run(repo: try planRepo(text).path)
    #expect(r.text.contains("5 builds, 3 links (dependsOn), 1 held"))
    #expect(r.text.contains("015 Coupons · planned  held: waits for the sandbox"))
    #expect(r.summary.hasSuffix("plan 5 builds, 3 links, 1 held"))
}

// MARK: - Backlog

@Test func aBacklogBuildIsNeverReadyAndListedApart() throws {
    let p = PlanParser.jsonl([
        line("010", "Base", #","lifecycle":"done""#),
        line("012", "Payments", #","lifecycle":"backlog""#),
        line("013", "Refunds", #","lifecycle":"next","dependsOn":["012"]"#),
        line("014", "Coupons", #","lifecycle":"next","after":["012"]"#),
        line("015", "Invoices", #","lifecycle":"backlog""#),
        line("016", "Wallets", #","lifecycle":"next","hold":"waits for the sandbox""#),
        line("017", "Receipts"),
    ].joined(separator: "\n"))
    #expect(p.warnings.isEmpty)
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: snapshot([try row("015")]))
    #expect(ready(g, "012") == Condition(type: "Ready", status: .false, reason: "Lifecycle", message: "in the backlog: not yet placed"))
    #expect(g.build("012")?.status?.condition("Blocked")?.status == .false)
    // Waiting on a backlog build: blocked, or ordered, like any unfinished build.
    #expect(ready(g, "013")?.message == "waits for 012")
    #expect(ready(g, "014")?.reason == "Ordered")
    // A live backlog build is in progress, so it isn't in the backlog list.
    #expect(ready(g, "015")?.reason == "Live")
    #expect(g.backlog.map(\.id) == ["012"])
    #expect(g.ready.map(\.id) == ["017"])
    #expect(g.readyNotes() == [
        "Marked next, but not ready:",
        "  013 Refunds: waits for 012",
        "  014 Coupons: ordered after 012: 012 is in the backlog",
        "  016 Wallets: held: waits for the sandbox",
        "1 build in the backlog, never ready: chiefstew ready --backlog lists it.",
    ])
}

@Test func roadmapBacklogByStatusRuleAndByGroup() throws {
    let text = """
        ## Stage 1: Checkout

        | #   | Build | Status       |
        | --- | ----- | ------------ |
        | 011 | a     | Planned      |
        | 012 | b     | Someday      |

        ## Stage 2: Loyalty (backlog)

        | #   | Build | Status       |
        | --- | ----- | ------------ |
        | 020 | c     | Planned      |
        | 021 | d     | Next         |
        | 022 | e     | an idea      |
        | 023 | f     | Done         |
        """
    let json: [String: Any] = [
        "file": "r.md", "group": ["match": "^Stage \\d+: (?<name>[^(]+?)(?: \\(|$)", "backlog": "\\(backlog\\)$"],
        "columns": ["num": "#", "name": "Build", "status": "Status"],
        "status": ["done": "^Done", "next": "^Next", "backlog": "^Someday", "planned": "^Planned"],
    ]
    let spec = try RoadmapSpec.parse(json).get()
    let r = RoadmapParser.parse(text, spec)
    #expect(r.groups.map(\.name) == ["Checkout", "Loyalty"])
    let status = Dictionary(r.rows.compactMap { x in x.num.map { ($0, x.status) } }, uniquingKeysWith: { a, _ in a })
    // A status rule, in any group; in a backlog group, planned rows (by rule or by none) only.
    #expect(status == ["011": .planned, "012": .backlog, "020": .backlog, "021": .next, "022": .backlog, "023": .done])
    let lifecycles = PlanParser.builds(from: r).builds.map(\.spec.lifecycle)
    #expect(lifecycles == [.planned, .backlog, .backlog, .next, .backlog, .done])

    guard case .failure(let e) = RoadmapSpec.parse(json.merging(["group": ["match": "^Stage", "backlog": "("]]) { _, new in new }) else {
        Issue.record("expected a problem"); return
    }
    #expect(e.list.map(\.path) == ["roadmap.group.backlog"])
}

// MARK: - --worktree

@Test func worktreeReadsUncommittedEdits() throws {
    let repo = try planRepo(planText)
    try write(repo, "docs/plan.jsonl", planText + line("015", "Coupons", #","lifecycle":"backlog""#) + "\n")
    // The default branch, as always…
    #expect(try PlanReader.readFile(repo: repo.path, file: "docs/plan.jsonl").get().builds.count == 4)
    // …or the working tree, with no revision annotations: it isn't one.
    let p = try PlanReader.readFile(repo: repo.path, file: "docs/plan.jsonl", worktree: true).get()
    #expect(p.builds.count == 5 && p.ref == RoadmapReader.worktreeRef && !p.blob.isEmpty)
    #expect(p.annotations == nil)
    #expect(WorkflowCheck.run(repo: repo.path, worktree: true).text.contains("docs/plan.jsonl on the working tree"))
    #expect(WorkflowCheck.run(repo: repo.path, worktree: true).text.contains("1 in the backlog"))
    #expect(!WorkflowCheck.run(repo: repo.path).text.contains("backlog"))

    // A roadmap too.
    try write(repo, "docs/roadmap.md", "| # | Build | Status |\n| - | - | - |\n| 011 | a | Done |\n")
    var spec = try RoadmapSpec.parse(["file": "docs/roadmap.md", "columns": ["num": "#", "name": "Build", "status": "Status"]]).get()
    // Not committed, so not on main…
    guard case .failure = RoadmapReader.read(repo: repo.path, spec: spec) else { Issue.record("expected a problem"); return }
    spec.fromWorktree = true
    let r = try RoadmapReader.read(repo: repo.path, spec: spec).get()
    #expect(r.rows.map(\.num) == ["011"] && r.ref == RoadmapReader.worktreeRef)
}

/// The hint for a roadmap over its limit says to move finished builds to an archive file and
/// list it in `roadmap.archive`. Following it leaves a roadmap `check` passes, links untouched;
/// moving them without listing the archive doesn't.
@Test func theTooBigHintIsAFixThatWorks() throws {
    func config(_ archive: String) -> String {
        ##"{ v: 1, roadmap: { file: "docs/roadmap.md", "## + archive + ##"columns: { num: "#", name: "Build", status: "Status", depends: ["Needs", "Needs and notes"] }, status: { done: "^Done", planned: "^Planned" }, depends: { section: "Order of work" } } }"##
    }
    func roadmap(_ links: [String], _ rows: [String]) -> String {
        "# Roadmap\n\n## Order of work\n\n| # | Needs and notes |\n|---|---|\n" + links.map { $0 + "\n" }.joined()
            + "\n## Stage 1\n\n| # | Build | Status | Needs |\n|---|---|---|---|\n" + rows.map { $0 + "\n" }.joined()
    }
    let rows = ["| 011 | Login | Done | — |", "| 012 | Cart | Done | 011 |", "| 013 | Checkout | Planned | 012 |"]
    let links = ["| 012 | 011 |", "| 013 | 012, 011 |"]
    let repo = try tempDir().appendingPathComponent("my-app")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    try write(repo, ".chiefstew.json", config(""))
    try write(repo, "docs/roadmap.md", roadmap(links, rows))
    try commit(repo, "init")
    #expect(WorkflowCheck.run(repo: repo.path).ok)

    // Moving 012 out alone leaves links to it, and its own links-table row.
    try write(repo, "docs/roadmap.md", roadmap(links, [rows[0], rows[2]]))
    try write(repo, "docs/roadmap-archive/2026-11.md", "# Archive\n\n## Stage 1\n\n| # | Build | Status | Needs |\n|---|---|---|---|\n\(rows[1])\n")
    try commit(repo, "move 012 only")
    #expect(!WorkflowCheck.run(repo: repo.path).ok)

    // As the hint says: list the archive. Every link stays as it was.
    #expect(RoadmapReader.tooBigHint.contains("roadmap.archive"))
    try write(repo, ".chiefstew.json", config(##"archive: ["docs/roadmap-archive/*.md"], "##))
    try commit(repo, "list the archive")
    let r = WorkflowCheck.run(repo: repo.path)
    #expect(r.ok, "\(r.text)")
    #expect(r.text.contains("and 1 archive file"))
    let spec = try #require(try RepoConfig.load(repo: repo.path).get().roadmap)
    let p = PlanParser.builds(from: try RoadmapReader.read(repo: repo.path, spec: spec).get())
    #expect(p.builds.first { $0.id == "013" }?.spec.dependsOn == ["012", "011"])
    #expect(p.files["012"] == "docs/roadmap-archive/2026-11.md" && p.files["013"] == nil)
    let g = BuildGraph.make(plan: p, repoID: "my-app", snapshot: RepoSnapshot(path: repo.path))
    #expect(g.unknown.isEmpty)
}
