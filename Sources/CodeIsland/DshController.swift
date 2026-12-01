import AppKit
import CodeIslandCore

/// Click-to-jump for DeepSeek Harness Desktop.
///
/// DSH has no shell hooks, and its `dsh://open` URL only brings the primary
/// window forward — there is no per-session deep link — so a click raises the
/// Desktop app and leaves the user on whichever session it last showed.
enum DshController {
    static let bundleId = "com.deepseek.dsh"
    static let openURL = "dsh://open"

    static func shouldRoute(_ session: SessionSnapshot) -> Bool {
        !session.isRemote
            && SessionSnapshot.normalizedSupportedSource(session.source) == "dsh"
    }

    /// Raises the app through its own bundle, including a minimized window or
    /// one on another Space. Handing the URL to that copy lets DSH's
    /// `open-url` handler focus the primary window after the launch.
    static func activate() {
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
}
