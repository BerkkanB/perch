import Foundation

/// What a session has running besides its own turn: subagents, and shells started in the
/// background (scripts, dev servers, monitors). It can outlive the turn.
struct BackgroundWork: Equatable {
    struct Subagent: Equatable {
        /// What it was asked to do, or its type.
        var task: String
        /// What it's doing right now, e.g. "Reading middleware.ts".
        var activity: String?
        var startedAt = Date.now
        /// Its last event.
        var seenAt = Date.now
        /// Claude Code itself said it outlives the turn, so its end will be announced.
        var isListed = false
    }

    struct Shell: Equatable {
        /// What it's for, in the agent's words, or its command.
        var task: String
        /// Nil for one known only from Claude Code's list, such as a monitor without a process.
        var pid: Int32?
        /// That process's whole command line.
        var command = ""
        var startedAt = Date.now
        /// The TCP ports it listens on, a dev server's say.
        var ports: [Int] = []
        /// Of everything it runs, in bytes.
        var memory: Int64 = 0
        /// Watches for something rather than getting something done.
        var isMonitor = false
        /// Claude Code says it runs, and the next look at the processes will find it or not.
        var isExpected = false

        /// It should come to an end by itself, unlike a server or a monitor.
        var isFinite: Bool { ports.isEmpty && !isMonitor }

        /// It will end, and Perch will see that. Of one without a process nothing says so.
        var isAwaited: Bool { isFinite && (pid != nil || isExpected) }

        /// ":3000 · 240 MB"
        var usage: String {
            (ports.prefix(2).map { ":\($0)" } + (memory > 0 ? [ByteFormat.data(memory)] : [])).joined(separator: " · ")
        }
    }

    /// The running subagents, by agent id.
    var agents: [String: Subagent] = [:]
    var shells: [Shell] = []
    /// What the main conversation just asked of subagents that haven't reported starting yet,
    /// by type: the start event only names the type.
    private var asked: [(type: String, task: String)] = []
    /// Commands sent to the background, to tell them from a turn's own in the process table.
    private var commands: [(key: String, task: String, isMonitor: Bool)] = []

    static func == (a: BackgroundWork, b: BackgroundWork) -> Bool {
        a.agents == b.agents && a.shells == b.shells
    }

    var isEmpty: Bool { agents.isEmpty && shells.isEmpty }

    /// In the order they started.
    var subagents: [Subagent] {
        agents.sorted { ($0.value.startedAt, $0.key) < ($1.value.startedAt, $1.key) }.map(\.value)
    }

    /// "2 agents, 1 script"; nil when there's nothing.
    var counts: String? {
        var parts: [String] = []
        if !agents.isEmpty { parts.append(Self.count(agents.count, "agent")) }
        if !shells.isEmpty { parts.append(Self.count(shells.count, "script")) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// "In the background: 2 agents, 1 script", or what it does when there's just one.
    var summary: String? {
        guard let counts else { return nil }
        let tasks = agents.values.map(\.task) + shells.map(\.task)
        return "In the background: \(tasks.count == 1 ? tasks[0] : counts)"
    }

    static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }

    // MARK: Events

    /// The main conversation calls the Agent tool.
    mutating func ask(_ input: [String: Any]) {
        guard let task = input["description"] as? String, !task.isEmpty else { return }
        asked.append((input["subagent_type"] as? String ?? "general-purpose", ToolDescription.firstLine(task, limit: 200)))
    }

    mutating func start(_ id: String, type: String?) {
        var task = type ?? "agent"
        if let index = asked.firstIndex(where: { $0.type == type }) { task = asked.remove(at: index).task }
        agents[id] = Subagent(task: task)
    }

    /// A subagent uses a tool; one Perch didn't see start counts from now.
    mutating func update(_ id: String, type: String?, activity: String) {
        if agents[id] == nil { start(id, type: type) }
        agents[id]?.activity = activity
        agents[id]?.seenAt = .now
    }

    /// Drops subagents that were interrupted along with the turn, whose end nothing announces:
    /// those quiet for longer than one command may take (10 minutes). For once the turn is over.
    mutating func forgetSilentAgents(now: Date = .now) {
        agents = agents.filter { $0.value.isListed || now.timeIntervalSince($0.value.seenAt) < 600 }
    }

    /// A command goes to the background: `run_in_background`, or the Monitor tool.
    mutating func expect(_ input: [String: Any], isMonitor: Bool = false) {
        guard let command = input["command"] as? String else { return }
        let key = Self.key(command)
        guard key.count >= 3 else { return }
        let description = (input["description"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        commands.removeAll { $0.key == key }
        commands.append((key, ToolDescription.firstLine(description ?? command, limit: 200), isMonitor))
        if commands.count > 30 { commands.removeFirst() }
    }

    mutating func turnEnded() { asked = [] }

    /// Takes over `background_tasks` from a Stop event, the complete list of what outlives the
    /// turn. Claude Code versions too old to send it change nothing. With `looksUpShells`, the
    /// process table says which shells run. This names them, and lists those not found yet until
    /// the next look.
    mutating func reconcile(stopEvent event: [String: Any], looksUpShells: Bool = false) {
        guard let tasks = event["background_tasks"] as? [[String: Any]] else { return }
        let finished: Set<String> = ["completed", "failed", "killed", "stopped", "cancelled"]
        let known = agents
        agents = [:]
        shells = looksUpShells ? shells.filter { $0.pid != nil } : []
        var unlisted = shells.map { Self.letters(BackgroundShells.script(in: $0.command)) }
        for task in tasks {
            if let status = task["status"] as? String, finished.contains(status) { continue }
            let what = [task["description"], task["name"], task["command"], task["agent_type"]].lazy
                .compactMap { $0 as? String }.first { !$0.isEmpty }
                .map { ToolDescription.firstLine($0, limit: 200) }
            switch task["type"] as? String {
            case "subagent", "workflow":
                guard let id = task["id"] as? String else { continue }
                var agent = known[id] ?? Subagent(task: "agent")
                if let what { agent.task = what }
                agent.isListed = true
                agents[id] = agent
            case "shell", "monitor":
                let isMonitor = task["type"] as? String == "monitor"
                expect(task, isMonitor: isMonitor)
                var shell = Shell(task: what ?? "script", isMonitor: isMonitor)
                if looksUpShells, let command = task["command"] as? String {
                    let key = Self.key(command)
                    if let index = unlisted.firstIndex(where: { $0.hasPrefix(key) }) {
                        unlisted.remove(at: index)
                        continue
                    }
                    shell.isExpected = true
                }
                shells.append(shell)
            default:
                continue
            }
        }
    }

    /// Takes over the shells found under the agent's process at `lookedAt`. While a turn runs, its
    /// own commands are among them: only those known to be in the background count, and those that
    /// have run for longer than a turn's own command may (10 minutes).
    mutating func update(shells found: [BackgroundShells.Found], isTurnOver: Bool, lookedAt: Date = .now) {
        let known = shells
        shells = found.compactMap { process in
            let letters = Self.letters(process.script)
            let command = commands.last { letters.hasPrefix($0.key) }
            let old = known.first { $0.pid == process.pid }
            guard isTurnOver || old != nil || command != nil || process.age > 600 else { return nil }
            return Shell(
                task: command?.task ?? old?.task ?? process.title,
                pid: process.pid,
                command: process.command,
                startedAt: old?.startedAt ?? Date.now.addingTimeInterval(-process.age),
                ports: process.ports,
                memory: process.memory,
                isMonitor: command?.isMonitor ?? old?.isMonitor ?? false
            )
        } + known.filter {
            // Reading the processes takes a moment, so this look may be from before it was listed.
            $0.pid == nil && !($0.isExpected && $0.startedAt < lookedAt)
        }
    }

    /// What to look for in a process's letters: the start of the command's first line.
    private static func key(_ command: String) -> String {
        String(letters(command.split(whereSeparator: \.isNewline).first.map(String.init) ?? "").prefix(80))
    }

    /// Without the quotes and spacing, which `ps` shows differently.
    private static func letters(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }
}

/// Finds background shells in the process table. Claude Code runs every Bash command as a
/// `<shell> -c source …/shell-snapshots/snapshot-…` child of its own process, so any still there
/// between turns are background work. Nothing announces their end, hence the looking.
enum BackgroundShells {
    struct Found: Equatable {
        var pid: Int32
        /// The whole command line.
        var command: String
        /// Seconds since it started.
        var age: TimeInterval
        /// It and everything it started, itself first.
        var tree: [Int32] = []
        /// What they use together, in bytes, in steps of 10 MB so it doesn't change at every look.
        var memory: Int64 = 0
        var ports: [Int] = []

        var script: String { BackgroundShells.script(in: command) }

        /// What to call it: the command without what follows it, or any leading `cd` and variables.
        var title: String {
            guard command.contains("eval '") else {
                // A program of its own: without the folder it's in.
                let words = command.split(separator: " ", maxSplits: 1)
                let program = words.first.map { (String($0) as NSString).lastPathComponent } ?? ""
                return ToolDescription.firstLine(([program] + words.dropFirst().map(String.init)).joined(separator: " "), limit: 200)
            }
            var text = script
            for end in ["' < /dev/null", "' \\< /dev/null", "' && pwd"] {
                if let range = text.range(of: end) { text = String(text[..<range.lowerBound]) }
            }
            text = text.replacingOccurrences(of: "'\\''", with: "'").replacingOccurrences(of: "'\"'\"'", with: "'")
            // `ps` writes a line break as \012.
            text = text.replacingOccurrences(of: #"\\+012"#, with: " ", options: .regularExpression)
            let setup = #"^\s*(cd\s+\S+\s*(&&|;)\s*|\w+=(\$\([^)]*\)|"[^"]*"|[^\s;]*)\s*(;|&&)?\s*)"#
            while let range = text.range(of: setup, options: .regularExpression), !range.isEmpty, range.upperBound < text.endIndex {
                text.removeSubrange(range)
            }
            return ToolDescription.firstLine(text, limit: 200)
        }
    }

    /// The agent's command in a process's command line, past the shell setup before it.
    static func script(in command: String) -> String {
        command.range(of: "eval '").map { String(command[$0.upperBound...]) } ?? command
    }

    /// The processes at one moment, from `ps`.
    struct Table {
        private var children: [Int32: [Int32]] = [:]
        private var rows: [Int32: (found: Found, parent: Int32, memory: Int64)] = [:]

        /// Reads lines of pid, parent, elapsed time, memory in KB and command.
        init(_ processes: String) {
            for line in processes.split(whereSeparator: \.isNewline) {
                let fields = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
                guard fields.count == 5, let pid = Int32(fields[0]), let parent = Int32(fields[1]) else { continue }
                let found = Found(pid: pid, command: String(fields[4]), age: BackgroundShells.seconds(fields[2]))
                rows[pid] = (found, parent, (Int64(fields[3]) ?? 0) * 1024)
                children[parent, default: []].append(pid)
            }
        }

        func command(of pid: Int32) -> String? { rows[pid]?.found.command }

        /// `pid` with everything under it and what that uses.
        func found(_ pid: Int32) -> Found? {
            guard var found = rows[pid]?.found else { return nil }
            var stack = [pid]
            var seen: Set<Int32> = []
            while let next = stack.popLast() {
                guard seen.insert(next).inserted else { continue }
                found.tree.append(next)
                found.memory += rows[next]?.memory ?? 0
                stack += children[next] ?? []
            }
            found.memory = (found.memory + 5_000_000) / 10_000_000 * 10_000_000
            return found
        }

        /// The shells under each agent process; a process that's gone is left out.
        func shells(under agents: Set<Int32>) -> [Int32: [Found]] {
            var shells: [Int32: [Found]] = [:]
            for agent in agents where rows[agent] != nil {
                var found: [Found] = []
                var stack = [agent]
                var seen: Set<Int32> = []
                while let pid = stack.popLast() {
                    guard seen.insert(pid).inserted else { continue }
                    for child in children[pid] ?? [] {
                        // Only the outermost shell counts, not what runs inside it.
                        if BackgroundShells.isToolShell(rows[child]?.found.command ?? "") {
                            if let shell = self.found(child) { found.append(shell) }
                        } else {
                            stack.append(child)
                        }
                    }
                }
                shells[agent] = found.sorted { ($1.age, $0.pid) < ($0.age, $1.pid) }
            }
            return shells
        }

        /// What agents started that has lost its parent, so nothing will end it: their shells, and
        /// the processes in `known` (by pid, with their command) seen under one before.
        func leftovers(known: [Int32: String]) -> [Found] {
            rows.values
                .filter { $0.parent == 1 && (BackgroundShells.isToolShell($0.found.command) || known[$0.found.pid] == $0.found.command) }
                .compactMap { found($0.found.pid) }
                .sorted { ($1.age, $0.pid) < ($0.age, $1.pid) }
        }
    }

    /// `ps`'s elapsed time: [[days-]hours:]minutes:seconds.
    static func seconds(_ elapsed: Substring) -> TimeInterval {
        let days = elapsed.split(separator: "-")
        let clock = (days.last ?? "").split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
        return clock + (days.count > 1 ? (Double(days[0]) ?? 0) * 86_400 : 0)
    }

    static func isToolShell(_ command: String) -> Bool {
        // Hooks may run through the same kind of shell; Perch's own isn't background work.
        command.contains("shell-snapshots/snapshot-") && !command.contains("bin/perch-hook")
    }

    static func table() async -> Table? {
        let result = await Shell.run("/bin/ps", ["-A", "-ww", "-o", "pid=,ppid=,etime=,rss=,command="])
        return result.succeeded ? Table(result.stdout) : nil
    }

    /// The TCP ports each of `pids` listens on.
    static func ports(of pids: [Int32]) async -> [Int32: Set<Int>] {
        guard !pids.isEmpty else { return [:] }
        // Exits with 1 when some listen on nothing, so only its output counts.
        let list = pids.map(String.init).joined(separator: ",")
        return ports(in: await Shell.run("/usr/sbin/lsof", ["-nP", "-a", "-p", list, "-iTCP", "-sTCP:LISTEN", "-Fpn"]).stdout)
    }

    /// Reads `lsof -Fpn`: a "p" line for each process, then an "n" line for each of its sockets.
    static func ports(in output: String) -> [Int32: Set<Int>] {
        var ports: [Int32: Set<Int>] = [:]
        var pid: Int32?
        for line in output.split(whereSeparator: \.isNewline) {
            if line.first == "p" {
                pid = Int32(line.dropFirst())
            } else if line.first == "n", let pid, let port = line.split(separator: ":").last.flatMap({ Int($0) }) {
                ports[pid, default: []].insert(port)
            }
        }
        return ports
    }

    /// Ends a script with everything it started: asks first, and after 3 seconds insists. `pid` has
    /// to be running `command` still, since the system gives numbers out again.
    static func stop(_ pid: Int32, command: String) async {
        guard let table = await table(), table.command(of: pid) == command, let found = table.found(pid) else { return }
        let commands = found.tree.map { ($0, table.command(of: $0)) }
        for pid in found.tree.reversed() { kill(pid, SIGTERM) }
        try? await Task.sleep(for: .seconds(3))
        guard let later = await self.table() else { return }
        for (pid, command) in commands where command != nil && later.command(of: pid) == command { kill(pid, SIGKILL) }
    }
}

/// The Claude Code sessions already running when Perch starts, from the file each keeps in
/// `~/.claude/sessions`. Without them, a session that's quiet but has a script running wouldn't
/// show until its next event.
enum RunningSessions {
    struct Entry: Equatable {
        var id: String
        var pid: Int32
        var cwd: String
        var title: String?
        var startedAt: Date
        /// When it last went from idle to busy or back.
        var activeAt: Date
        var isBusy: Bool
        /// Says so itself; false also when it doesn't say.
        var isIdle: Bool
        var isDesktopApp: Bool
        /// The Claude app's own id for it.
        var appSessionID: String?
    }

    /// Every configuration folder's, for sessions run with another `CLAUDE_CONFIG_DIR` too.
    static var directories: [URL] { ClaudeConfigs.all().map { $0.appendingPathComponent("sessions") } }

    static func read(from directories: [URL] = directories) -> [Entry] {
        let files = directories.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            guard let data = try? Data(contentsOf: file), let entry = entry(data),
                  isRunning(entry.pid, since: entry.startedAt) else { return nil }
            return entry
        }
    }

    /// Whether `pid` is still the process that wrote the file. A crash or a restart leaves files
    /// behind, and the number may be another program's by now, which then started later.
    static func isRunning(_ pid: Int32, since startedAt: Date) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return TimeInterval(info.pbi_start_tvsec) <= startedAt.timeIntervalSince1970 + 60
    }

    static func entry(_ data: Data) -> Entry? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["sessionId"] as? String,
              let pid = (json["pid"] as? NSNumber)?.int32Value,
              json["kind"] as? String ?? "interactive" == "interactive"
        else { return nil }
        func date(_ key: String) -> Date? {
            (json[key] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        }
        let startedAt = date("startedAt") ?? .now
        return Entry(
            id: id, pid: pid, cwd: json["cwd"] as? String ?? "",
            title: (json["name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            startedAt: startedAt,
            activeAt: date("statusUpdatedAt") ?? date("updatedAt") ?? startedAt,
            isBusy: json["status"] as? String == "busy",
            isIdle: json["status"] as? String == "idle",
            isDesktopApp: json["entrypoint"] as? String == "claude-desktop",
            appSessionID: json["hostSessionId"] as? String
        )
    }
}
