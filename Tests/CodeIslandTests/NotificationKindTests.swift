import XCTest
@testable import CodeIsland
import CodeIslandCore

/// CodeBuddy's `Notification` event carries a `notification_type` that says what
/// the agent is waiting for. CodeIsland used to ignore it entirely, which cost it
/// both ways: boot-time auth chatter minted a phantom card (#288), and a real
/// "waiting for your permission" left the card spinning on thinking (#290).
/// DSH has no Stop hook, so its idle status arrives as a plain Notification too.
@MainActor
final class NotificationKindTests: XCTestCase {

    func testAuthSuccessNotificationNeverCreatesASession() throws {
        let appState = AppState()
        let event = try makeNotification(
            sessionId: "cb-auth",
            type: "auth_success",
            message: "Login successful"
        )

        appState.handleEvent(event)

        XCTAssertNil(
            appState.sessions["cb-auth"],
            "auth chatter arrives before SessionStart under its own id — it must not mint a card"
        )
    }

    func testAuthSuccessDoesNotDisturbAnAlreadyTrackedSession() throws {
        let appState = AppState()
        var session = SessionSnapshot()
        session.status = .processing
        session.toolDescription = "Editing main.swift"
        appState.sessions["cb-live"] = session

        let event = try makeNotification(sessionId: "cb-live", type: "auth_success", message: "Login successful")
        appState.handleEvent(event)

        XCTAssertEqual(appState.sessions["cb-live"]?.status, .processing)
        XCTAssertEqual(appState.sessions["cb-live"]?.toolDescription, "Editing main.swift")
    }

    func testPermissionPromptNotificationSurfacesTheWaitInsteadOfThinking() throws {
        let appState = AppState()
        var session = SessionSnapshot()
        session.status = .processing
        appState.sessions["cb-perm"] = session

        let event = try makeNotification(
            sessionId: "cb-perm",
            type: "permission_prompt",
            message: "needs your permission to use AskUserQuestion"
        )
        appState.handleEvent(event)

        XCTAssertEqual(
            appState.sessions["cb-perm"]?.status,
            .waitingApproval,
            "the CLI is blocked on the user — the card must not keep spinning"
        )
        XCTAssertEqual(
            appState.sessions["cb-perm"]?.toolDescription,
            "needs your permission to use AskUserQuestion"
        )
    }

    func testIdlePromptNotificationSettlesTheCard() throws {
        let appState = AppState()
        var session = SessionSnapshot()
        session.status = .processing
        appState.sessions["cb-idle"] = session

        let event = try makeNotification(
            sessionId: "cb-idle",
            type: "idle_prompt",
            message: "waiting for your input"
        )
        appState.handleEvent(event)

        XCTAssertEqual(appState.sessions["cb-idle"]?.status, .idle)
    }

    func testUnknownNotificationTypeLeavesStatusAlone() throws {
        let appState = AppState()
        var session = SessionSnapshot()
        session.status = .processing
        appState.sessions["cb-unknown"] = session

        let event = try makeNotification(sessionId: "cb-unknown", type: "some_future_kind", message: "hi")
        appState.handleEvent(event)

        XCTAssertEqual(appState.sessions["cb-unknown"]?.status, .processing)
    }

    func testDshIdleStatusNotificationSettlesTheCard() throws {
        let appState = AppState()
        var session = SessionSnapshot()
        session.status = .processing
        session.currentTool = "Bash"
        session.toolDescription = "Agent status: running"
        appState.sessions["dsh-idle"] = session

        let event = try makeNotification(
            sessionId: "dsh-idle",
            type: nil,
            message: "Agent status: idle",
            source: "dsh"
        )
        appState.handleEvent(event)

        XCTAssertEqual(appState.sessions["dsh-idle"]?.status, .idle)
        XCTAssertNil(appState.sessions["dsh-idle"]?.currentTool)
        XCTAssertNil(appState.sessions["dsh-idle"]?.toolDescription)
    }

    /// dsh-island attaches `agent_id` to every event, equal to `session_id`.
    /// Such a Notification is routed to handleSubagentEvent and never reaches
    /// the idle handling above, so the card keeps spinning after the turn ends.
    func testDshIdleNotificationWithAgentIdSettlesTheCard() throws {
        let appState = AppState()
        var session = SessionSnapshot()
        session.status = .running
        session.currentTool = "Bash"
        session.toolDescription = "Agent status: running"
        appState.sessions["dsh-agent-id"] = session

        let event = try makeNotification(
            sessionId: "dsh-agent-id",
            type: nil,
            message: "Agent status: idle",
            source: "dsh",
            agentId: "dsh-agent-id"
        )
        appState.handleEvent(event)

        XCTAssertEqual(appState.sessions["dsh-agent-id"]?.status, .idle)
        XCTAssertNil(appState.sessions["dsh-agent-id"]?.currentTool)
        XCTAssertNil(appState.sessions["dsh-agent-id"]?.toolDescription)
    }

    /// The locally patched dsh-island forwards idle as Stop (still with the
    /// same agent_id); that Stop must end the turn, not just retire a child.
    func testDshIdleStopWithAgentIdSettlesTheCard() throws {
        let appState = AppState()
        var session = SessionSnapshot()
        session.status = .running
        session.currentTool = "Bash"
        session.toolDescription = "Agent status: running"
        appState.sessions["dsh-stop"] = session

        let payload: [String: Any] = [
            "hook_event_name": "Stop",
            "session_id": "dsh-stop",
            "agent_id": "dsh-stop",
            "_source": "dsh",
            "cwd": "/tmp/project",
            "message": "Agent status: idle",
        ]
        let event = try XCTUnwrap(HookEvent(from: try JSONSerialization.data(withJSONObject: payload)))
        appState.handleEvent(event)

        XCTAssertEqual(appState.sessions["dsh-stop"]?.status, .idle)
        XCTAssertNil(appState.sessions["dsh-stop"]?.currentTool)
        XCTAssertNil(appState.sessions["dsh-stop"]?.toolDescription)
    }

    func testAgentStatusIdleFromAnotherToolLeavesStatusAlone() throws {
        let appState = AppState()
        var session = SessionSnapshot()
        session.status = .processing
        appState.sessions["other-idle"] = session

        let event = try makeNotification(
            sessionId: "other-idle",
            type: nil,
            message: "Agent status: idle",
            source: "codebuddy"
        )
        appState.handleEvent(event)

        XCTAssertEqual(appState.sessions["other-idle"]?.status, .processing)
    }

    // MARK: - Helpers

    private func makeNotification(
        sessionId: String,
        type: String?,
        message: String,
        source: String = "codebuddy",
        agentId: String? = nil
    ) throws -> HookEvent {
        var payload: [String: Any] = [
            "hook_event_name": "Notification",
            "session_id": sessionId,
            "_source": source,
            "cwd": "/tmp/project",
            "message": message,
        ]
        if let agentId { payload["agent_id"] = agentId }
        if let type { payload["notification_type"] = type }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try XCTUnwrap(HookEvent(from: data))
    }
}
