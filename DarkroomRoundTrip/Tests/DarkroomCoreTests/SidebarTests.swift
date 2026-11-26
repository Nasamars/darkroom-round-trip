import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

/// Step 31: the sessions column hides while there are no sessions.
final class SidebarVisibilityTests: XCTestCase {
    func testEmptyIsHiddenAndTheFirstSessionShowsIt() {
        var rule = SidebarVisibility()
        XCTAssertFalse(rule.isVisible, "no sessions at launch → hidden")
        rule.sessionsChanged(hasSessions: false)
        XCTAssertFalse(rule.isVisible)
        rule.sessionsChanged(hasSessions: true)
        XCTAssertTrue(rule.isVisible, "first session → shown")
        rule.sessionsChanged(hasSessions: true)
        XCTAssertTrue(rule.isVisible, "more sessions change nothing")
        rule.sessionsChanged(hasSessions: false)
        XCTAssertFalse(rule.isVisible, "last session gone → hidden again")
        XCTAssertTrue(SidebarVisibility(hasSessions: true).isVisible)
    }

    func testAManualToggleWinsUntilEmptyOrNonEmptyChanges() {
        var rule = SidebarVisibility()
        rule.toggle()
        XCTAssertTrue(rule.isVisible, "opened by hand while empty")
        XCTAssertTrue(rule.isManual)
        rule.sessionsChanged(hasSessions: false)
        XCTAssertTrue(rule.isVisible, "still empty: the manual choice stays")

        rule.sessionsChanged(hasSessions: true)
        XCTAssertTrue(rule.isVisible)
        XCTAssertFalse(rule.isManual, "the state changed: automatic again")
        rule.setManually(false)
        rule.sessionsChanged(hasSessions: true)
        XCTAssertFalse(rule.isVisible, "closed by hand with sessions: not reopened by more sessions")
        rule.sessionsChanged(hasSessions: false)
        rule.sessionsChanged(hasSessions: true)
        XCTAssertTrue(rule.isVisible, "after empty → non-empty the automatic rule applies again")
    }
}

@MainActor
final class SidebarViewModelTests: XCTestCase {
    /// Step 32: the left column is the culling navigation, so a loaded folder counts as content
    /// too; it is hidden only with no folder loaded and no sessions.
    func testTheColumnFollowsLoadedPhotosSessionsAndTheToolbarToggle() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomSidebar-\(UUID().uuidString)", isDirectory: true)
        let empty = folder.appendingPathComponent("Empty", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("DSC0001.jpg"))
        let source = folder.appendingPathComponent("DSC0001.jpg").standardizedFileURL
        let fake = FakeCheckout(result: .success(makeCreatedSession(source: source, root: folder)),
                                original: .untouched(verifiedAt: verifiedAt))
        let vm = DarkroomViewModel(service: fake, strings: StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc))
        XCTAssertFalse(vm.sidebar.isVisible, "nothing loaded, no sessions → hidden")
        vm.toggleSidebar()
        XCTAssertTrue(vm.sidebar.isVisible, "opened by hand")
        vm.toggleSidebar()
        XCTAssertFalse(vm.sidebar.isVisible)

        await vm.open(folder: folder)
        XCTAssertTrue(vm.sidebar.isVisible, "photos loaded → shown")
        vm.setSidebarVisible(false)
        await vm.checkOut()
        XCTAssertEqual(vm.sessions.count, 1)
        XCTAssertFalse(vm.sidebar.isVisible, "closed by hand; a session does not change empty ↔ non-empty, so it stays closed")

        let bare = DarkroomViewModel(service: fake, strings: StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc))
        await bare.open(folder: empty)
        XCTAssertFalse(bare.sidebar.isVisible, "an empty folder and no sessions → still hidden")
        XCTAssertEqual(vm.strings.text("Show Sessions"), "展开会话栏")
    }
}
