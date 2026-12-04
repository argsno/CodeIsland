import Darwin
import Foundation
import XCTest
@testable import CodeIsland

/// The pi and omp extensions as a remote host gets them: the same files this
/// Mac installs, pointed at the socket the island forwards to, and given a
/// blocking client that runs where the bridge binary cannot (another
/// architecture, an older macOS).
@MainActor
final class RemoteAgentExtensionTests: XCTestCase {
    private func host(agentsRunAsOtherUsers: Bool = false) -> RemoteHost {
        RemoteHost(
            id: "host-1",
            name: "devbox",
            host: "example.com",
            agentsRunAsOtherUsers: agentsRunAsOtherUsers
        )
    }

    func testPiExtensionPointsAtTheHostsSocketAndRelay() throws {
        let shipped = try XCTUnwrap(RemoteInstaller.remoteAgentExtensionSource(resource: "codeisland-pi"))
        let installed = try XCTUnwrap(RemoteInstaller.remoteAgentExtensionForInstall(
            source: shipped,
            host: host(),
            remoteSocketPath: "/tmp/codeisland-501/island.sock"
        ))

        XCTAssertTrue(installed.contains(#"const BAKED_SOCKET_PATH = "/tmp/codeisland-501/island.sock";"#))
        XCTAssertTrue(installed.contains(#"const BAKED_RELAY_SOCKET = "/tmp/codeisland-501/island.sock";"#))
        XCTAssertFalse(installed.contains(#"const BAKED_SOCKET_PATH = "";"#))
        XCTAssertFalse(installed.contains(#"const BAKED_RELAY_SOCKET = "";"#))
        // This Mac's user owns the socket on a host whose agents run as its
        // user: nothing to override.
        XCTAssertTrue(installed.contains("const BAKED_SOCKET_OWNER_UID: number | undefined = undefined;"))
    }

    func testOmpExtensionGetsTheSamePatches() throws {
        let shipped = try XCTUnwrap(RemoteInstaller.remoteAgentExtensionSource(resource: "codeisland-omp"))
        let installed = try XCTUnwrap(RemoteInstaller.remoteAgentExtensionForInstall(
            source: shipped,
            host: host(),
            remoteSocketPath: "/tmp/codeisland-501/island.sock"
        ))

        XCTAssertTrue(installed.contains(#"const BAKED_SOCKET_PATH = "/tmp/codeisland-501/island.sock";"#))
        XCTAssertTrue(installed.contains(#"const BAKED_RELAY_SOCKET = "/tmp/codeisland-501/island.sock";"#))
        XCTAssertTrue(installed.contains("// version: v15"))
    }

    func testAHostWhoseAgentsRunAsOtherUsersGetsTheSocketsOwner() throws {
        let shipped = try XCTUnwrap(RemoteInstaller.remoteAgentExtensionSource(resource: "codeisland-pi"))
        let installed = try XCTUnwrap(RemoteInstaller.remoteAgentExtensionForInstall(
            source: shipped,
            host: host(agentsRunAsOtherUsers: true),
            remoteSocketPath: "/tmp/codeisland-501/island.sock"
        ))

        XCTAssertTrue(installed.contains("const BAKED_SOCKET_OWNER_UID: number | undefined = 501;"))
        // The relay must look for that same user's socket, not its own.
        XCTAssertTrue(installed.contains("BAKED_SOCKET_OWNER_UID !== undefined"))
    }

    func testASourceWithoutThePatchPointsIsRefusedRatherThanHalfPatched() {
        let host = host()
        XCTAssertNil(RemoteInstaller.remoteAgentExtensionForInstall(
            source: "// CodeIsland pi extension\n// version: v1\n",
            host: host,
            remoteSocketPath: "/tmp/codeisland-501/island.sock"
        ))
    }

    /// The relay the extensions run: the host's own hook script, given the
    /// socket and its owner on the command line, so an environment that
    /// carries nothing of a hook command's still answers blocking requests.
    func testTheRelaySendsTheRequestAndPrintsTheIslandsAnswer() throws {
        let hookPath = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/CodeIsland/Resources/codeisland-remote-hook.py")
            .path
        let socketPath = "/tmp/ci-relay-\(UUID().uuidString.prefix(8)).sock"
        let appState = AppState()
        let server = HookServer(appState: appState, socketPath: socketPath)
        XCTAssertTrue(server.start(), "no socket at \(socketPath)")
        defer { server.stop() }

        let input = try JSONSerialization.data(withJSONObject: [
            "session_id": "pi-relay-test",
            "_source": "pi",
            "hook_event_name": "PreToolUse",
            "tool_name": "bash",
            "cwd": "/tmp/relay",
        ])
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [hookPath, "--relay", "--socket", socketPath, "--socket-owner", String(getuid())]
        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        stdin.fileHandleForWriting.write(input)
        try stdin.fileHandleForWriting.close()
        let watchdog = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watchdog)
        process.waitUntilExit()
        watchdog.cancel()

        let errorText = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0, errorText)
        let answer = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(answer, "{}", "the island answers an event with nothing to decide")
    }
}
