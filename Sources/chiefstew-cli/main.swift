// `chiefstew`: the command bundled in Chief Stew.app (Contents/Helpers/chiefstew).
//
//   chiefstew hook notify|stop|prompt|active|end
//       For Claude Code hooks: reads the hook's JSON on stdin and writes the matching agent
//       event (docs/event-contract.md § 3.2). Prints nothing, always exits 0, and does nothing
//       when Chief Stew isn't installed. Chief Stew's Add Repo wizard installs these hooks.
//
//   chiefstew emit <kind> [--build 012] [--gate review] [--phase 3] [--slug name]
//                         [--lane full] [--message "text"] [--session id] [--agent name]
//                         [--repo path]
//       For a repo's own scripts: report progress (phase.started, gate.waiting, build.closed, …)
//       without writing an emitter. The repo defaults to the git checkout of the current folder.
//       Exits 0 even when skipped, so it never breaks the caller.
//
//   chiefstew status [--repo path]
//       Prints the repo's build status as contract JSON (§ 4): from its .chiefstew.json workflow
//       (the built-in engine) or its status command.
//
//   chiefstew check [--repo path] [--worktree]
//       Explains what Chief Stew makes of the repo's .chiefstew.json workflow: every build, and per
//       field what matched or why not. Exits 1 if anything didn't resolve. For agents to iterate.
//
//   chiefstew init [--repo path] [--force]
//       Writes a starter .chiefstew.json (uncommitted) based on the repo's worktrees and branches.
//
//   chiefstew roadmap [--repo path] [--workflow file] [--worktree]
//       Prints the repo's roadmap as Chief Stew read it, as JSON. For diagnosis only: the shape
//       isn't part of the contract.
//
//   --worktree (check, roadmap, plan, ready): read the roadmap or plan file from the working
//       tree instead of the default branch, to preview an edit before committing it.
//
//   chiefstew plan [--repo path] [--workflow file]
//       Prints the repo's plan joined with status as a chiefstew/v1 BuildList (contract § 4d):
//       every build with its computed status, unlocks and conditions.
//
//   chiefstew ready [--repo path | --all] [--workflow file] [--worktree] [--backlog | --everyone]
//       Prints a BuildList of the builds whose Ready condition is True, in plan order, that are
//       unclaimed or claimed by you. `--everyone`: every ready build, yours first, then the
//       unclaimed, then each other person's. `--all` covers every repo registered in Chief
//       Stew. On stderr, for a person: why each build marked next isn't ready, how many are in
//       the backlog, and how many others have claimed. `--backlog`: the backlog's builds instead.
//
//   chiefstew me [add NAME | remove NAME] [--repo path]
//       Who "me" is for claims: the repo's git name and email, plus your aliases (Chief Stew's
//       own setting, for every repo; never written to the repo).
//
//   chiefstew prompt [roadmap|plan] [--repo path]
//       Prints the setup prompt, for any coding agent: chiefstew prompt | claude -p
//       `roadmap`: only the roadmap, for a repo that's already set up.
//       `plan`: the plan with its links (contract § 4d).
//
//   chiefstew version

import AppKit
import ChiefStewCore
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
let paths = Paths()

func usage() -> Never {
    FileHandle.standardError.write(
        Data(
            """
            usage: chiefstew status [--repo path] [--workflow file]   build status as contract JSON
                   chiefstew check  [--repo path] [--workflow file] [--worktree]   explain the repo's workflow description
                   chiefstew init   [--repo path] [--force]   write a starter .chiefstew.json
                   chiefstew roadmap [--repo path] [--workflow file] [--worktree]  the roadmap as read, as JSON
                   chiefstew plan   [--repo path] [--workflow file] [--worktree]   the plan with computed status (BuildList)
                   chiefstew ready  [--repo path | --all] [--workflow file] [--worktree] [--backlog | --everyone]
                                    builds that can start now, unclaimed or yours (BuildList);
                                    --everyone: everyone's, by person; --backlog: the backlog
                   chiefstew me     [add NAME | remove NAME] [--repo path]   who "me" is for claims; your aliases
                   chiefstew prompt [roadmap|plan] [--repo path]   print the setup prompt for a coding agent
                   chiefstew emit <kind> [--build nnn] [--gate name] [--phase n] [--slug s]
                                  [--lane l] [--message text] [--session id] [--agent a] [--repo path]
                   chiefstew hook notify|stop|prompt|active|end     (for Claude Code hooks)
                   chiefstew version

            """.utf8))
    exit(2)
}

func hasInbox() -> Bool {
    var isDir: ObjCBool = false
    return FileManager.default.fileExists(atPath: paths.inbox.path, isDirectory: &isDir) && isDir.boolValue
}

func hook(_ sub: String?) -> Never {
    let kinds = [
        "notify": "agent.needs_input", "stop": "agent.stopped", "prompt": "agent.resumed",
        "active": "agent.active", "end": "agent.ended",
    ]
    guard let sub, let kind = kinds[sub], hasInbox() else { exit(0) }
    let fm = FileManager.default
    // PostToolUse fires after every tool call: stop before reading anything unless some
    // session is waiting for an answer.
    if sub == "active" {
        let waiting = (try? fm.contentsOfDirectory(atPath: paths.waiting.path)) ?? []
        if waiting.isEmpty { exit(0) }
    }
    var input: [String: Any] = [:]
    if isatty(0) == 0 {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        input = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
    guard let session = input["session_id"] as? String, !session.isEmpty else { exit(0) }
    if sub == "active",
        !fm.fileExists(atPath: paths.waiting.appendingPathComponent(Paths.markerName(session)).path)
    {
        exit(0)
    }
    // The session belongs to the project it was started in (Claude Code sets CLAUDE_PROJECT_DIR
    // for hooks), not wherever it last cd'd to.
    let env = ProcessInfo.processInfo.environment
    let cwd = env["CLAUDE_PROJECT_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        ?? input["cwd"] as? String ?? fm.currentDirectoryPath
    let checkout = Emitter.checkout(of: cwd)
    var event: [String: Any] = [
        "kind": kind, "repo": checkout?.repo ?? PathMatch.normalize(cwd), "session": session,
        "agent": "claude-code", "producer": "chiefstew-hook",
    ]
    if let c = checkout, c.worktree != c.repo { event["worktree"] = c.worktree }
    // Which app is running the session (Terminal, iTerm, VS Code…), so "Go to session" can
    // bring it forward.
    let host = HostApp.find()
    if let h = host.app {
        event["host_app"] = h.bundleID
        event["host_pid"] = Int(h.pid)
    }
    if let tty = host.tty { event["tty"] = tty }
    if sub == "notify" {
        if let m = input["message"] as? String { event["message"] = m }
        if let t = input["notification_type"] as? String { event["notification_type"] = t }
    }
    Emitter.emit(event, paths: paths)
    // The hook keeps the waiting marker itself, as it fires, so the next tool call or prompt
    // clears the wait even before Chief Stew has read this event.
    let marker = paths.waiting.appendingPathComponent(Paths.markerName(session))
    if sub == "notify" {
        let parsed = try? Event.parse(
            JSONSerialization.data(withJSONObject: event.merging(["v": 1]) { a, _ in a }), fallbackDate: Date())
        if parsed?.asksForInput == true {
            try? fm.createDirectory(at: paths.waiting, withIntermediateDirectories: true)
            fm.createFile(atPath: marker.path, contents: Data())
        }
    } else {
        try? fm.removeItem(at: marker)
    }
    exit(0)
}

/// Walks up from this hook process to the GUI app hosting the agent (and the terminal device).
enum HostApp {
    static func find() -> (app: (pid: pid_t, bundleID: String)?, tty: String?) {
        var pid = getppid()
        var tty: String?
        for _ in 0..<24 {
            guard pid > 1, let info = proc(pid) else { break }
            if tty == nil, info.kp_eproc.e_tdev != -1, let name = devname(info.kp_eproc.e_tdev, S_IFCHR) {
                tty = String(cString: name)
            }
            if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
                let bundle = app.bundleIdentifier
            {
                return ((pid, bundle), tty)
            }
            pid = info.kp_eproc.e_ppid
        }
        return (nil, tty)
    }

    private static func proc(_ pid: pid_t) -> kinfo_proc? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info
    }
}

func emit(_ rest: [String]) -> Never {
    guard let kind = rest.first, !kind.hasPrefix("--") else { usage() }
    var event: [String: Any] = ["kind": kind, "producer": "chiefstew-emit"]
    var repoFolder = FileManager.default.currentDirectoryPath
    var i = 1
    while i < rest.count {
        let flag = rest[i]
        guard i + 1 < rest.count else { usage() }
        let value = rest[i + 1]
        switch flag {
        case "--build", "--gate", "--slug", "--lane", "--message", "--session", "--agent":
            event[String(flag.dropFirst(2))] = value
        case "--phase":
            guard let n = Int(value) else { usage() }
            event["phase"] = n
        case "--repo": repoFolder = value
        default: usage()
        }
        i += 2
    }
    guard hasInbox() else { exit(0) }
    let checkout = Emitter.checkout(of: repoFolder)
    event["repo"] = checkout?.repo ?? PathMatch.normalize(repoFolder)
    if let c = checkout, c.worktree != c.repo { event["worktree"] = c.worktree }
    // Validate against the contract before writing, so a typo is reported, not dropped.
    if let data = try? JSONSerialization.data(withJSONObject: event.merging(["v": 1]) { a, _ in a }) {
        do {
            _ = try Event.parse(data, fallbackDate: Date())
        } catch {
            FileHandle.standardError.write(Data("chiefstew emit: \(error)\n".utf8))
            exit(0)
        }
    }
    Emitter.emit(event, paths: paths)
    exit(0)
}

/// The repo for status/check/init/prompt: `--repo`, else the git checkout of the current folder
/// (its main working tree).
func repoArg(_ rest: [String]) -> String {
    // An explicit --repo is taken as given; the current folder goes up to its repo's root.
    if let i = rest.firstIndex(of: "--repo"), rest.indices.contains(i + 1) {
        return PathMatch.normalize(URL(fileURLWithPath: rest[i + 1]).path)
    }
    let folder = FileManager.default.currentDirectoryPath
    return Emitter.checkout(of: folder)?.repo ?? PathMatch.normalize(folder)
}

/// This executable's real location, however it was called (by name from PATH, or a symlink).
func selfURL() -> URL {
    URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath()
}

/// Contents/Helpers/chiefstew → Contents/Resources/<name> in the enclosing app.
func bundled(_ name: String) -> String? {
    let helpers = selfURL().deletingLastPathComponent()
    let url = helpers.deletingLastPathComponent().appendingPathComponent("Resources/\(name)")
    return try? String(contentsOf: url, encoding: .utf8)
}

func status(_ rest: [String]) -> Never {
    let repo = repoArg(rest)
    if let file = workflowArg(rest) {
        switch RepoConfig.load(repo: repo, file: file) {
        case .success(let c) where c.workflow != nil:
            let report = WorkflowEngine(repo: repo, spec: c.workflow!).run().report
            let data = (try? JSONSerialization.data(withJSONObject: StatusJSON.encode(report), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
            print(String(decoding: data, as: UTF8.self))
            exit(0)
        case .success: FileHandle.standardError.write(Data("\(file) has no workflow\n".utf8))
        case .failure(let e): FileHandle.standardError.write(Data("\(e.description)\n".utf8))
        }
        exit(1)
    }
    let client = StatusClient(node: nil, environment: ProcessInfo.processInfo.environment)
    let sem = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var out: Swift.Result<StatusReport?, StatusError> = .success(nil)
    Task {
        var c = client
        if let login = try? await LoginEnvironment.resolve() { c = StatusClient(login: login) }
        out = await c.status(repo: repo)
        sem.signal()
    }
    sem.wait()
    switch out {
    case .success(let report?):
        let data = (try? JSONSerialization.data(withJSONObject: StatusJSON.encode(report), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        print(String(decoding: data, as: UTF8.self))
        exit(0)
    case .success(nil):
        FileHandle.standardError.write(Data("No status for this repo (no .chiefstew.json): only its agents are shown. Try: chiefstew init\n".utf8))
        exit(1)
    case .failure(let e):
        FileHandle.standardError.write(Data("\(e.description)\n".utf8))
        exit(1)
    }
}

/// `--workflow file`: try a description without writing it into the repo.
func workflowArg(_ rest: [String]) -> String? {
    rest.firstIndex(of: "--workflow").flatMap { rest.indices.contains($0 + 1) ? rest[$0 + 1] : nil }
}

func check(_ rest: [String]) -> Never {
    let repo = repoArg(rest)
    let r = WorkflowCheck.run(repo: repo, file: workflowArg(rest), client: loginClient(), worktree: rest.contains("--worktree"), aliases: Aliases.load(appDefaults()))
    print(r.text)
    // From Chief Stew's journal: does this repo also send agent events of its own?
    var state = EventState()
    for e in EventJournal(paths: paths).replay() { state.apply(e) }
    if let seen = state.doubledRepos(now: Date())[PathMatch.normalize(repo)] {
        print("\n" + EventState.doubledHint + " (last seen \(Durations.ago(Date().timeIntervalSince(seen))))")
    }
    exit(r.ok ? 0 : 1)
}

func initRepo(_ rest: [String]) -> Never {
    let repo = repoArg(rest)
    let file = (repo as NSString).appendingPathComponent(RepoConfig.fileName)
    if FileManager.default.fileExists(atPath: file) && !rest.contains("--force") {
        FileHandle.standardError.write(Data("\(file) already exists (use --force to replace it)\n".utf8))
        exit(1)
    }
    do {
        try Data(WorkflowInit.basic(repo: repo).utf8).write(to: URL(fileURLWithPath: file))
    } catch {
        FileHandle.standardError.write(Data("couldn't write \(file): \(error.localizedDescription)\n".utf8))
        exit(1)
    }
    print("Wrote \(file) (not committed). Next: chiefstew check")
    exit(0)
}

func prompt(_ rest: [String]) -> Never {
    let repo = repoArg(rest)
    let config = (try? RepoConfig.load(repo: repo).get()) ?? RepoConfig(status: nil, sweep: nil, source: .none)
    // Called by name from PATH: say `chiefstew`; otherwise the full path of this copy.
    let argv0 = CommandLine.arguments[0]
    let cli = argv0.contains("/") ? selfURL().path : argv0
    if rest.first == "plan" {
        print(SetupPrompt.plan(repo: repo, config: config, contract: bundled("event-contract.md"), workflowDoc: bundled("workflow.md"), cli: cli))
        exit(0)
    }
    if rest.first == "roadmap" {
        print(SetupPrompt.roadmap(repo: repo, config: config, workflowDoc: bundled("workflow.md"), cli: cli))
        exit(0)
    }
    print(SetupPrompt.make(
        repo: repo, config: config, problem: nil, contract: bundled("event-contract.md"),
        workflowDoc: bundled("workflow.md"), cli: cli))
    exit(0)
}

func roadmap(_ rest: [String]) -> Never {
    let repo = repoArg(rest)
    func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("\(message)\n".utf8))
        exit(1)
    }
    let config: RepoConfig
    switch RepoConfig.load(repo: repo, file: workflowArg(rest)) {
    case .failure(let e): fail(e.description)
    case .success(let c): config = c
    }
    if let p = config.roadmapProblem { fail(p) }
    guard var spec = config.roadmap else { fail("No roadmap in .chiefstew.json. Try: chiefstew prompt roadmap") }
    spec.fromWorktree = rest.contains("--worktree")
    switch RoadmapReader.read(repo: repo, spec: spec) {
    case .failure(let p): fail(p.message + (p.hint.map { "\n\($0)" } ?? ""))
    case .success(let r):
        let data = (try? JSONSerialization.data(
            withJSONObject: RoadmapJSON.encode(r), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        print(String(decoding: data, as: UTF8.self))
        exit(0)
    }
}

/// A status client with the owner's login PATH (as the app uses), else this process's.
func loginClient() -> StatusClient {
    let sem = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var client = StatusClient(node: nil, environment: ProcessInfo.processInfo.environment)
    Task {
        if let login = try? await LoginEnvironment.resolve() { client = StatusClient(login: login) }
        sem.signal()
    }
    sem.wait()
    return client
}

/// One repo's plan joined with its status and agents: what `plan` and `ready` print.
/// Problems go in `errors`; a graph is still returned when only status failed. No graph and no
/// errors: the repo has no plan or roadmap.
func buildGraph(repo: String, file: String?, client: StatusClient, worktree: Bool = false) -> (graph: BuildGraph?, errors: [String], me: Identity?) {
    var config: RepoConfig
    switch RepoConfig.load(repo: repo, file: file) {
    case .failure(let e): return (nil, [e.description], nil)
    case .success(let c): config = c
    }
    config.fromWorktree = worktree
    guard let read = PlanReader.read(repo: repo, config: config, client: client) else { return (nil, [], nil) }
    let plan: Plan
    switch read {
    case .failure(let p): return (nil, [p.message + (p.hint.map { "\n\($0)" } ?? "")], nil)
    case .success(let p): plan = p
    }
    // Status, as `chiefstew status` reads it.
    var snapshot = RepoSnapshot(path: repo)
    var errors: [String] = []
    let sem = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var out: Swift.Result<StatusReport?, StatusError> = .success(nil)
    Task {
        if let spec = config.workflow {
            out = .success(await StatusClient.runEngine(repo: repo, spec: spec))
        } else if config.status != nil {
            out = await client.status(repo: repo)
        }
        sem.signal()
    }
    sem.wait()
    switch out {
    case .success(let report): snapshot.status = report
    case .failure(let e):
        snapshot.statusError = RepoError(message: e.description, since: Date())
        errors.append("status couldn't be read, so nothing can be called ready: \(e.description)")
    }
    // Agent counts, from Chief Stew's journal, when Chief Stew is installed.
    var board: Board?
    if hasInbox() {
        var state = EventState()
        for e in EventJournal(paths: paths).replay() { _ = state.apply(e) }
        board = Board.make(repos: [snapshot], agents: state.agents.current(now: Date()), now: Date())
    }
    // Claims: the repo's own source, read here (the app never runs it).
    var claims: Claims?
    if let p = config.claimsProblem {
        errors.append("claims in .chiefstew.json: \(p)")
    } else if let spec = config.claims {
        switch ClaimsReader.read(repo: repo, spec: spec, client: client) {
        case .success(let c): claims = c
        case .failure(let p): errors.append("claims couldn't be read, so only the plan's claims count: \(p.message)")
        }
    }
    let me = Identity.read(repo: repo, aliases: Aliases.load(appDefaults()))
    let graph = BuildGraph.make(
        plan: plan, repoID: config.repoID(repo: repo), snapshot: snapshot, board: board, claims: claims, me: me,
        requires: config.readyRequires)
    return (graph, errors, me)
}

/// The app's own defaults domain: its bundle ID, read from the enclosing app.
func appDefaults() -> UserDefaults? {
    let app = selfURL().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return UserDefaults(suiteName: Bundle(url: app)?.bundleIdentifier ?? RegisteredRepos.defaultBundleID)
}

func me(_ rest: [String]) -> Never {
    let defaults = appDefaults()
    var aliases = Aliases.load(defaults)
    switch rest.first {
    case "add", "remove":
        guard rest.count >= 2, !rest[1].hasPrefix("--") else { usage() }
        let name = rest[1]
        if rest[0] == "add" {
            aliases.append(name)
        } else {
            let before = aliases.count
            aliases.removeAll { Identity.normalize($0) == Identity.normalize(name) }
            if aliases.count == before {
                FileHandle.standardError.write(Data("\(name) isn't one of your aliases.\n".utf8))
                exit(1)
            }
        }
        Aliases.save(aliases, to: defaults)
        aliases = Aliases.load(defaults)
    case nil, "--repo": break
    default: usage()
    }
    let repo = repoArg(rest)
    let id = Identity.read(repo: repo, aliases: aliases)
    print("In \(URL(fileURLWithPath: repo).lastPathComponent), claims are yours when they name: \(id.description)")
    if id.name == nil && id.email == nil {
        print("Set a git identity (git config user.name, user.email) or add an alias: chiefstew me add NAME")
    } else if aliases.isEmpty {
        print("Claimed under another name too? chiefstew me add NAME (kept in Chief Stew's settings, for every repo)")
    }
    exit(0)
}

func planCommand(_ rest: [String], readyOnly: Bool) -> Never {
    var repos: [String]
    if rest.contains("--all") {
        guard readyOnly, !rest.contains("--worktree") else { usage() }
        // The app's own defaults domain: its bundle ID, read from the enclosing app.
        let app = selfURL().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let id = Bundle(url: app)?.bundleIdentifier ?? RegisteredRepos.defaultBundleID
        repos = RegisteredRepos.load(environment: ProcessInfo.processInfo.environment, defaults: UserDefaults(suiteName: id))
        if repos.isEmpty {
            FileHandle.standardError.write(Data("No repos registered in Chief Stew (\(id)).\n".utf8))
            exit(1)
        }
    } else {
        repos = [repoArg(rest)]
    }
    let client = loginClient()
    var items: [Build] = []
    var failed = false
    var read = false
    for repo in repos {
        let (graph, errors, me) = buildGraph(repo: repo, file: workflowArg(rest), client: client, worktree: rest.contains("--worktree"))
        for e in errors {
            let prefix = repos.count > 1 ? "\(URL(fileURLWithPath: repo).lastPathComponent): " : ""
            FileHandle.standardError.write(Data("\(prefix)\(e)\n".utf8))
            failed = true
        }
        guard let graph else {
            // With --all, a repo without a plan simply has nothing to offer.
            if errors.isEmpty && repos.count == 1 && !rest.contains("--all") {
                FileHandle.standardError.write(Data("No plan or roadmap in .chiefstew.json. Try: chiefstew prompt plan\n".utf8))
                exit(1)
            }
            continue
        }
        read = true
        if !readyOnly {
            items += graph.builds
        } else if rest.contains("--backlog") {
            items += graph.backlog
        } else {
            let everyone = rest.contains("--everyone")
            items += graph.ready(everyone: everyone)
            // For a person reading: stdout stays the contract's BuildList.
            let label = repos.count > 1 ? URL(fileURLWithPath: repo).lastPathComponent : nil
            for note in graph.readyNotes(repoLabel: label) + graph.claimNotes(everyone: everyone, me: me, repoLabel: label) {
                FileHandle.standardError.write(Data("\(note)\n".utf8))
            }
        }
    }
    if !read && !rest.contains("--all") { exit(1) }
    print(BuildList(items: items, generatedAt: Date()).json())
    exit(failed ? 1 : 0)
}

switch args.first {
case "status": status(Array(args.dropFirst()))
case "plan": planCommand(Array(args.dropFirst()), readyOnly: false)
case "ready": planCommand(Array(args.dropFirst()), readyOnly: true)
case "check": check(Array(args.dropFirst()))
case "me": me(Array(args.dropFirst()))
case "init": initRepo(Array(args.dropFirst()))
case "prompt": prompt(Array(args.dropFirst()))
case "roadmap": roadmap(Array(args.dropFirst()))
case "hook": hook(args.dropFirst().first)
case "emit": emit(Array(args.dropFirst()))
case "version", "--version":
    // Contents/Helpers/chiefstew → the enclosing .app's Info.plist.
    let app = selfURL().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let info = Bundle(url: app)?.infoDictionary ?? [:]
    let version = info["CFBundleShortVersionString"] as? String ?? "dev"
    let build = info["CFBundleVersion"] as? String ?? "?"
    print("chiefstew \(version) (build \(build))")
default: usage()
}
