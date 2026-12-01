import XCTest
import CodeIslandCore
@testable import CodeIsland

/// A DeepSeek Harness card has no terminal to jump back to: its events come
/// from the dsh-island plugin over a socket, with only the DSH session id and
/// the plugin's working directory. The jump has to raise the Desktop app
/// rather than fall through to terminal matching.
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

    func testDesktopJumpTargetsDeepSeekHarness() {
        XCTAssertEqual(DshController.bundleId, "com.deepseek.dsh")
        XCTAssertEqual(DshController.openURL, "dsh://open")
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
