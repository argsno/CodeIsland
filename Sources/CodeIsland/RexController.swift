import Foundation
import Darwin
import CodeIslandCore

/// The Rex pane a session runs in, plus how to reach its server from this Mac.
struct RexRoutingIdentity: Equatable {
    let blockId: String
    let serverAddress: String?
    let binDir: String?
}

/// Drives the Rex CLI to focus the pane behind a session card and to check
/// whether that pane is the one in front. Rex is a server-backed multiplexer:
/// `REX_BLOCK` names the pane, `REX_SERVER` names the server (which may be on
/// another machine), and the CLI lives inside the app's support folder rather
/// than on the PATH a GUI app inherits.
enum RexController {
    typealias Runner = (
        _ path: String,
        _ args: [String],
        _ env: [String: String],
        _ timeout: TimeInterval
    ) -> Data?

    static let bundleId = "com.superlogical.rex"

    /// A remote pane belongs to the Rex server on that host; no CLI here can
    /// focus it, so the route is dropped rather than aimed at the local server.
    /// Cards made before the hook forwarded REX_* (or by a plugin that still
    /// has the old env list) are filled from the CLI's own environment, the
    /// same way a kitty socket is recovered from a running CLI.
    static func identity(
        from session: SessionSnapshot,
        isLive: (ProcessIdentity) -> Bool = isMatchingProcess,
        environment: (pid_t, Set<String>) -> [String: String]? = { ProcessTable.environment(for: $0, keys: $1) }
    ) -> RexRoutingIdentity? {
        guard !session.isRemote else { return nil }
        var block = trimmed(session.rexBlockId)
        var server = trimmed(session.rexServer)
        var binDir = trimmed(session.rexBinDir)
        if block == nil || server == nil || binDir == nil,
           let pid = session.cliPid, pid > 1,
           isLive(ProcessIdentity(pid: pid, startTime: session.cliStartTime)),
           let fromCLI = environment(pid, ["REX_BLOCK", "REX_SERVER", "REX_BIN_DIR"]) {
            block = block ?? trimmed(fromCLI["REX_BLOCK"])
            server = server ?? trimmed(fromCLI["REX_SERVER"])
            binDir = binDir ?? trimmed(fromCLI["REX_BIN_DIR"])
        }
        guard let block, block.hasPrefix("block:") else { return nil }
        return RexRoutingIdentity(blockId: block, serverAddress: server, binDir: binDir)
    }

    /// Whether a click belongs to Rex at all.
    ///
    /// The captured `REX_*` are not proof: an app started from a Rex pane (Ghostty
    /// opened with `open`, an IDE launched by a hook) passes them on to every
    /// process it starts, so the card carries a block id naming a pane the agent
    /// is not in — often one closed hours earlier. A real Rex pane is the only
    /// one with the attribution Rex gives its PTYs (`TERM_PROGRAM=rex`, and no
    /// `__CFBundleIdentifier`); a card with none at all is one recorded before
    /// the hooks forwarded `REX_*`, where the environment is all there is.
    static func shouldRoute(_ session: SessionSnapshot) -> Bool {
        guard !session.isRemote else { return false }
        if session.termBundleId == bundleId { return true }
        if trimmed(session.termApp)?.caseInsensitiveCompare("rex") == .orderedSame { return true }
        // A terminal or app the hook named wins over a block the process merely
        // inherited, or the Ghostty card would jump to the Rex pane it was
        // launched from instead of to Ghostty.
        guard session.termBundleId?.isEmpty != false, trimmed(session.termApp) == nil else { return false }
        return identity(from: session) != nil
    }

    static func focus(
        _ identity: RexRoutingIdentity,
        runner: Runner = productionRunner,
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> Bool {
        guard let executable = executable(for: identity, isExecutable: isExecutable) else { return false }
        func run(_ command: [String], timeout: TimeInterval) -> Data? {
            runner(executable, arguments(for: identity, command: command), [:], timeout)
        }

        // The CLI defaults to the session holding its own REX_BLOCK, so a card
        // in another session needs the full block id as `-s` scope to resolve.
        let inspectBlock = ["-s", identity.blockId, "block", "inspect", identity.blockId, "--json"]
        guard let data = run(inspectBlock, timeout: 2),
              let inspected = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sessionId = inspected["session_id"] as? String, !sessionId.isEmpty else {
            return run(["focus", "-s", identity.blockId, identity.blockId], timeout: 5) != nil
                || run(["focus", identity.blockId], timeout: 5) != nil
        }
        let windowId = (inspected["block"] as? [String: Any])?["window_id"] as? String

        // Most server commands only change shared state; the app keeps showing
        // whichever session it last selected. Select the one holding this block
        // through the app client before focusing its window and pane.
        // `session.select` without `window_id` shows whichever tab that
        // session had open, which is the "only opens the current window" case.
        if let client = appClient(from: run(["client", "ls", "--json"], timeout: 2)) {
            var select = ["-C", client, "do", "session.select", "session_id=\(sessionId)"]
            if let windowId, !windowId.isEmpty { select.append("window_id=\(windowId)") }
            _ = run(select, timeout: 2)
        }
        return run(["focus", "-s", sessionId, identity.blockId], timeout: 5) != nil
    }

    /// The Rex.app client attached to this server. CLI connections and remote
    /// apps share the client list; only the local app can display a session.
    private static func appClient(from data: Data?) -> String? {
        guard let data,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let clients = json["clients"] as? [[String: Any]] else { return nil }
        return clients.first { client in
            guard client["connection_state"] as? String == "connected",
                  let info = client["info"] as? [String: Any],
                  info["kind"] as? String == "app",
                  let name = info["name"] as? String else { return false }
            return name.caseInsensitiveCompare("Rex") == .orderedSame
        }?["client_id"] as? String
    }

    static func isFocused(
        _ identity: RexRoutingIdentity,
        runner: Runner = productionRunner,
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> Bool {
        guard let executable = executable(for: identity, isExecutable: isExecutable),
              let data = runner(
                executable,
                arguments(for: identity, command: [
                    "-s", identity.blockId, "block", "inspect", identity.blockId, "--json",
                ]),
                [:],
                2
              ),
              let inspected = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sessionId = inspected["session_id"] as? String, !sessionId.isEmpty,
              let sessionData = runner(
                executable,
                arguments(for: identity, command: ["session", "inspect", sessionId, "--json"]),
                [:],
                2
              ),
              let session = (try? JSONSerialization.jsonObject(with: sessionData)) as? [String: Any],
              let activeWindowId = session["active_window_id"] as? String,
              let windows = session["windows"] as? [[String: Any]] else { return false }

        return windows.contains { window in
            (window["window_id"] as? String) == activeWindowId
                && (window["focused_block_id"] as? String) == identity.blockId
        }
    }

    /// The CLI the hook ran in is the right version for its server, so prefer
    /// the directory it exported. The app keeps a `Current` symlink as a
    /// fallback for cards restored from a session before that value existed.
    static func executable(
        for identity: RexRoutingIdentity,
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> String? {
        if let binDir = identity.binDir, binDir.hasPrefix("/") {
            let captured = (binDir as NSString).appendingPathComponent("rex")
            if isExecutable(captured) { return captured }
        }
        return [
            NSHomeDirectory() + "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
            "/opt/homebrew/bin/rex",
            "/usr/local/bin/rex",
            "/usr/bin/rex",
        ].first(where: isExecutable)
    }

    private static func arguments(for identity: RexRoutingIdentity, command: [String]) -> [String] {
        var args: [String] = []
        if let server = identity.serverAddress, !server.isEmpty {
            args += ["-S", server]
        }
        return args + command
    }

    /// A hook's saved start time can be a second off the kernel's, so an
    /// exact match would refuse to read the environment of the CLI still
    /// running the card's session.
    private static func isMatchingProcess(_ identity: ProcessIdentity) -> Bool {
        guard identity.pid > 0, kill(identity.pid, 0) == 0 else { return false }
        guard let expected = identity.startTime else { return true }
        guard let actual = ProcessTable.getProcessStartTime(identity.pid) else { return false }
        return abs(actual.timeIntervalSince(expected)) <= 2
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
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
