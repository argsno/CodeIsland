import Foundation
import Darwin
import CodeIslandCore

struct HerdrRoutingIdentity: Equatable {
    let paneId: String
    let socketPath: String
    let binaryPath: String?
}

enum HerdrController {
    typealias Runner = (
        _ path: String,
        _ args: [String],
        _ env: [String: String],
        _ timeout: TimeInterval
    ) -> Data?

    /// Where Herdr is asked about this session — nil when it must not be.
    /// A remote session's pane belongs to the Herdr on its own host, so
    /// nothing here is ever run for it, whatever its hooks carried.
    static func identity(from session: SessionSnapshot) -> HerdrRoutingIdentity? {
        guard !session.isRemote, session.hasHerdrRoute else { return nil }
        let pane = session.herdrPaneId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // The pane id goes to the binary as an argument; one that starts
        // like an option would be read as one.
        guard !pane.hasPrefix("-") else { return nil }
        let socket = session.herdrSocketPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let binary = session.herdrBinaryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        return HerdrRoutingIdentity(
            paneId: pane,
            socketPath: socket,
            binaryPath: binary?.isEmpty == false ? binary : nil
        )
    }

    static func shouldRoute(_ session: SessionSnapshot) -> Bool {
        !session.isRemote
            && session.hostHarness == nil
            && session.tmuxPane?.isEmpty != false
            && session.zellijPaneId?.isEmpty != false
            && identity(from: session) != nil
    }

    static func focus(
        _ identity: HerdrRoutingIdentity,
        runner: Runner = productionRunner
    ) -> Bool {
        guard let executable = executable(for: identity) else { return false }
        return runner(
            executable,
            ["agent", "focus", identity.paneId],
            ["HERDR_SOCKET_PATH": identity.socketPath],
            2
        ) != nil
    }

    static func isFocused(
        _ identity: HerdrRoutingIdentity,
        runner: Runner = productionRunner
    ) -> Bool {
        guard let executable = executable(for: identity),
              let data = runner(
                executable,
                ["agent", "get", identity.paneId],
                ["HERDR_SOCKET_PATH": identity.socketPath],
                1
              ),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let agent = result["agent"] as? [String: Any] else {
            return false
        }
        return agent["focused"] as? Bool == true
    }

    // MARK: - The window that shows the pane

    /// One process as the client walk needs it. `arguments`, `tty` and
    /// `environment` are filled for Herdr's own processes only; the rest of the
    /// table is there to walk parents.
    struct ProcessFacts: Equatable {
        let pid: pid_t
        let parentPid: pid_t?
        let executablePath: String?
        var arguments: [String] = []
        var tty: String? = nil
        /// The hosting app's own ids from the client's env — currently Rex's,
        /// which name the block that shows the pane.
        var environment: [String: String] = [:]
    }

    /// This Mac as the host resolution sees it, so the resolver can be tested
    /// without one.
    struct HostFacts: Equatable {
        var processes: [ProcessFacts] = []
        var appBundleByPid: [pid_t: String] = [:]
        var frontmostBundleId: String? = nil
        var windowOwnerPidsFrontToBack: [pid_t] = []
    }

    /// The terminal app whose window shows the pane, plus the Herdr client's
    /// tty when the process table named it — what a tab-level switch matches
    /// on. A client started from Rex also names its block there: the app on
    /// its own may still be showing another block, so the block is what has to
    /// be selected for the pane to come into sight.
    struct HostTarget: Equatable {
        let bundleId: String
        let clientTty: String?
        var rexBlockId: String? = nil
        var rexServer: String? = nil
        var rexBinDir: String? = nil
    }

    /// The window a click should raise: the terminal app running the Herdr
    /// client that shows the pane.
    ///
    /// The pane's own env cannot answer this. Herdr names itself in every pane
    /// (`TERM_PROGRAM=herdr`) and carries no `__CFBundleIdentifier` of its own,
    /// so with several terminals open nothing there says which window the pane
    /// is in — and what the env does carry (a bundle inherited when the server
    /// started) goes stale the moment the user attaches from another terminal.
    /// The client process is the ground truth: its tty belongs to exactly one
    /// terminal app.
    static func hostTarget(
        for session: SessionSnapshot,
        facts: HostFacts,
        terminals: [(name: String, bundleId: String)]
    ) -> HostTarget? {
        guard !session.isRemote else { return nil }
        let clients = facts.processes.filter(isClientProcess)
        // A client that is attached but whose window nothing names is not an
        // invitation to guess: what the card carries is the bundle of wherever
        // the server was started, which is only current when nothing is attached.
        if !clients.isEmpty { return clientHostTarget(clients, facts: facts) }
        // No client to follow — detached, or the table could not be read. What
        // the card recorded is then all there is, and it is only ever a guess
        // about which terminal the user is in.
        if let bundleId = trimmed(session.termBundleId), !bundleId.isEmpty {
            return HostTarget(bundleId: bundleId, clientTty: nil)
        }
        // A pane of Herdr's app reports libghostty's `TERM_PROGRAM=ghostty`,
        // which names the terminal library, not the app showing the pane: the
        // app itself is the window (TerminalActivator.activateHerdrApp).
        if session.hasHerdrAppRoute { return nil }
        guard let app = trimmed(session.termApp)?.lowercased(), !app.isEmpty else { return nil }
        guard let match = terminals.first(where: { terminal in
            let name = terminal.name.lowercased()
            return app == name || app == "\(name).app"
        }) else { return nil }
        return HostTarget(bundleId: match.bundleId, clientTty: nil)
    }

    /// Whether the card names Herdr itself as its terminal — true for every
    /// card of a Herdr pane, whose env says `TERM_PROGRAM=herdr`. Such a card
    /// has no terminal app of its own to fall back to when its pane cannot be
    /// found.
    static func isHerdrTerminal(_ session: SessionSnapshot) -> Bool {
        guard let app = trimmed(session.termApp)?.lowercased() else { return false }
        return app == "herdr" || app == "herdr.app"
    }

    /// Whether a click belongs to Herdr: a route to a pane, or a card Herdr
    /// named for itself when nothing inner claims it — the route can be lost
    /// (an older hook, a plugin that does not forward it) while the pane is
    /// still there. The multiplexer precedence is `shouldRoute`'s.
    static func isHerdrHosted(_ session: SessionSnapshot) -> Bool {
        if shouldRoute(session) { return true }
        return isHerdrTerminal(session)
            && session.hostHarness == nil
            && session.tmuxPane?.isEmpty != false
            && session.zellijPaneId?.isEmpty != false
    }

    /// The whole process table, with arguments and tty read only for processes
    /// that could be a Herdr client. Meant for a background queue: it is a few
    /// libproc calls per process.
    static func processFacts(
        processIds: () -> [pid_t] = ProcessTable.allProcessIds,
        executablePath: (pid_t) -> String? = { ProcessTable.executablePath(for: $0) },
        parentPids: () -> [pid_t: pid_t] = ProcessTable.parentPids,
        arguments: (pid_t) -> [String]? = { ProcessTable.getProcessArgs($0) },
        tty: (pid_t) -> String? = { ProcessRunner.ttyForPid($0) },
        environment: (pid_t, Set<String>) -> [String: String]? = { ProcessTable.environment(for: $0, keys: $1) }
    ) -> [ProcessFacts] {
        // One bulk read: reading a parent per pid leaves nothing to walk
        // through below the shell when the kernel refuses that pid.
        let parents = parentPids()
        return processIds().map { pid in
            let path = executablePath(pid)
            let isHerdr = path.map { ($0 as NSString).lastPathComponent == "herdr" } ?? false
            return ProcessFacts(
                pid: pid,
                parentPid: parents[pid],
                executablePath: path,
                arguments: isHerdr ? (arguments(pid) ?? []) : [],
                tty: isHerdr ? tty(pid) : nil,
                environment: isHerdr ? (environment(pid, hostEnvironmentKeys) ?? [:]) : [:]
            )
        }
    }

    /// Ids a hosting app exports to its own panes. The client's copy is the
    /// one that shows the pane; Herdr's panes only inherit the server's.
    private static let hostEnvironmentKeys: Set<String> = ["REX_BLOCK", "REX_SERVER", "REX_BIN_DIR"]

    /// Herdr's subcommands: a process that runs one is a server or a one-shot
    /// call (`agent focus`), never an attached client.
    private static let oneshotArguments: Set<String> = [
        "agent", "api", "channel", "completion", "config", "integration", "machine",
        "notification", "pane", "server", "session", "status", "tab", "update",
        "worktree", "workspace",
        "--help", "-h", "--version", "-v", "--skill", "--default-config", "--handoff",
    ]

    private static func clientHostTarget(
        _ clients: [ProcessFacts],
        facts: HostFacts
    ) -> HostTarget? {
        let byPid = Dictionary(facts.processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })

        var candidates: [HostTarget] = []
        var candidatePids: [pid_t] = []
        for client in clients {
            guard let host = hostApp(for: client, processes: byPid, appBundleByPid: facts.appBundleByPid) else { continue }
            candidates.append(HostTarget(
                bundleId: host.bundleId,
                clientTty: client.tty,
                rexBlockId: host.rexBlockId,
                rexServer: host.rexServer,
                rexBinDir: host.rexBinDir
            ))
            candidatePids.append(host.appPid ?? 0)
        }
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }

        // Several clients are attached to the same server, and they all show
        // the pane a focus command selects. What is left to choose is which of
        // their windows to raise: the one in front, or else the one whose
        // window is topmost on screen.
        if let frontmost = facts.frontmostBundleId,
           let found = candidates.first(where: { $0.bundleId == frontmost }) {
            return found
        }
        for owner in facts.windowOwnerPidsFrontToBack {
            if let index = candidatePids.firstIndex(of: owner), owner != 0 {
                return candidates[index]
            }
        }
        // Raising one app covers every client in it, so that is still exact;
        // two different apps with nothing to order them is a guess.
        let bundles = Set(candidates.map(\.bundleId))
        guard bundles.count == 1, let only = bundles.first else { return nil }
        return HostTarget(bundleId: only, clientTty: nil)
    }

    private struct HostApp {
        let bundleId: String
        let appPid: pid_t?
        var rexBlockId: String? = nil
        var rexServer: String? = nil
        var rexBinDir: String? = nil
    }

    private static func hostApp(
        for client: ProcessFacts,
        processes: [pid_t: ProcessFacts],
        appBundleByPid: [pid_t: String]
    ) -> HostApp? {
        var current: pid_t? = client.pid
        var seen = Set<pid_t>()
        // The client sits under its shell, a login process and any wrapper
        // script before the terminal app. A multiplexer is not on that chain:
        // tmux and zellij reparent their panes to a detached server, so a card
        // inside one is routed by its own tmux/zellij ids instead.
        for _ in 0..<8 {
            guard let pid = current, pid > 1, !seen.contains(pid), let process = processes[pid] else { return nil }
            seen.insert(pid)
            if let bundleId = appBundleByPid[pid] {
                return HostApp(bundleId: bundleId, appPid: pid)
            }
            if let path = process.executablePath, isRexServerPath(path) {
                // Rex's PTY host is a helper app inside Rex's support folder,
                // not Rex itself, so it is never one of the running apps. Its
                // block comes from the client's own env: that is the pane Rex
                // has to select, not whichever block it is already showing.
                let appPid = appBundleByPid.first { $0.value == RexController.bundleId }?.key
                let blockId = trimmed(client.environment["REX_BLOCK"])
                return HostApp(
                    bundleId: RexController.bundleId,
                    appPid: appPid,
                    rexBlockId: blockId?.hasPrefix("block:") == true ? blockId : nil,
                    rexServer: trimmed(client.environment["REX_SERVER"]),
                    rexBinDir: trimmed(client.environment["REX_BIN_DIR"])
                )
            }
            current = process.parentPid
        }
        return nil
    }

    private static func isRexServerPath(_ path: String) -> Bool {
        path.contains("/com.superlogical.rex/RexServer/")
    }

    private static func isClientProcess(_ process: ProcessFacts) -> Bool {
        guard let path = process.executablePath,
              (path as NSString).lastPathComponent == "herdr" else { return false }
        guard let tty = process.tty, isPseudoTerminal(tty) else { return false }
        // argv[0] is the executable; anything that names a Herdr subcommand or
        // an exit-now flag is not a client that is drawing a window.
        return !process.arguments.dropFirst().contains { oneshotArguments.contains($0.lowercased()) }
    }

    private static func isPseudoTerminal(_ tty: String) -> Bool {
        // `ps -o tty=` answers "??" with no terminal, "ttys003" (which
        // `ProcessRunner.ttyForPid` prefixes) inside one.
        (tty as NSString).lastPathComponent.hasPrefix("ttys")
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// The binary run for `identity`: the one the pane's env named, when that
    /// is a Herdr binary, else Herdr from a well-known location.
    static func executable(
        for identity: HerdrRoutingIdentity,
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> String? {
        if let captured = identity.binaryPath,
           isHerdrBinaryPath(captured),
           isExecutable(captured) {
            return captured
        }
        return [
            "/opt/homebrew/bin/herdr",
            "/usr/local/bin/herdr",
            NSHomeDirectory() + "/.local/bin/herdr",
            "/usr/bin/herdr",
        ].first(where: isExecutable)
    }

    /// The captured path arrives in a hook payload (`_herdr_bin_path`) and is
    /// run on its own, every time Smart Suppress looks at the session — so it
    /// is trusted for where Herdr is installed, never for what it is: only an
    /// absolute path to a file called `herdr` is accepted.
    static func isHerdrBinaryPath(_ path: String) -> Bool {
        path.hasPrefix("/") && (path as NSString).lastPathComponent == "herdr"
    }

    private static func productionRunner(
        path: String,
        args: [String],
        env: [String: String],
        timeout: TimeInterval
    ) -> Data? {
        ProcessRunner.run(path: path, args: args, env: env, timeout: timeout)
    }
}
