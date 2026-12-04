import XCTest
import CodeIslandCore
@testable import CodeIsland

final class HerdrControllerTests: XCTestCase {
    func testIdentityRequiresPaneAndAbsoluteSocket() {
        var session = SessionSnapshot()
        session.herdrPaneId = " w1:p2 "
        session.herdrSocketPath = " /tmp/herdr.sock "
        session.herdrBinaryPath = " /tmp/herdr "

        XCTAssertEqual(
            HerdrController.identity(from: session),
            HerdrRoutingIdentity(
                paneId: "w1:p2",
                socketPath: "/tmp/herdr.sock",
                binaryPath: "/tmp/herdr"
            )
        )

        session.herdrSocketPath = "relative.sock"
        XCTAssertNil(HerdrController.identity(from: session))
    }

    func testFocusUsesCapturedSocketAndTimeout() throws {
        let binary = try temporaryExecutable()
        var invocation: Invocation?
        let identity = HerdrRoutingIdentity(
            paneId: "w2:p1",
            socketPath: "/tmp/named/herdr.sock",
            binaryPath: binary.path
        )

        let focused = HerdrController.focus(identity) { path, args, env, timeout in
            invocation = Invocation(path: path, args: args, env: env, timeout: timeout)
            return Data()
        }

        XCTAssertTrue(focused)
        XCTAssertEqual(invocation?.path, binary.path)
        XCTAssertEqual(invocation?.args, ["agent", "focus", "w2:p1"])
        XCTAssertEqual(invocation?.env["HERDR_SOCKET_PATH"], "/tmp/named/herdr.sock")
        XCTAssertEqual(invocation?.timeout, 2)
    }

    func testIsFocusedParsesAgentResponse() throws {
        let binary = try temporaryExecutable()
        let identity = HerdrRoutingIdentity(
            paneId: "w1:p1",
            socketPath: "/tmp/herdr.sock",
            binaryPath: binary.path
        )
        var invocation: Invocation?

        let focused = HerdrController.isFocused(identity) { path, args, env, timeout in
            invocation = Invocation(path: path, args: args, env: env, timeout: timeout)
            return Data(#"{"result":{"agent":{"focused":true}}}"#.utf8)
        }

        XCTAssertTrue(focused)
        XCTAssertEqual(invocation?.args, ["agent", "get", "w1:p1"])
        XCTAssertEqual(invocation?.timeout, 1)
    }

    func testIsFocusedRejectsMalformedOrUnfocusedResponse() throws {
        let binary = try temporaryExecutable()
        let identity = HerdrRoutingIdentity(
            paneId: "w1:p1",
            socketPath: "/tmp/herdr.sock",
            binaryPath: binary.path
        )

        XCTAssertFalse(HerdrController.isFocused(identity) { _, _, _, _ in
            Data(#"{"result":{"agent":{"focused":false}}}"#.utf8)
        })
        XCTAssertFalse(HerdrController.isFocused(identity) { _, _, _, _ in Data("nope".utf8) })
        XCTAssertFalse(HerdrController.focus(identity) { _, _, _, _ in nil })
    }

    func testRoutingPreservesRemoteAndNestedMultiplexerPrecedence() {
        var session = SessionSnapshot()
        session.herdrPaneId = "w1:p1"
        session.herdrSocketPath = "/tmp/herdr.sock"
        XCTAssertTrue(HerdrController.shouldRoute(session))

        session.tmuxPane = "%1"
        XCTAssertFalse(HerdrController.shouldRoute(session))
        session.tmuxPane = nil
        session.zellijPaneId = "3"
        XCTAssertFalse(HerdrController.shouldRoute(session))
        session.zellijPaneId = nil
        session.remoteHostId = "remote"
        XCTAssertFalse(HerdrController.shouldRoute(session))
    }

    private struct Invocation {
        let path: String
        let args: [String]
        let env: [String: String]
        let timeout: TimeInterval
    }

    /// An empty executable called `name` in a directory of its own.
    private func temporaryExecutable(named name: String = "herdr") throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try Data().write(to: url)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.path
        )
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return url
    }

    private func makeEvent(_ payload: [String: Any]) throws -> HookEvent {
        try XCTUnwrap(HookEvent(from: JSONSerialization.data(withJSONObject: payload)))
    }

    // MARK: - What may be run

    /// The pane's env names the binary, and the payload carries it: a path to
    /// any other executable (a shell, `rm`, a script) used to be run with
    /// `agent get <pane>` by every Smart Suppress check, no click needed.
    func testCapturedBinaryThatIsNotHerdrIsNeverRun() throws {
        let impostor = try temporaryExecutable(named: "not-herdr")
        let identity = HerdrRoutingIdentity(
            paneId: "w1:p1",
            socketPath: "/tmp/herdr.sock",
            binaryPath: impostor.path
        )
        var ran: [String] = []

        _ = HerdrController.isFocused(identity) { path, _, _, _ in
            ran.append(path)
            return Data(#"{"result":{"agent":{"focused":true}}}"#.utf8)
        }
        _ = HerdrController.focus(identity) { path, _, _, _ in
            ran.append(path)
            return Data()
        }

        XCTAssertFalse(ran.contains(impostor.path), "ran \(ran)")
        XCTAssertTrue(ran.allSatisfy { ($0 as NSString).lastPathComponent == "herdr" }, "ran \(ran)")
    }

    func testOnlyAnAbsolutePathToAFileCalledHerdrIsAccepted() {
        XCTAssertTrue(HerdrController.isHerdrBinaryPath("/opt/homebrew/bin/herdr"))
        XCTAssertTrue(HerdrController.isHerdrBinaryPath("/Users/me/.cargo/bin/herdr"))

        XCTAssertFalse(HerdrController.isHerdrBinaryPath("/bin/sh"))
        XCTAssertFalse(HerdrController.isHerdrBinaryPath("/usr/bin/osascript"))
        XCTAssertFalse(HerdrController.isHerdrBinaryPath("herdr"), "relative")
        XCTAssertFalse(HerdrController.isHerdrBinaryPath("/tmp/herdr-helper"))
        XCTAssertFalse(HerdrController.isHerdrBinaryPath("/tmp/herdr/.."))
        XCTAssertFalse(HerdrController.isHerdrBinaryPath("/tmp/herdr.sh"))
    }

    func testRejectedCapturedBinaryFallsBackToAWellKnownHerdr() {
        let identity = HerdrRoutingIdentity(paneId: "w1:p1", socketPath: "/tmp/herdr.sock", binaryPath: "/bin/sh")
        let installed = "/usr/local/bin/herdr"

        XCTAssertEqual(HerdrController.executable(for: identity) { $0 == "/bin/sh" || $0 == installed }, installed)
        XCTAssertNil(HerdrController.executable(for: identity) { $0 == "/bin/sh" })
    }

    func testPaneIdShapedLikeAnOptionIsNotRouted() {
        var session = SessionSnapshot()
        session.herdrPaneId = "--help"
        session.herdrSocketPath = "/tmp/herdr.sock"

        XCTAssertNil(HerdrController.identity(from: session))
        XCTAssertFalse(HerdrController.shouldRoute(session))
    }

    // MARK: - Remote sessions

    func testRemoteSessionHasNoHerdrIdentity() {
        var session = SessionSnapshot()
        session.herdrPaneId = "w1:p1"
        session.herdrSocketPath = "/tmp/herdr.sock"
        session.herdrBinaryPath = "/opt/homebrew/bin/herdr"
        session.remoteHostId = "devbox"

        XCTAssertNil(HerdrController.identity(from: session), "its pane is on its own host")
    }

    /// A remote host's hook never records a Herdr route — including the
    /// first hook of a card that a subagent's hook created, which only fills
    /// gaps and so used to leave the card looking local.
    func testRemoteHookNeverRecordsAHerdrRoute() throws {
        let herdr: [String: Any] = [
            "_remote_host_id": "devbox",
            "_herdr_pane_id": "w1:p1",
            "_herdr_socket_path": "/tmp/herdr.sock",
            "_herdr_bin_path": "/tmp/payload/herdr",
        ]
        let hooks: [(String, [String: Any])] = [
            ("SessionStart", [:]),
            ("PreToolUse", ["tool_name": "Bash"]),
            ("PreToolUse", ["tool_name": "Bash", "agent_id": "sub-1", "agent_type": "general-purpose"]),
        ]
        for (name, extra) in hooks {
            var payload: [String: Any] = ["hook_event_name": name, "session_id": "s1", "cwd": "/home/me/project"]
            payload.merge(herdr) { _, new in new }
            payload.merge(extra) { _, new in new }
            let event = try makeEvent(payload)
            var sessions: [String: SessionSnapshot] = [:]
            _ = reduceEvent(sessions: &sessions, event: event, maxHistory: 10)

            let card = try XCTUnwrap(sessions[event.sessionId ?? ""], name)
            XCTAssertNil(card.herdrPaneId, "\(name) \(extra)")
            XCTAssertNil(card.herdrBinaryPath, "\(name) \(extra)")
            XCTAssertFalse(HerdrController.shouldRoute(card), "\(name) \(extra)")
        }
    }

    // MARK: - Which window shows the pane

    private let terminals: [(name: String, bundleId: String)] = [
        ("Ghostty", "com.mitchellh.ghostty"),
        ("iTerm2", "com.googlecode.iterm2"),
        ("Rex", "com.superlogical.rex"),
    ]

    /// A Herdr pane's card: Herdr names itself as the terminal and carries no
    /// bundle id of its own (the pane env has none to carry).
    private func herdrSession() -> SessionSnapshot {
        var session = SessionSnapshot()
        session.herdrPaneId = "w1:p1"
        session.herdrSocketPath = "/tmp/herdr.sock"
        session.termApp = "herdr"
        return session
    }

    private func client(
        _ pid: pid_t,
        under parent: pid_t,
        tty: String? = "/dev/ttys008",
        args: [String] = ["/opt/homebrew/bin/herdr"],
        environment: [String: String] = [:]
    ) -> HerdrController.ProcessFacts {
        HerdrController.ProcessFacts(
            pid: pid,
            parentPid: parent,
            executablePath: "/opt/homebrew/bin/herdr",
            arguments: args,
            tty: tty,
            environment: environment
        )
    }

    private func process(_ pid: pid_t, parent: pid_t?, path: String?) -> HerdrController.ProcessFacts {
        HerdrController.ProcessFacts(pid: pid, parentPid: parent, executablePath: path)
    }

    /// herdr `client` under a shell under a login process under the terminal
    /// app, the shape every terminal on this Mac gives its panes.
    private func terminalChain(
        clientPid: pid_t,
        appPid: pid_t,
        appPath: String,
        tty: String? = "/dev/ttys008"
    ) -> [HerdrController.ProcessFacts] {
        [
            client(clientPid, under: clientPid + 1, tty: tty),
            process(clientPid + 1, parent: clientPid + 2, path: "/bin/zsh"),
            process(clientPid + 2, parent: appPid, path: "/usr/bin/login"),
            process(appPid, parent: 1, path: appPath),
        ]
    }

    func testHostTargetFollowsTheClientToItsTerminal() {
        let facts = HerdrController.HostFacts(
            processes: terminalChain(clientPid: 500, appPid: 600, appPath: "/Applications/Ghostty.app/Contents/MacOS/ghostty"),
            appBundleByPid: [600: "com.mitchellh.ghostty"]
        )

        XCTAssertEqual(
            HerdrController.hostTarget(for: herdrSession(), facts: facts, terminals: terminals),
            HerdrController.HostTarget(bundleId: "com.mitchellh.ghostty", clientTty: "/dev/ttys008")
        )
    }

    /// Rex's PTY host is a helper app inside its support folder, never one of
    /// the running apps, so the walk has to recognise it by its path.
    func testHostTargetRecognisesRexsPtyHost() {
        let rexServer = NSHomeDirectory()
            + "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
        let facts = HerdrController.HostFacts(
            processes: terminalChain(clientPid: 500, appPid: 900, appPath: rexServer),
            appBundleByPid: [900: "com.superlogical.rex"]
        )

        XCTAssertEqual(
            HerdrController.hostTarget(for: herdrSession(), facts: facts, terminals: terminals),
            HerdrController.HostTarget(bundleId: "com.superlogical.rex", clientTty: "/dev/ttys008")
        )
    }

    /// A client started from Rex carries the block it runs in, and raising Rex
    /// on its own leaves whichever block the app already shows — which is how
    /// a Herdr pane in another Rex window stayed out of sight.
    func testHostTargetNamesTheRexBlockTheClientRunsIn() {
        let rexServer = NSHomeDirectory()
            + "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
        let processes: [HerdrController.ProcessFacts] = [
            client(500, under: 501, environment: [
                "REX_BLOCK": "block:01a239df-14fb-7c8a-834e-566e6ce8cc06",
                "REX_SERVER": "unix:///Users/me/Library/Application%20Support/rex/server.sock",
                "REX_BIN_DIR": "/Users/me/Library/Application Support/com.superlogical.rex/RexServer/Versions/2251",
            ]),
            process(501, parent: 502, path: "/bin/zsh"),
            process(502, parent: 1, path: rexServer),
        ]
        let facts = HerdrController.HostFacts(processes: processes, appBundleByPid: [900: "com.superlogical.rex"])

        let target = HerdrController.hostTarget(for: herdrSession(), facts: facts, terminals: terminals)
        XCTAssertEqual(target?.bundleId, "com.superlogical.rex")
        XCTAssertEqual(target?.rexBlockId, "block:01a239df-14fb-7c8a-834e-566e6ce8cc06")
        XCTAssertEqual(target?.rexServer, "unix:///Users/me/Library/Application%20Support/rex/server.sock")
        XCTAssertEqual(target?.rexBinDir, "/Users/me/Library/Application Support/com.superlogical.rex/RexServer/Versions/2251")
    }

    func testOnlyABlockIdIsTakenAsTheRexBlock() {
        let rexServer = NSHomeDirectory()
            + "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
        let processes: [HerdrController.ProcessFacts] = [
            client(500, under: 501, environment: ["REX_BLOCK": "not-a-block"]),
            process(501, parent: 1, path: rexServer),
        ]
        let facts = HerdrController.HostFacts(processes: processes, appBundleByPid: [900: "com.superlogical.rex"])

        let target = HerdrController.hostTarget(for: herdrSession(), facts: facts, terminals: terminals)
        XCTAssertEqual(target?.bundleId, "com.superlogical.rex")
        XCTAssertNil(target?.rexBlockId)
    }

    /// A client started through a wrapper (a script's `sh`) sits under more
    /// than just its shell; the walk goes on to the terminal either way.
    func testHostTargetWalksPastAWrapperProcess() {
        let processes: [HerdrController.ProcessFacts] = [
            client(500, under: 501),
            process(501, parent: 502, path: "/bin/sh"),
            process(502, parent: 503, path: "/bin/zsh"),
            process(503, parent: 504, path: "/usr/bin/login"),
            process(504, parent: 600, path: "/bin/zsh"),
            process(600, parent: 1, path: "/Applications/Ghostty.app/Contents/MacOS/ghostty"),
        ]
        let facts = HerdrController.HostFacts(
            processes: processes,
            appBundleByPid: [600: "com.mitchellh.ghostty"]
        )

        XCTAssertEqual(
            HerdrController.hostTarget(for: herdrSession(), facts: facts, terminals: terminals)?.bundleId,
            "com.mitchellh.ghostty"
        )
    }

    /// Two clients attached to the same Herdr server, in two terminals: the
    /// window to raise is the one the user is in.
    func testHostTargetPrefersTheFrontmostClient() {
        let facts = HerdrController.HostFacts(
            processes: terminalChain(clientPid: 500, appPid: 600, appPath: "/Applications/Ghostty.app/Contents/MacOS/ghostty", tty: "/dev/ttys008")
                + terminalChain(clientPid: 700, appPid: 800, appPath: "/Applications/iTerm.app/Contents/MacOS/iTerm2", tty: "/dev/ttys009"),
            appBundleByPid: [600: "com.mitchellh.ghostty", 800: "com.googlecode.iterm2"],
            frontmostBundleId: "com.googlecode.iterm2"
        )

        let target = HerdrController.hostTarget(for: herdrSession(), facts: facts, terminals: terminals)
        XCTAssertEqual(target?.bundleId, "com.googlecode.iterm2")
        XCTAssertEqual(target?.clientTty, "/dev/ttys009")
    }

    /// The island is what the click lands on, so the frontmost app can be the
    /// island itself: fall back to the topmost window among the clients.
    func testHostTargetFallsBackToTheTopmostWindow() {
        let facts = HerdrController.HostFacts(
            processes: terminalChain(clientPid: 500, appPid: 600, appPath: "/Applications/Ghostty.app/Contents/MacOS/ghostty", tty: "/dev/ttys008")
                + terminalChain(clientPid: 700, appPid: 800, appPath: "/Applications/iTerm.app/Contents/MacOS/iTerm2", tty: "/dev/ttys009"),
            appBundleByPid: [600: "com.mitchellh.ghostty", 800: "com.googlecode.iterm2"],
            windowOwnerPidsFrontToBack: [4211, 800, 600]
        )

        XCTAssertEqual(
            HerdrController.hostTarget(for: herdrSession(), facts: facts, terminals: terminals)?.bundleId,
            "com.googlecode.iterm2"
        )
    }

    /// Two windows of one terminal: raising the app covers both, so the answer
    /// is exact even with nothing to order the windows.
    func testHostTargetIsExactWithSeveralClientsInOneApp() {
        let facts = HerdrController.HostFacts(
            processes: terminalChain(clientPid: 500, appPid: 600, appPath: "/Applications/Ghostty.app/Contents/MacOS/ghostty", tty: "/dev/ttys008")
                + terminalChain(clientPid: 700, appPid: 600, appPath: "/Applications/Ghostty.app/Contents/MacOS/ghostty", tty: "/dev/ttys009"),
            appBundleByPid: [600: "com.mitchellh.ghostty"]
        )

        XCTAssertEqual(
            HerdrController.hostTarget(for: herdrSession(), facts: facts, terminals: terminals),
            HerdrController.HostTarget(bundleId: "com.mitchellh.ghostty", clientTty: nil)
        )
    }

    /// Two different terminals and nothing that says which one is in front:
    /// raising either could be the wrong window, so nothing is raised.
    func testHostTargetRefusesToGuessBetweenTwoTerminals() {
        let facts = HerdrController.HostFacts(
            processes: terminalChain(clientPid: 500, appPid: 600, appPath: "/Applications/Ghostty.app/Contents/MacOS/ghostty", tty: "/dev/ttys008")
                + terminalChain(clientPid: 700, appPid: 800, appPath: "/Applications/iTerm.app/Contents/MacOS/iTerm2", tty: "/dev/ttys009"),
            appBundleByPid: [600: "com.mitchellh.ghostty", 800: "com.googlecode.iterm2"]
        )

        XCTAssertNil(HerdrController.hostTarget(for: herdrSession(), facts: facts, terminals: terminals))
    }

    func testHostTargetWithoutAClientUsesWhatTheCardRecorded() {
        var session = herdrSession()
        XCTAssertNil(HerdrController.hostTarget(for: session, facts: HerdrController.HostFacts(), terminals: terminals))

        session.termBundleId = "com.apple.Terminal"
        XCTAssertEqual(
            HerdrController.hostTarget(for: session, facts: HerdrController.HostFacts(), terminals: terminals),
            HerdrController.HostTarget(bundleId: "com.apple.Terminal", clientTty: nil)
        )

        session.termBundleId = nil
        session.termApp = "iTerm2"
        XCTAssertEqual(
            HerdrController.hostTarget(for: session, facts: HerdrController.HostFacts(), terminals: terminals)?.bundleId,
            "com.googlecode.iterm2"
        )
    }

    func testHostTargetIgnoresServersAndOneShotCalls() {
        let processes: [HerdrController.ProcessFacts] = [
            client(500, under: 501, tty: "/dev/ttys010", args: ["/opt/homebrew/bin/herdr", "server"]),
            client(600, under: 601, tty: "/dev/ttys011", args: ["/opt/homebrew/bin/herdr", "agent", "focus", "w1:p1"]),
            client(700, under: 701, tty: "??", args: ["/opt/homebrew/bin/herdr"]),
            process(501, parent: 900, path: "/bin/zsh"),
            process(900, parent: 1, path: "/Applications/Ghostty.app/Contents/MacOS/ghostty"),
        ]
        let facts = HerdrController.HostFacts(processes: processes, appBundleByPid: [900: "com.mitchellh.ghostty"])

        XCTAssertNil(HerdrController.hostTarget(for: herdrSession(), facts: facts, terminals: terminals))
    }

    /// A client whose parent chain names no app leaves nothing to raise, and
    /// what the card recorded is the stale bundle of wherever the server was
    /// started — not a window the pane is in.
    func testHostTargetDoesNotFallBackToStaleEnvWhenAClientExists() {
        var session = herdrSession()
        session.termBundleId = "com.apple.Terminal"
        let processes: [HerdrController.ProcessFacts] = [
            client(500, under: 501),
            process(501, parent: 1, path: "/bin/sh"),
        ]
        let facts = HerdrController.HostFacts(processes: processes)

        XCTAssertNil(HerdrController.hostTarget(for: session, facts: facts, terminals: terminals))
    }

    /// A Herdr CLI pane inside a Herdr app pane reports libghostty's
    /// `TERM_PROGRAM=ghostty`; with no client attached that must not be read
    /// as a Ghostty window — the app showing the pane is what to raise.
    func testHostTargetDoesNotReadLibghosttyAsTheGhosttyApp() {
        var session = herdrSession()
        session.termApp = "ghostty"
        session.hcTerminalId = "t2"
        session.hcTerminalSocket = "/tmp/herdr-core.sock"

        XCTAssertNil(HerdrController.hostTarget(for: session, facts: HerdrController.HostFacts(), terminals: terminals))
    }

    func testHerdrTerminalIsThePanesOwnName() {
        var session = SessionSnapshot()
        XCTAssertFalse(HerdrController.isHerdrTerminal(session))

        for name in ["herdr", "Herdr", "HERDR.app"] {
            session.termApp = name
            XCTAssertTrue(HerdrController.isHerdrTerminal(session), name)
        }

        session.termApp = "Ghostty"
        XCTAssertFalse(HerdrController.isHerdrTerminal(session))
    }

    /// A card whose route was lost (an older hook, a plugin that does not
    /// forward it) still belongs to Herdr — unless a multiplexer inside it
    /// claims the click first.
    func testLostRouteStillBelongsToHerdr() {
        var session = SessionSnapshot()
        session.termApp = "herdr"
        XCTAssertTrue(HerdrController.isHerdrHosted(session))

        session.tmuxPane = "%1"
        XCTAssertFalse(HerdrController.isHerdrHosted(session), "tmux owns the click")
        session.tmuxPane = nil
        session.zellijPaneId = "3"
        XCTAssertFalse(HerdrController.isHerdrHosted(session), "zellij owns the click")
        session.zellijPaneId = nil
        session.hostHarness = HostHarness(kind: .t3Code, surface: .browser, serverPid: 42, browserOrigin: "https://t3.example")
        XCTAssertFalse(HerdrController.isHerdrHosted(session), "the harness owns the click")

        var routed = SessionSnapshot()
        routed.herdrPaneId = "w1:p1"
        routed.herdrSocketPath = "/tmp/herdr.sock"
        routed.tmuxPane = "%1"
        XCTAssertFalse(HerdrController.isHerdrHosted(routed), "a route does not outrank tmux")
    }
}
