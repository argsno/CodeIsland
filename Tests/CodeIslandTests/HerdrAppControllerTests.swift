import XCTest
import CodeIslandCore
@testable import CodeIsland

final class HerdrAppControllerTests: XCTestCase {

    /// What `herdr-app ls` prints for a window showing two of this Mac's
    /// spaces and one machine's: the machine's terminals are addressed with
    /// its name, this Mac's without.
    private let listing = Data("""
    {"spaces":[
      {"id":"sp1","machine":null,"active":true,"tabs":[
        {"id":"tb1","active":false,"terminals":[{"terminal":"t1","pane":"p-local-hidden"}]},
        {"id":"tb2","active":true,"terminals":[{"terminal":"t2","pane":"p-local-shown"}]}
      ]},
      {"id":"sp2","machine":null,"active":false,"tabs":[
        {"id":"tb3","active":true,"terminals":[{"terminal":"t4","pane":"p-other-space"}]}
      ]},
      {"id":"sp3","machine":"myserver","active":true,"tabs":[
        {"id":"tb4","active":true,"terminals":[{"terminal":"myserver/t1","pane":"p-remote"}]}
      ]}
    ]}
    """.utf8)

    // MARK: - Reading the app's listing

    func testPaneIdComesFromTheSpaceShowingTheTerminal() {
        XCTAssertEqual(HerdrAppController.paneId(forTerminal: "t2", in: listing), "p-local-shown")
        XCTAssertEqual(HerdrAppController.paneId(forTerminal: "t1", in: listing), "p-local-hidden")
        XCTAssertEqual(HerdrAppController.paneId(forTerminal: "myserver/t1", in: listing), "p-remote")
        XCTAssertNil(HerdrAppController.paneId(forTerminal: "t9", in: listing))
    }

    func testShowingNeedsTheActiveSpaceAndItsActiveTab() {
        XCTAssertTrue(HerdrAppController.isShowing(terminalId: "t2", in: listing))
        XCTAssertFalse(HerdrAppController.isShowing(terminalId: "t1", in: listing), "its tab is not the one shown")
        XCTAssertFalse(HerdrAppController.isShowing(terminalId: "t4", in: listing), "its space is not the one shown")
    }

    func testListingThatIsNotTheAppsAnswersNothing() {
        XCTAssertNil(HerdrAppController.paneId(forTerminal: "t2", in: Data("not json".utf8)))
        XCTAssertFalse(HerdrAppController.isShowing(terminalId: "t2", in: Data(#"{"spaces":[]}"#.utf8)))
    }

    // MARK: - Focusing a pane

    func testFocusShowsThePaneTheListingNames() {
        var invocations: [[String]] = []
        let focused = HerdrAppController.focus(terminalId: " t2 ") { _, args, _ in
            invocations.append(args)
            return args == ["ls"] ? self.listing : Data(#"{"ok":true}"#.utf8)
        }

        XCTAssertTrue(focused)
        XCTAssertEqual(invocations, [["ls"], ["do", "pane.focus", "--pane", "p-local-shown"]])
    }

    /// The app answers only once its window is up; before that the address is
    /// all a click has, and `pane.focus` takes it too.
    func testFocusFallsBackToTheTerminalAddress() {
        var invocations: [[String]] = []
        let focused = HerdrAppController.focus(terminalId: "t2") { _, args, _ in
            invocations.append(args)
            return args == ["ls"] ? nil : Data(#"{"ok":true}"#.utf8)
        }

        XCTAssertTrue(focused)
        XCTAssertEqual(invocations, [["ls"], ["do", "pane.focus", "--terminal", "t2"]])
    }

    func testFocusReportsWhatTheAppSaid() {
        XCTAssertFalse(HerdrAppController.focus(terminalId: "t2") { _, args, _ in
            args == ["ls"] ? nil : Data(#"{"error":"no such pane"}"#.utf8)
        })
        XCTAssertFalse(HerdrAppController.focus(terminalId: "t2") { _, _, _ in nil })
    }

    /// The address goes to the app as an argument; one that looks like an
    /// option would be read as one.
    func testOptionShapedTerminalIsNeverRun() {
        var ran = false
        XCTAssertFalse(HerdrAppController.focus(terminalId: "--terminal") { _, _, _ in
            ran = true
            return Data(#"{"ok":true}"#.utf8)
        })
        XCTAssertFalse(HerdrAppController.isShowing(terminalId: " -h") { _, _, _ in
            ran = true
            return self.listing
        })
        XCTAssertFalse(ran)
    }

    func testExecutableComesFromTheAppBundle() {
        let path = HerdrAppController.executable(
            appURL: { bundleId in
                XCTAssertEqual(bundleId, "dev.herdr.app")
                return URL(fileURLWithPath: "/Applications/Herdr.app")
            },
            isExecutable: { $0 == "/Applications/Herdr.app/Contents/MacOS/Herdr" }
        )
        XCTAssertEqual(path, "/Applications/Herdr.app/Contents/MacOS/Herdr")

        XCTAssertNil(HerdrAppController.executable(appURL: { _ in nil }))
        XCTAssertNil(HerdrAppController.executable(
            appURL: { _ in URL(fileURLWithPath: "/Applications/Herdr.app") },
            isExecutable: { _ in false }
        ))
    }
}
