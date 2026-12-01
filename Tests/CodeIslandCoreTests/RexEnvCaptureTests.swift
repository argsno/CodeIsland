import XCTest
@testable import CodeIslandCore

/// Rex strips __CFBundleIdentifier from its PTY, so the hook has to carry the
/// block id (and the server/CLI that go with it) for a click to reach that pane.
final class RexEnvCaptureTests: XCTestCase {

    func testBridgeForwardsOnlyTheRexKeysItReads() {
        for key in ["REX_BLOCK", "REX_SERVER", "REX_BIN_DIR"] {
            XCTAssertTrue(HookIntake.environmentKeys.contains(key), "\(key) must survive the bridge's env filter")
        }
    }

    func testTerminalContextWritesTheRexRoute() throws {
        let environment = [
            "REX_BLOCK": "block:01a2306c-7743-76ed-87cf-8bdd0c18ef00",
            "REX_SERVER": "unix:///Users/me/Library/Application%20Support/rex/server.sock",
            "REX_BIN_DIR": "/Users/me/Library/Application Support/Rex Server.app/Contents/MacOS",
            "TERM_PROGRAM": "rex",
        ]
        var intake = try XCTUnwrap(HookIntake(
            stdin: ["hook_event_name": "SessionStart", "session_id": "rex-1"],
            facts: HookIntake.Facts(
                environment: environment.filter { HookIntake.environmentKeys.contains($0.key) }
            )
        ))

        intake.addTerminalContext()

        XCTAssertEqual(intake.payload["_rex_block"] as? String, environment["REX_BLOCK"])
        XCTAssertEqual(intake.payload["_rex_server"] as? String, environment["REX_SERVER"])
        XCTAssertEqual(intake.payload["_rex_bin_dir"] as? String, environment["REX_BIN_DIR"])
        XCTAssertEqual(intake.payload["_term_app"] as? String, "rex")
    }

    func testEmptyRexValuesAreNotForwarded() throws {
        var intake = try XCTUnwrap(HookIntake(
            stdin: ["hook_event_name": "Stop", "session_id": "rex-2"],
            facts: HookIntake.Facts(environment: [
                "REX_BLOCK": "",
                "REX_SERVER": "",
                "REX_BIN_DIR": "",
            ])
        ))

        intake.addTerminalContext()

        XCTAssertNil(intake.payload["_rex_block"])
        XCTAssertNil(intake.payload["_rex_server"])
        XCTAssertNil(intake.payload["_rex_bin_dir"])
    }

    func testSessionStartKeepsTheRexRoute() throws {
        var sessions: [String: SessionSnapshot] = [:]
        _ = reduceEvent(sessions: &sessions, event: try makeEvent([
            "hook_event_name": "SessionStart",
            "session_id": "rex-3",
            "_term_app": "rex",
            "_rex_block": "block:aaa",
            "_rex_server": "unix:///tmp/rex.sock",
            "_rex_bin_dir": "/tmp/rex/MacOS",
        ]), maxHistory: 20)

        let session = try XCTUnwrap(sessions["rex-3"])
        XCTAssertEqual(session.rexBlockId, "block:aaa")
        XCTAssertEqual(session.rexServer, "unix:///tmp/rex.sock")
        XCTAssertEqual(session.rexBinDir, "/tmp/rex/MacOS")
        XCTAssertEqual(session.terminalName, "Rex")
    }

    func testLaterEventsStillCaptureTheRexRoute() throws {
        var sessions = ["rex-4": SessionSnapshot()]
        _ = reduceEvent(sessions: &sessions, event: try makeEvent([
            "hook_event_name": "PreToolUse",
            "session_id": "rex-4",
            "_rex_block": "block:bbb",
        ]), maxHistory: 20)

        XCTAssertEqual(sessions["rex-4"]?.rexBlockId, "block:bbb")
    }

    func testDirectPluginEnvShapeIsUnderstood() throws {
        var sessions: [String: SessionSnapshot] = [:]
        _ = reduceEvent(sessions: &sessions, event: try makeEvent([
            "hook_event_name": "PostToolUse",
            "session_id": "rex-5",
            "_env": [
                "REX_BLOCK": "block:ccc",
                "REX_SERVER": "ssh://host",
                "REX_BIN_DIR": "/tmp/rex/MacOS",
            ],
        ]), maxHistory: 20)

        XCTAssertEqual(sessions["rex-5"]?.rexBlockId, "block:ccc")
        XCTAssertEqual(sessions["rex-5"]?.rexServer, "ssh://host")
        XCTAssertEqual(sessions["rex-5"]?.rexBinDir, "/tmp/rex/MacOS")
    }

    func testAChildHookOnlyFillsGapsInTheParentsRoute() throws {
        var parent = SessionSnapshot()
        parent.rexBlockId = "block:parent"
        var sessions = ["parent": parent]
        let event = try makeEvent([
            "hook_event_name": "PreToolUse",
            "session_id": "child",
            "agent_id": "child-1",
            "_rex_block": "block:child",
            "_rex_server": "unix:///tmp/child.sock",
        ])

        fillMissingParentMetadataFromSubagentEvent(into: &sessions, sessionId: "parent", event: event)

        XCTAssertEqual(sessions["parent"]?.rexBlockId, "block:parent")
        XCTAssertEqual(sessions["parent"]?.rexServer, "unix:///tmp/child.sock")
    }

    func testRemoteHookDoesNotRecordALocalRexRoute() throws {
        var sessions: [String: SessionSnapshot] = [:]
        let event = try makeEvent([
            "hook_event_name": "SessionStart",
            "session_id": "rex-remote",
            "_remote_host_id": "devbox",
            "_rex_block": "block:remote",
            "_rex_server": "unix:///home/me/rex.sock",
        ])

        _ = reduceEvent(sessions: &sessions, event: event, maxHistory: 20)

        XCTAssertNil(sessions["rex-remote"]?.rexBlockId)
        XCTAssertNil(sessions["rex-remote"]?.rexServer)
    }

    private func makeEvent(_ payload: [String: Any]) throws -> HookEvent {
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try XCTUnwrap(HookEvent(from: data))
    }
}
