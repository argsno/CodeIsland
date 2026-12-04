import XCTest
@testable import CodeIslandCore

/// Herdr's desktop app runs its panes in herdr-core: the pane's env carries
/// the core's terminal address and socket, and nothing else that names the
/// window showing it.
final class HerdrAppEnvCaptureTests: XCTestCase {

    func testBridgeForwardsOnlyTheHerdrCoreKeysItReads() {
        for key in ["HC_TERMINAL_ID", "HC_TERMINAL_SOCKET"] {
            XCTAssertTrue(HookIntake.environmentKeys.contains(key), "\(key) must survive the bridge's env filter")
        }
    }

    func testTerminalContextWritesTheHerdrAppRoute() throws {
        let environment = [
            "TERM_PROGRAM": "ghostty",
            "HC_TERMINAL_ID": "t2",
            "HC_TERMINAL_SOCKET": "/Users/me/.local/state/herdr-core/default/default.sock",
        ]
        var intake = try XCTUnwrap(HookIntake(
            stdin: ["hook_event_name": "SessionStart", "session_id": "hc-1"],
            facts: HookIntake.Facts(
                environment: environment.filter { HookIntake.environmentKeys.contains($0.key) }
            )
        ))

        intake.addTerminalContext()

        XCTAssertEqual(intake.payload["_hc_terminal_id"] as? String, "t2")
        XCTAssertEqual(intake.payload["_hc_terminal_socket"] as? String, environment["HC_TERMINAL_SOCKET"])
        XCTAssertEqual(intake.payload["_term_app"] as? String, "ghostty")
    }

    /// A terminal address is unique only per herdr-core, so half of the pair
    /// is never forwarded.
    func testHalfThePairIsNotForwarded() throws {
        var intake = try XCTUnwrap(HookIntake(
            stdin: ["hook_event_name": "Stop", "session_id": "hc-2"],
            facts: HookIntake.Facts(environment: ["HC_TERMINAL_ID": "t2"])
        ))

        intake.addTerminalContext()

        XCTAssertNil(intake.payload["_hc_terminal_id"])
        XCTAssertNil(intake.payload["_hc_terminal_socket"])
    }

    func testTheBridgeRouteReadsAsTheHerdrApp() throws {
        var sessions: [String: SessionSnapshot] = [:]
        _ = reduceEvent(sessions: &sessions, event: try makeEvent([
            "hook_event_name": "SessionStart",
            "session_id": "hc-3",
            "_term_app": "ghostty",
            "_hc_terminal_id": "t2",
            "_hc_terminal_socket": "/tmp/herdr-core.sock",
        ]), maxHistory: 20)

        let session = try XCTUnwrap(sessions["hc-3"])
        XCTAssertTrue(session.hasHerdrAppRoute)
        XCTAssertEqual(session.terminalName, "Herdr")
        XCTAssertNil(session.multiplexerLabel, "the app is the terminal, not a multiplexer on one")
    }

    private func makeEvent(_ payload: [String: Any]) throws -> HookEvent {
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try XCTUnwrap(HookEvent(from: data))
    }
}
