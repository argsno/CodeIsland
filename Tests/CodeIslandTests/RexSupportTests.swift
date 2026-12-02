import XCTest
import CodeIslandCore
@testable import CodeIsland

/// Rex is a server-backed multiplexer: a click has to reach the right block
/// through the Rex CLI, and Smart Suppress has to ask the same server which
/// block is in front. Neither can be done by window-title matching.
final class RexSupportTests: XCTestCase {

    func testRexIsARecognizedTerminal() {
        XCTAssertTrue(
            TerminalActivator.knownTerminals.contains { $0.bundleId == "com.superlogical.rex" },
            "Rex must be recognized so the jump does not fall through to another terminal"
        )
        XCTAssertEqual(
            TerminalActivator.appLevelTerminalBundleId(termApp: "rex", termBundleId: nil),
            "com.superlogical.rex"
        )
    }

    func testARexClaudeSessionIsNotAnIDEOrNativeApp() {
        var session = SessionSnapshot()
        session.source = "claude"
        session.termBundleId = "com.superlogical.rex"
        session.rexBlockId = "block:abc"
        XCTAssertFalse(session.isIDETerminal)
        XCTAssertFalse(session.isNativeAppMode)
        XCTAssertEqual(session.terminalName, "Rex")
    }

    func testARexPaneRoutesFromTheTerminalItReports() {
        var session = SessionSnapshot()
        session.termApp = "rex"
        session.rexBlockId = "block:abc"
        XCTAssertTrue(RexController.shouldRoute(session))

        session.termApp = nil
        session.termBundleId = "com.superlogical.rex"
        XCTAssertTrue(RexController.shouldRoute(session))
    }

    func testAnAppLaunchedFromRexDoesNotInheritItsJump() {
        // Ghostty started from a Rex pane passes REX_BLOCK on to every shell it
        // starts, so its cards carry the block id of a pane they are not in.
        var session = SessionSnapshot()
        session.termBundleId = "com.mitchellh.ghostty"
        session.termApp = "ghostty"
        session.rexBlockId = "block:01a23205-8b7f-788b-8f65-a620691202b7"
        session.rexServer = "unix:///Users/me/Library/Application%20Support/rex/server.sock"
        XCTAssertFalse(RexController.shouldRoute(session))
    }

    func testACardWithoutTerminalAttributionStillRoutesThroughTheEnv() {
        // Cards recorded before the hooks forwarded REX_* have no TERM_PROGRAM
        // either; the block id is the only route they left.
        var session = SessionSnapshot()
        session.rexBlockId = "block:abc"
        XCTAssertTrue(RexController.shouldRoute(session))

        session.rexBlockId = nil
        XCTAssertFalse(RexController.shouldRoute(session))
    }

    func testIdentityUsesTheCapturedBlockAndServer() {
        var session = SessionSnapshot()
        session.rexBlockId = " block:abc "
        session.rexServer = " unix:///tmp/rex.sock "
        session.rexBinDir = " /tmp/rex/MacOS "

        XCTAssertEqual(
            RexController.identity(from: session),
            RexRoutingIdentity(
                blockId: "block:abc",
                serverAddress: "unix:///tmp/rex.sock",
                binDir: "/tmp/rex/MacOS"
            )
        )
    }

    func testIdentityIsRejectedForRemoteSessionsAndOddBlockIds() {
        var session = SessionSnapshot()
        session.rexBlockId = "block:abc"
        XCTAssertNotNil(RexController.identity(from: session))

        session.remoteHostId = "devbox"
        XCTAssertNil(RexController.identity(from: session), "a remote pane is not on this Mac's Rex server")

        session.remoteHostId = nil
        session.rexBlockId = "shell" // a label, not the full block id the hook exports
        XCTAssertNil(RexController.identity(from: session))

        session.rexBlockId = "--help"
        XCTAssertNil(RexController.identity(from: session))
    }

    func testOldCardsRecoverTheirRouteFromTheRunningCli() {
        var session = SessionSnapshot()
        session.cliPid = 4242
        session.cliStartTime = Date()
        session.termApp = "rex"

        let identity = RexController.identity(
            from: session,
            isLive: { _ in true },
            environment: { _, keys in
                XCTAssertEqual(keys, Set(["REX_BLOCK", "REX_SERVER", "REX_BIN_DIR"]))
                return [
                    "REX_BLOCK": "block:from-cli",
                    "REX_SERVER": "unix:///tmp/from-cli.sock",
                    "REX_BIN_DIR": "/tmp/rex/MacOS",
                ]
            }
        )

        XCTAssertEqual(
            identity,
            RexRoutingIdentity(
                blockId: "block:from-cli",
                serverAddress: "unix:///tmp/from-cli.sock",
                binDir: "/tmp/rex/MacOS"
            )
        )
    }

    func testARecycledPidIsNotReadForTheRoute() {
        var session = SessionSnapshot()
        session.cliPid = 4242
        session.cliStartTime = Date()
        var read = false

        let identity = RexController.identity(
            from: session,
            isLive: { _ in false },
            environment: { _, _ in
                read = true
                return ["REX_BLOCK": "block:wrong-process"]
            }
        )

        XCTAssertNil(identity)
        XCTAssertFalse(read)
    }

    func testFocusSelectsTheBlocksSessionThenItsWindow() throws {
        let directory = try temporaryRexBinDir()
        let identity = RexRoutingIdentity(
            blockId: "block:01a2306c-7743-76ed-87cf-8bdd0c18ef00",
            serverAddress: "unix:///Users/me/Library/Application%20Support/rex/server.sock",
            binDir: directory.path
        )
        var calls: [(path: String, args: [String])] = []

        let focused = RexController.focus(identity) { path, args, _, _ in
            calls.append((path, args))
            return Self.rexReply(for: args)
        }

        XCTAssertTrue(focused)
        XCTAssertEqual(calls.count, 4)
        XCTAssertTrue(calls.allSatisfy { $0.path == directory.appendingPathComponent("rex").path })
        XCTAssertEqual(calls[0].args, [
            "-S", "unix:///Users/me/Library/Application%20Support/rex/server.sock",
            "-s", "block:01a2306c-7743-76ed-87cf-8bdd0c18ef00",
            "block", "inspect", "block:01a2306c-7743-76ed-87cf-8bdd0c18ef00", "--json",
        ])
        XCTAssertEqual(calls[1].args, [
            "-S", "unix:///Users/me/Library/Application%20Support/rex/server.sock",
            "client", "ls", "--json",
        ])
        XCTAssertEqual(calls[2].args, [
            "-S", "unix:///Users/me/Library/Application%20Support/rex/server.sock",
            "-C", "client:app", "do", "session.select",
            "session_id=session:1", "window_id=window:1",
        ])
        XCTAssertEqual(calls[3].args, [
            "-S", "unix:///Users/me/Library/Application%20Support/rex/server.sock",
            "focus", "-s", "session:1", "block:01a2306c-7743-76ed-87cf-8bdd0c18ef00",
        ])
    }

    func testFocusWithoutACapturedServerUsesTheDefaultAddress() throws {
        let directory = try temporaryRexBinDir()
        let identity = RexRoutingIdentity(blockId: "block:abc", serverAddress: nil, binDir: directory.path)
        var calls: [[String]] = []

        XCTAssertTrue(RexController.focus(identity) { _, args, _, _ in
            calls.append(args)
            return Self.rexReply(for: args)
        })
        XCTAssertEqual(calls.last, ["focus", "-s", "session:1", "block:abc"])
    }

    func testFocusFallsBackToTheBlockAloneWhenItCannotResolveASession() throws {
        let directory = try temporaryRexBinDir()
        let identity = RexRoutingIdentity(blockId: "block:abc", serverAddress: nil, binDir: directory.path)
        var calls: [[String]] = []

        XCTAssertTrue(RexController.focus(identity) { _, args, _, _ in
            calls.append(args)
            return args.contains("block") ? nil : Data()
        })
        XCTAssertEqual(calls, [
            ["-s", "block:abc", "block", "inspect", "block:abc", "--json"],
            ["focus", "-s", "block:abc", "block:abc"],
        ])
    }

    func testClientActionIsSkippedWhenNoRexAppIsConnected() throws {
        let directory = try temporaryRexBinDir()
        let identity = RexRoutingIdentity(blockId: "block:abc", serverAddress: nil, binDir: directory.path)
        var calls: [[String]] = []

        XCTAssertTrue(RexController.focus(identity) { _, args, _, _ in
            calls.append(args)
            if args.contains("client") {
                return Data(#"{"clients":[{"client_id":"cli:1","connection_state":"connected","info":{"kind":"cli","name":"rex"}}]}"#.utf8)
            }
            return Self.rexReply(for: args)
        })
        XCTAssertFalse(calls.contains { $0.contains("session.select") })
        XCTAssertEqual(calls.last, ["focus", "-s", "session:1", "block:abc"])
    }

    func testFocusFailsWhenThereIsNoExecutable() {
        let identity = RexRoutingIdentity(
            blockId: "block:abc",
            serverAddress: nil,
            binDir: "/definitely/not/a/rex/install"
        )
        var ran = false
        XCTAssertNil(RexController.executable(for: identity, isExecutable: { _ in false }))
        XCTAssertFalse(RexController.focus(
            identity,
            runner: { _, _, _, _ in
                ran = true
                return Data()
            },
            isExecutable: { _ in false }
        ))
        XCTAssertFalse(ran)
    }

    func testIsFocusedReadsTheActiveWindowOfTheBlocksSession() throws {
        let directory = try temporaryRexBinDir()
        let identity = RexRoutingIdentity(blockId: "block:abc", serverAddress: "unix:///tmp/rex.sock", binDir: directory.path)
        var calls: [[String]] = []

        let focused = RexController.isFocused(identity) { _, args, _, _ in
            calls.append(args)
            if args.contains("block") {
                return Data(#"{"session_id":"session:1","block":{"block_id":"block:abc"}}"#.utf8)
            }
            return Data(#"{"active_window_id":"window:1","windows":[{"window_id":"window:1","focused_block_id":"block:abc"},{"window_id":"window:2","focused_block_id":"block:other"}]}"#.utf8)
        }

        XCTAssertTrue(focused)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[0], [
            "-S", "unix:///tmp/rex.sock",
            "-s", "block:abc", "block", "inspect", "block:abc", "--json",
        ])
        XCTAssertEqual(calls[1], ["-S", "unix:///tmp/rex.sock", "session", "inspect", "session:1", "--json"])
    }

    func testIsFocusedIsFalseForAnotherWindowOrAMalformedReply() throws {
        let directory = try temporaryRexBinDir()
        let identity = RexRoutingIdentity(blockId: "block:abc", serverAddress: nil, binDir: directory.path)
        let otherWindow = #"{"active_window_id":"window:2","windows":[{"window_id":"window:2","focused_block_id":"block:other"}]}"#

        XCTAssertFalse(RexController.isFocused(identity) { _, args, _, _ in
            args.contains("block")
                ? Data(#"{"session_id":"session:1"}"#.utf8)
                : Data(otherWindow.utf8)
        })
        XCTAssertFalse(RexController.isFocused(identity) { _, args, _, _ in
            args.contains("block") ? Data("not json".utf8) : Data(otherWindow.utf8)
        })
    }

    private static func rexReply(for args: [String]) -> Data {
        if args.contains("block") {
            return Data(#"{"session_id":"session:1","block":{"window_id":"window:1"}}"#.utf8)
        }
        if args.contains("client") {
            return Data(#"{"clients":[{"client_id":"client:app","connection_state":"connected","info":{"kind":"app","name":"Rex"}}]}"#.utf8)
        }
        return Data()
    }

    private func temporaryRexBinDir() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let binary = directory.appendingPathComponent("rex")
        try Data().write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }
}
