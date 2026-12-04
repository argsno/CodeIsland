import AppKit
import CodeIslandCore

/// Herdr's desktop app (`dev.herdr.app`): the window that shows herdr-core's
/// terminals in spaces and tabs.
///
/// It is a terminal of its own, not a Herdr CLI pane: the shell runs under
/// `herdr-core`, its env carries `HC_TERMINAL_ID`/`HC_TERMINAL_SOCKET`, and it
/// reports libghostty's `TERM_PROGRAM=ghostty` with no bundle id — so nothing
/// in it names the app showing it. The app's own CLI (`herdr-app`, the app
/// binary itself) is the only way to focus one of its panes from outside.
enum HerdrAppController {
    static let bundleId = "dev.herdr.app"

    typealias Runner = (_ path: String, _ args: [String], _ timeout: TimeInterval) -> Data?

    /// Shows the space, tab and pane that hold `terminalId`. The app is raised
    /// by the caller: `pane.focus` changes what the window shows, not which
    /// app is in front.
    static func focus(terminalId: String, runner: Runner = productionRunner) -> Bool {
        guard let terminal = routable(terminalId), let executable = executable() else { return false }
        // A pane id is exact. A terminal address is only unique per herdr-core,
        // and the window shows other machines' spaces too (`myserver/t1`).
        if let listing = runner(executable, ["ls"], 2),
           let pane = paneId(forTerminal: terminal, in: listing) {
            return focused(pane: pane, executable: executable, runner: runner)
        }
        return focused(terminal: terminal, executable: executable, runner: runner)
    }

    /// Whether the window is showing that terminal right now: its space and tab
    /// are the ones on screen. What a click has to land on.
    static func isShowing(terminalId: String, runner: Runner = productionRunner) -> Bool {
        guard let terminal = routable(terminalId), let executable = executable(),
              let listing = runner(executable, ["ls"], 2) else {
            return false
        }
        return isShowing(terminalId: terminal, in: listing)
    }

    // MARK: - The app's answers

    /// `herdr-app ls`, read: the pane showing `terminal` in this Mac's spaces.
    /// A terminal that appears only under a machine's space is not this Mac's.
    static func paneId(forTerminal terminal: String, in listing: Data) -> String? {
        var otherMachine: String?
        for (space, _, entry) in terminals(in: listing) {
            guard entry["terminal"] as? String == terminal,
                  let pane = entry["pane"] as? String, !pane.isEmpty else { continue }
            if isLocal(space) { return pane }
            otherMachine = otherMachine ?? pane
        }
        return otherMachine
    }

    /// `herdr-app ls`, read: whether the terminal sits in the active space's
    /// active tab. Split panes all stay in sight, so which one has the focus
    /// does not matter here.
    static func isShowing(terminalId terminal: String, in listing: Data) -> Bool {
        for (space, tab, entry) in terminals(in: listing) {
            guard entry["terminal"] as? String == terminal else { continue }
            if space["active"] as? Bool == true, tab["active"] as? Bool == true {
                return true
            }
        }
        return false
    }

    // MARK: - Running the app's CLI

    /// The app's own executable: `herdr-app` on PATH is a symlink to it, but a
    /// GUI app need not have installed that, and the bundle is where it lives.
    static func executable(
        appURL: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> String? {
        guard let url = appURL(bundleId) else { return nil }
        let path = (Bundle(url: url)?.executableURL ?? url.appendingPathComponent("Contents/MacOS/Herdr")).path
        return isExecutable(path) ? path : nil
    }

    /// A terminal address goes to the app as an argument; one that starts like
    /// an option would be read as one.
    private static func routable(_ terminalId: String) -> String? {
        let terminal = terminalId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !terminal.isEmpty, !terminal.hasPrefix("-") else { return nil }
        return terminal
    }

    private static func focused(pane: String, executable: String, runner: Runner) -> Bool {
        guard !pane.hasPrefix("-") else { return false }
        return ok(runner(executable, ["do", "pane.focus", "--pane", pane], 2))
    }

    private static func focused(terminal: String, executable: String, runner: Runner) -> Bool {
        ok(runner(executable, ["do", "pane.focus", "--terminal", terminal], 2))
    }

    private static func ok(_ data: Data?) -> Bool {
        guard let data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return json["ok"] as? Bool == true
    }

    private static func isLocal(_ space: [String: Any]) -> Bool {
        (space["machine"] as? String)?.isEmpty != false
    }

    private static func terminals(
        in listing: Data
    ) -> [(space: [String: Any], tab: [String: Any], terminal: [String: Any])] {
        guard let root = try? JSONSerialization.jsonObject(with: listing) as? [String: Any],
              let spaces = root["spaces"] as? [[String: Any]] else {
            return []
        }
        return spaces.flatMap { space in
            (space["tabs"] as? [[String: Any]] ?? []).flatMap { tab in
                (tab["terminals"] as? [[String: Any]] ?? []).map { (space, tab, $0) }
            }
        }
    }

    private static func productionRunner(
        path: String,
        args: [String],
        timeout: TimeInterval
    ) -> Data? {
        ProcessRunner.run(path: path, args: args, timeout: timeout)
    }
}
