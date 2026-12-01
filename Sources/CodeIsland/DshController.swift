import AppKit
import CodeIslandCore

/// Click-to-jump for DeepSeek Harness Desktop.
///
/// DSH has no shell hooks and no per-session deep link: its `dsh://open` URL
/// only brings the primary window forward. The card carries the DSH session
/// id, though, and DSH writes the title it shows in its sidebar into a
/// projection cache. The jump raises the app and asks the sidebar to reveal
/// that session when the title is available; a missing cache or an older DSH
/// still gets the app-level jump.
enum DshController {
    static let bundleId = "com.deepseek.dsh"
    static let openURL = "dsh://open"

    static func shouldRoute(_ session: SessionSnapshot) -> Bool {
        !session.isRemote
            && SessionSnapshot.normalizedSupportedSource(session.source) == "dsh"
    }

    /// Raises the Desktop app and, when the card's DSH session has a recorded
    /// title, reveals that session in its sidebar. All UI scripting runs off
    /// the caller's queue: Accessibility traversal of a busy chat window can
    /// take seconds.
    static func activate(session: SessionSnapshot, sessionId: String? = nil) {
        raiseApp()
        guard let title = sessionTitle(for: sessionId ?? session.providerSessionId) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            _ = AppleScriptRunner.current.evaluate(selectionScript(title: title), 12)
        }
    }

    /// DeepSeek Harness Desktop's own bundle, including a minimized window or
    /// one on another Space. Its `open-url` handler focuses the primary window
    /// but ignores any path, so the URL is only used to hand the open to the
    /// installed copy rather than naming a session.
    static func raiseApp() {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first
        if running?.isHidden == true { running?.unhide() }
        running?.activate()
        guard let appURL = running?.bundleURL
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            if let link = URL(string: openURL) { NSWorkspace.shared.open(link) }
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        if let link = URL(string: openURL) {
            NSWorkspace.shared.open([link], withApplicationAt: appURL, configuration: configuration)
        } else {
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
        }
    }

    // MARK: - Title lookup

    /// Reads the title DSH displays in its sidebar for a card's session id.
    /// A live session keeps a per-session cache file; sessions kept inline in
    /// the table file are covered by the second read. `DSH_HOME` is honoured
    /// because DSH lets a profile live outside `~/.dsh`.
    static func sessionTitle(
        for sessionId: String?,
        dshHome: String? = nil,
        read: (String) -> Data? = { FileManager.default.contents(atPath: $0) }
    ) -> String? {
        guard let sessionId, isSafeSessionId(sessionId) else { return nil }
        let home = dshHome?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ProcessInfo.processInfo.environment["DSH_HOME"]
            ?? NSHomeDirectory() + "/.dsh"
        let storage = (home as NSString).appendingPathComponent("storages/session_projcache")
        let perSession = (storage as NSString).appendingPathComponent("sessions/\(sessionId).json")
        if let data = read(perSession), let title = title(fromCache: data, sessionId: sessionId) {
            return title
        }
        let table = (home as NSString).appendingPathComponent("storages/session_projcache.json")
        guard let data = read(table) else { return nil }
        return title(fromCache: data, sessionId: sessionId)
    }

    /// Session ids name a file below DSH's home; never let a hook-supplied id
    /// walk out of that directory.
    private static func isSafeSessionId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128
            && id.utf8.allSatisfy { c in
                (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
                    || (c >= 48 && c <= 57) || c == 45 || c == 95
            }
    }

    private static func title(fromCache data: Data, sessionId: String) -> String? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func titleValue(in container: Any?) -> String? {
            guard let rows = (container as? [String: Any])?["rows"] as? [String: Any],
                  let title = rows["title"] as? [String: Any],
                  let value = title["val"] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("\n"), !trimmed.contains("\r") else { return nil }
            return String(trimmed.prefix(200))
        }
        if let tables = json["tables"] as? [String: Any],
           let sessions = tables["sessions"] as? [String: Any],
           let title = titleValue(in: sessions[sessionId]) {
            return title
        }
        return titleValue(in: json["record"])
    }

    // MARK: - Sidebar scripting

    /// Searches DSH's sidebar for the session title and clicks the result.
    /// DSH exposes the result row as a native `AXRow` but no `AXPress`, so the
    /// click is delivered at its reported centre. The recursion is bounded:
    /// a running chat has hundreds of AX nodes and a stale node must not hang
    /// the jump.
    static func selectionScript(title: String) -> String {
        let escaped = escapeAppleScript(String(title.prefix(200)))
        return """
        using terms from application "System Events"
          on dshFindByDescription(parentElement, roleWanted, descriptionWanted, level)
            if level > 20 then return missing value
            repeat with child in (UI elements of parentElement)
              try
                if (role of child) is roleWanted and (description of child) is descriptionWanted then return child
              end try
              set found to my dshFindByDescription(child, roleWanted, descriptionWanted, level + 1)
              if found is not missing value then return found
            end repeat
            return missing value
          end dshFindByDescription
          on dshFindByTitle(parentElement, needle, level)
            if level > 20 then return missing value
            repeat with child in (UI elements of parentElement)
              try
                if (role of child) is "AXRow" and (name of child) contains needle then return child
              end try
              set found to my dshFindByTitle(child, needle, level + 1)
              if found is not missing value then return found
            end repeat
            return missing value
          end dshFindByTitle
        end using terms from

        set dshSessionTitle to "\(escaped)"
        tell application "System Events"
          tell process "DeepSeek Harness"
            set frontmost to true
            set searchButton to my dshFindByDescription(window 1, "AXButton", "Search sessions", 0)
            if searchButton is missing value then
              set searchButton to my dshFindByDescription(window 1, "AXButton", "搜索会话", 0)
            end if
            if searchButton is not missing value then
              click searchButton
              delay 0.25
              keystroke dshSessionTitle
              delay 0.8
              set targetRow to my dshFindByTitle(window 1, dshSessionTitle, 0)
              if targetRow is not missing value then
                set rowPosition to position of targetRow
                set rowSize to size of targetRow
                if (item 2 of rowSize) > 4 then
                  set clickX to (item 1 of rowPosition) + (item 1 of rowSize) / 2
                  set clickY to (item 2 of rowPosition) + (item 2 of rowSize) / 2
                  -- A click can land while the window is still becoming
                  -- frontmost; DSH's own rows also assume a second press.
                  click at {clickX, clickY}
                  delay 0.15
                  click at {clickX, clickY}
                end if
              end if
            end if
          end tell
        end tell
        """
    }

    private static func escapeAppleScript(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
