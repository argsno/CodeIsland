import XCTest
import CodeIslandCore
@testable import CodeIsland

/// A DeepSeek Harness card has no terminal to jump back to: its events come
/// from the dsh-island plugin over a socket, with only the DSH session id and
/// the plugin's working directory. The jump has to reach the Desktop app and
/// use that id to find the session DSH shows in its sidebar.
final class DshSupportTests: XCTestCase {

    func testOnlyLocalDshSessionsRouteToTheDesktopApp() {
        var session = SessionSnapshot()
        session.source = "dsh"
        XCTAssertTrue(DshController.shouldRoute(session))

        session.source = "DSH"
        XCTAssertTrue(DshController.shouldRoute(session), "source aliases are normalized")

        session.source = "claude"
        XCTAssertFalse(DshController.shouldRoute(session))

        session.source = "dsh"
        session.remoteHostId = "devbox"
        XCTAssertFalse(DshController.shouldRoute(session), "a remote session has no Desktop app here")
    }

    func testTitleIsReadFromThePerSessionProjectionCache() throws {
        let id = "session-20d69fff-23ef-432b-becf-b2e30089d042"
        let cache = """
        {"version":7,"record":{"rows":{"title":{"ver":1,"seq":1020,"val":"错字重练后的状态"}}}}
        """
        let title = DshController.sessionTitle(
            for: id,
            dshHome: "/tmp/dsh-home",
            read: { path in
                XCTAssertEqual(path, "/tmp/dsh-home/storages/session_projcache/sessions/\(id).json")
                return cache.data(using: .utf8)
            }
        )
        XCTAssertEqual(title, "错字重练后的状态")
    }

    func testTitleIsReadFromTheInlineTableCache() throws {
        let id = "session-abc"
        let cache = """
        {"unit":{"name":"session_projcache"},"tables":{"sessions":{"session-abc":\
        {"rows":{"title":{"ver":1,"seq":9,"val":"Median of Two Sorted Arrays"}}}}}}
        """
        var paths: [String] = []
        let title = DshController.sessionTitle(
            for: id,
            dshHome: "/dsh",
            read: { path in
                paths.append(path)
                return path.hasSuffix("/\(id).json") ? nil : cache.data(using: .utf8)
            }
        )
        XCTAssertEqual(title, "Median of Two Sorted Arrays")
        XCTAssertEqual(paths, [
            "/dsh/storages/session_projcache/sessions/\(id).json",
            "/dsh/storages/session_projcache.json",
        ])
    }

    func testAnUnsafeSessionIdIsNeverUsedAsAPath() {
        var paths: [String] = []
        let title = DshController.sessionTitle(
            for: "../../settings",
            dshHome: "/dsh",
            read: { path in
                paths.append(path)
                return nil
            }
        )
        XCTAssertNil(title)
        XCTAssertTrue(paths.isEmpty)
    }

    func testMissingOrBlankTitlesDoNotStartASidebarSearch() {
        let blank = #"{"record":{"rows":{"title":{"val":"  "}}}}"#
        XCTAssertNil(DshController.sessionTitle(
            for: "session-1", dshHome: "/dsh", read: { _ in blank.data(using: .utf8) }
        ))
        XCTAssertNil(DshController.sessionTitle(
            for: "session-1", dshHome: "/dsh", read: { _ in "not json".data(using: .utf8) }
        ))
    }

    func testSelectionScriptEscapesTheTitleAndBoundsItsTreeWalk() {
        let script = DshController.selectionScript(title: #"a "quoted" \name"#)
        XCTAssertTrue(script.contains(#"set dshSessionTitle to "a \"quoted\" \\name""#))
        XCTAssertTrue(script.contains("AXButton"))
        XCTAssertTrue(script.contains("Search sessions"))
        XCTAssertTrue(script.contains("AXRow"))
        XCTAssertTrue(script.contains("click at"))
        XCTAssertTrue(script.contains("if level > 20 then return missing value"))
    }

    func testDshCardIsNotMistakenForATerminalSession() {
        var session = SessionSnapshot()
        session.source = "dsh"
        XCTAssertNil(session.termBundleId)
        XCTAssertNil(session.termApp)
        XCTAssertFalse(session.isIDETerminal)
        XCTAssertFalse(session.isNativeAppMode)
    }
}
