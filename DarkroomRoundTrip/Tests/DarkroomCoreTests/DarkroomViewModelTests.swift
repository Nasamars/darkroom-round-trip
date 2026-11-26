import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

// MARK: - View model

@MainActor
final class DarkroomViewModelTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func touch(_ names: String...) throws {
        for name in names { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
    }

    private func model(_ fake: FakeCheckout) throws -> DarkroomViewModel {
        DarkroomViewModel(service: fake, strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc))
    }

    func testOpeningFolderListsOnlySupportedPhotosAndSelectsFirst() async throws {
        try touch("b.HEIC", "a.jpg", "notes.txt", ".hidden.jpg", "c.ARW", "img10.png", "img2.png")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub.jpg"), withIntermediateDirectories: true)
        let vm = try model(FakeCheckout(result: .failure(Failure(errorDescription: "unused"))))

        await vm.open(folder: folder)

        XCTAssertEqual(vm.images.map(\.lastPathComponent), ["a.jpg", "b.HEIC", "c.ARW", "img2.png", "img10.png"])
        XCTAssertEqual(vm.selection?.lastPathComponent, "a.jpg")
        XCTAssertEqual(vm.statusLines.primary, "Ready · ⌘E edits a copy; the original stays untouched.")
    }

    func testSelectingAnImageChangesSelection() async throws {
        try touch("a.jpg", "b.jpg")
        let vm = try model(FakeCheckout(result: .failure(Failure(errorDescription: "unused"))))
        await vm.open(folder: folder)

        vm.selection = vm.images[1]

        XCTAssertEqual(vm.selection?.lastPathComponent, "b.jpg")
        XCTAssertTrue(vm.canCheckOut)
    }

    func testSuccessfulCheckoutMovesToCheckedOutWithVerifiedOriginal() async throws {
        try touch("DSC0001.jpg")
        let source = folder.appendingPathComponent("DSC0001.jpg").standardizedFileURL
        let created = makeCreatedSession(source: source, root: folder)
        let fake = FakeCheckout(result: .success(created), original: .untouched(verifiedAt: verifiedAt))
        let vm = try model(fake)
        await vm.open(folder: folder)
        vm.editorID = "gimp"

        await vm.checkOut()

        XCTAssertEqual(fake.calls.map(\.0), [source])
        XCTAssertEqual(fake.calls.map(\.1), ["gimp"])
        guard case let .checkedOut(summary) = vm.phase else { return XCTFail("phase \(vm.phase)") }
        XCTAssertEqual(summary.sessionID, "20261112-063005_a1b2c3d4")
        XCTAssertEqual(summary.workingCopy, created.workingCopyURL)
        XCTAssertEqual(vm.statusLines.primary, "Opened a copy of DSC0001.jpg in GIMP · session 20261112-063005_a1b2c3d4")
        XCTAssertEqual(vm.statusLines.original, "Original untouched · verified 07:33")
        XCTAssertNil(vm.errorMessage)
    }

    func testFailedCheckoutShowsErrorAndAllowsRetry() async throws {
        try touch("DSC0001.jpg")
        let fake = FakeCheckout(result: .failure(Failure(errorDescription: "The editor \"photoshop\" is not installed.")))
        let vm = try model(fake)
        await vm.open(folder: folder)

        await vm.checkOut()

        XCTAssertEqual(vm.phase, .failed("The editor \"photoshop\" is not installed."))
        XCTAssertEqual(vm.errorMessage, "The editor \"photoshop\" is not installed.")
        XCTAssertEqual(vm.statusLines.primary, "Could not edit a copy: The editor \"photoshop\" is not installed.")
        XCTAssertNil(vm.statusLines.original)
        XCTAssertTrue(vm.canCheckOut, "a failure must not block a retry")

        fake.result = .success(makeCreatedSession(source: vm.selection!, root: folder))
        await vm.checkOut()
        guard case .checkedOut = vm.phase else { return XCTFail("retry should succeed, got \(vm.phase)") }
    }

    func testChangingSelectionAfterCheckoutReturnsToIdle() async throws {
        try touch("a.jpg", "b.jpg")
        let vm = try model(FakeCheckout(result: .success(makeCreatedSession(
            source: folder.appendingPathComponent("a.jpg"), root: folder))))
        await vm.open(folder: folder)
        await vm.checkOut()

        vm.selection = vm.images[1]

        XCTAssertEqual(vm.phase, .idle)
    }

    func testCheckoutWithoutSelectionDoesNothing() async throws {
        let fake = FakeCheckout(result: .failure(Failure(errorDescription: "unused")))
        let vm = try model(fake)

        await vm.checkOut()

        XCTAssertTrue(fake.calls.isEmpty)
        XCTAssertEqual(vm.phase, .idle)
        XCTAssertFalse(vm.canCheckOut)
        XCTAssertEqual(vm.statusLines.primary, "Choose a folder, then select a photo.")
    }
}

// MARK: - Status text

final class StatusStringsTests: XCTestCase {
    func testOriginalLinesInEnglish() throws {
        let strings = StatusStrings(bundle: try lprojBundle("en"), timeZone: utc)
        XCTAssertEqual(strings.originalLine(.untouched(verifiedAt: verifiedAt)), "Original untouched · verified 07:33")
        XCTAssertEqual(strings.originalLine(.changed), "Original changed since the copy was made — please check it.")
        XCTAssertEqual(strings.originalLine(.missing), "Original not found · not verified")
        XCTAssertEqual(strings.lines(for: .checkingOut(filename: "a.jpg"), hasSelection: true).primary,
                       "Creating a working copy of a.jpg…")
    }

    func testChineseTranslationsComeFromTheStringCatalog() throws {
        let strings = StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc)
        XCTAssertEqual(strings.originalLine(.untouched(verifiedAt: verifiedAt)), "原图未改动 · 核对于 07:33")
        XCTAssertEqual(strings.editorTitle("preview"), "预览")
        let summary = CheckoutSummary(filename: "a.jpg", sessionID: "s1", editorID: "preview",
                                      workingCopy: URL(fileURLWithPath: "/x"), original: .missing)
        XCTAssertEqual(strings.lines(for: .checkedOut(summary), hasSelection: true).primary, "已用预览打开 a.jpg 的副本 · 会话 s1")
    }
}

// MARK: - Real RoundTripKit chain (fake launcher, no external app)

final class RoundTripCheckoutServiceTests: XCTestCase {
    func testFullChainCreatesSessionCopyAndOpensOnlyTheCopy() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomChain-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let source = photos.appendingPathComponent("DSC0001.jpg")
        try Data("original bytes".utf8).write(to: source)
        let before = try FileFingerprinter.fingerprint(of: source)
        let launcher = RecordingLauncher()
        let service = RoundTripCheckoutService(
            layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport", isDirectory: true)),
            launcher: launcher,
            resolveEditor: { _ in URL(fileURLWithPath: "/Applications/Fake.app") },
            clock: { verifiedAt }
        )

        let created = try await service.checkOut(source: source, editorID: "preview")
        let original = await service.verifyOriginal(of: created.manifest)

        XCTAssertEqual(launcher.opened, [created.workingCopyURL])
        XCTAssertEqual(try Data(contentsOf: created.workingCopyURL), Data("original bytes".utf8))
        XCTAssertEqual(try SessionManifestStore.read(from: created.session.directory), created.manifest)
        XCTAssertEqual(original, .untouched(verifiedAt: verifiedAt))
        XCTAssertEqual(try FileFingerprinter.fingerprint(of: source), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path), ["DSC0001.jpg"])

        try Data("changed".utf8).write(to: source)
        let afterChange = await service.verifyOriginal(of: created.manifest)
        XCTAssertEqual(afterChange, .changed)
    }

    func testRoundTripRootOverride() {
        let defaults = UserDefaults(suiteName: "DarkroomTests-\(UUID().uuidString)")!
        XCTAssertTrue(AppPaths.roundTripRoot(defaults: defaults).path.hasSuffix("Application Support/DarkroomRoundTrip"))
        defaults.set("/tmp/drill-root", forKey: AppPaths.rootOverrideKey)
        XCTAssertEqual(AppPaths.roundTripRoot(defaults: defaults).path, "/tmp/drill-root")
    }
}
