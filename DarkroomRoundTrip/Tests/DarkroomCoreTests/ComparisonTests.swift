import CoreGraphics
import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

// MARK: - Pure comparison state and geometry

final class ComparisonStateTests: XCTestCase {
    func testInactiveStateShowsPreviewAndIgnoresSpace() {
        var state = ComparisonState()
        state.pressSpace()
        XCTAssertEqual(state.display, .preview)
        XCTAssertFalse(state.isSpaceHeld)
    }

    func testSliderPositionIsClampedAndKept() {
        var state = ComparisonState()
        state.activate()
        XCTAssertEqual(state.display, .slider(fraction: 0.5))
        state.setSlider(0.3)
        XCTAssertEqual(state.display, .slider(fraction: 0.3))
        state.setSlider(1.4)
        XCTAssertEqual(state.sliderFraction, 1)
        state.setSlider(-0.2)
        XCTAssertEqual(state.sliderFraction, 0)
        state.setSlider(.nan)
        XCTAssertEqual(state.sliderFraction, 0)
    }

    func testSpaceDownShowsOriginalAndSpaceUpReturnsToSameSlider() {
        var state = ComparisonState()
        state.activate()
        state.setSlider(0.7)

        state.pressSpace()
        XCTAssertEqual(state.display, .originalOnly)
        state.pressSpace() // key repeat
        XCTAssertEqual(state.display, .originalOnly)
        state.releaseSpace()
        XCTAssertEqual(state.display, .slider(fraction: 0.7))

        state.pressSpace()
        state.deactivate()
        XCTAssertEqual(state.display, .preview)
        XCTAssertFalse(state.isSpaceHeld)
    }

    func testBothImagesShareOneFittedRectAndFractionClampsToIt() {
        let rect = ComparisonGeometry.fittedRect(imageSize: CGSize(width: 3000, height: 2000), in: CGSize(width: 600, height: 600))
        XCTAssertEqual(rect, CGRect(x: 0, y: 100, width: 600, height: 400))
        let tall = ComparisonGeometry.fittedRect(imageSize: CGSize(width: 1000, height: 2000), in: CGSize(width: 600, height: 400))
        XCTAssertEqual(tall, CGRect(x: 200, y: 0, width: 200, height: 400))

        XCTAssertEqual(ComparisonGeometry.fraction(atX: 300, in: rect), 0.5)
        XCTAssertEqual(ComparisonGeometry.fraction(atX: -50, in: rect), 0)
        XCTAssertEqual(ComparisonGeometry.fraction(atX: 900, in: rect), 1)
        XCTAssertEqual(ComparisonGeometry.fittedRect(imageSize: .zero, in: CGSize(width: 10, height: 10)), .zero)
    }
}

// MARK: - View model: reclaim, comparison, export

@MainActor
final class ComparisonViewModelTests: XCTestCase {
    private var folder: URL!
    private var source: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomCompare-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        source = folder.appendingPathComponent("DSC0001.jpg").standardizedFileURL
        try Data("x".utf8).write(to: source)
        try Data("y".utf8).write(to: folder.appendingPathComponent("DSC0002.jpg"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func checkedOutModel(_ fake: FakeCheckout, language: String = "en") async throws -> DarkroomViewModel {
        let vm = DarkroomViewModel(service: fake, strings: StatusStrings(bundle: try lprojBundle(language), timeZone: utc))
        await vm.open(folder: folder)
        await vm.checkOut()
        return vm
    }

    private func fakeWithSession() -> (FakeCheckout, CreatedSession) {
        let created = makeCreatedSession(source: source, root: folder)
        return (FakeCheckout(result: .success(created), original: .untouched(verifiedAt: verifiedAt)), created)
    }

    func testComparisonUnavailableWithoutEditedVersion() async throws {
        let (fake, _) = fakeWithSession()
        fake.scriptedFingerprints = [fingerprint("baseline")]
        let vm = try await checkedOutModel(fake)

        await vm.pollOnce(now: verifiedAt)
        await vm.pollOnce(now: verifiedAt.addingTimeInterval(5))
        vm.toggleComparison()
        vm.spaceDown()

        XCTAssertFalse(vm.canCompare)
        XCTAssertFalse(vm.canExport)
        XCTAssertEqual(vm.comparison.display, .preview)
        XCTAssertEqual(fake.reclaimCalls, 0, "an unchanged copy must not reach ReclaimService")
    }

    func testPollingReclaimsOnlyAfterStableWindowThenEnablesComparison() async throws {
        let (fake, created) = fakeWithSession()
        let edited = fingerprint("edited in GIMP")
        let reclaimAt = verifiedAt.addingTimeInterval(StabilityWindow.defaultWindow)
        fake.scriptedFingerprints = [edited]
        fake.reclaimResult = .success(reclaimed(created, edited: edited, at: reclaimAt))
        let vm = try await checkedOutModel(fake)

        await vm.pollOnce(now: verifiedAt)
        XCTAssertEqual(fake.reclaimCalls, 0, "one sample of new content is not stable yet")
        XCTAssertFalse(vm.canCompare)

        await vm.pollOnce(now: verifiedAt.addingTimeInterval(0.2))
        XCTAssertEqual(fake.reclaimCalls, 0, "two samples closer than the window are not stable yet")

        await vm.pollOnce(now: reclaimAt)
        XCTAssertEqual(fake.reclaimCalls, 1)
        XCTAssertTrue(vm.canCompare)
        XCTAssertEqual(vm.selectedSession?.revision, 1)
        XCTAssertEqual(vm.statusLines.primary, "Edit #1 detected at 07:33 · ready to compare")
        XCTAssertEqual(vm.statusLines.original, "Original untouched · verified 07:33")

        vm.toggleComparison()
        XCTAssertEqual(vm.comparison.display, .slider(fraction: 0.5))
        vm.setSliderFraction(0.25)
        vm.spaceDown()
        XCTAssertEqual(vm.comparison.display, .originalOnly)
        vm.spaceUp()
        XCTAssertEqual(vm.comparison.display, .slider(fraction: 0.25))
        XCTAssertTrue(vm.canExport)
    }

    func testChangedOriginalDuringReclaimIsShown() async throws {
        let (fake, _) = fakeWithSession()
        fake.scriptedFingerprints = [fingerprint("edited")]
        fake.reclaimResult = .failure(ReclaimError.sourceChanged(source.path))
        let vm = try await checkedOutModel(fake)

        await vm.pollOnce(now: verifiedAt)
        await vm.pollOnce(now: verifiedAt.addingTimeInterval(1))

        XCTAssertEqual(vm.statusLines.original, "Original changed since the copy was made — please check it.")
        XCTAssertFalse(vm.canCompare)
    }

    func testSwitchingPhotosResetsComparisonAndKeepsSessionPerPhoto() async throws {
        let (fake, created) = fakeWithSession()
        let edited = fingerprint("edited")
        fake.scriptedFingerprints = [edited]
        fake.reclaimResult = .success(reclaimed(created, edited: edited, at: verifiedAt))
        let vm = try await checkedOutModel(fake)
        await vm.pollOnce(now: verifiedAt)
        await vm.pollOnce(now: verifiedAt.addingTimeInterval(1))
        vm.toggleComparison()

        vm.selection = vm.images[1]
        XCTAssertEqual(vm.comparison.display, .preview)
        XCTAssertFalse(vm.canCompare)

        vm.selection = vm.images[0]
        XCTAssertTrue(vm.canCompare, "the first photo's reclaimed edit is still there")
    }

    private func reclaimedModel(_ fake: FakeCheckout, _ created: CreatedSession, language: String = "en") async throws -> DarkroomViewModel {
        let edited = fingerprint("edited")
        fake.scriptedFingerprints = [edited]
        fake.reclaimResult = .success(reclaimed(created, edited: edited, at: verifiedAt))
        let vm = try await checkedOutModel(fake, language: language)
        await vm.pollOnce(now: verifiedAt)
        await vm.pollOnce(now: verifiedAt.addingTimeInterval(1))
        vm.toggleComparison()
        return vm
    }

    func testExportRefusedByGuardrailShowsReason() async throws {
        let (fake, created) = fakeWithSession()
        fake.exportResult = .failure(ExportError.rejected(.insideOriginalFolder))
        let vm = try await reclaimedModel(fake, created)

        await vm.export(to: folder)

        XCTAssertEqual(fake.exportDestinations, [folder.appendingPathComponent("DSC0001_edit.jpg")])
        XCTAssertEqual(
            vm.errorMessage,
            "Export refused: That folder holds the original photo; choose another folder so it stays clean."
        )
        XCTAssertFalse(vm.isExporting)
    }

    func testExportRefusalIsLocalizedInChinese() async throws {
        let (fake, created) = fakeWithSession()
        fake.exportResult = .failure(ExportError.rejected(.isOriginal))
        let vm = try await reclaimedModel(fake, created, language: "zh-Hans")

        await vm.export(to: folder)

        XCTAssertEqual(vm.errorMessage, "导出被拒绝：这是原图本身。")
    }

    func testSuccessfulExportShowsNoticeAndUpdatesManifest() async throws {
        let (fake, created) = fakeWithSession()
        let vm = try await reclaimedModel(fake, created)
        var exportedManifest = try XCTUnwrap(vm.selectedSession?.manifest)
        let exportFolder = URL(fileURLWithPath: "/tmp/Exports", isDirectory: true)
        let record = ExportRecord(
            exportedAt: verifiedAt, destinationPath: exportFolder.appendingPathComponent("DSC0001_edit.jpg").path,
            fingerprint: fingerprint("edited"),
            requirementsPath: exportFolder.appendingPathComponent("DSC0001_edit_处理要求.txt").path, revision: 1
        )
        exportedManifest.exports = [record]
        fake.exportResult = .success(ExportResult(manifest: exportedManifest, record: record))

        await vm.export(to: exportFolder)

        XCTAssertNil(vm.errorMessage)
        XCTAssertEqual(vm.selectedSession?.manifest.exports, [record])
        XCTAssertEqual(vm.statusLines.primary, "Exported DSC0001_edit.jpg and its processing notes to Exports")
    }
}

// MARK: - Real RoundTripKit: reclaim + export wiring (fake launcher)

final class ReclaimExportWiringTests: XCTestCase {
    func testRealServiceReclaimsSavedEditAndExportsWithNotesBehindGuardrail() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomWiring-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let photos = base.appendingPathComponent("Pictures", isDirectory: true)
        let exports = base.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        let source = photos.appendingPathComponent("DSC0001.jpg")
        try Data("original bytes".utf8).write(to: source)
        let originalBefore = try FileFingerprinter.fingerprint(of: source)
        let service = RoundTripCheckoutService(
            layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport", isDirectory: true)),
            launcher: RecordingLauncher(),
            resolveEditor: { _ in URL(fileURLWithPath: "/Applications/Fake.app") },
            isDecodable: { _ in true },
            clock: { verifiedAt }
        )
        let created = try await service.checkOut(source: source, editorID: "preview")

        // The "editor" saves by atomic replace.
        try Data("edited bytes".utf8).write(to: created.workingCopyURL, options: .atomic)
        let first = await service.sample(workingCopy: created.workingCopyURL, previous: nil, at: verifiedAt)
        let second = await service.sample(workingCopy: created.workingCopyURL, previous: first,
                                          at: verifiedAt.addingTimeInterval(StabilityWindow.defaultWindow))
        XCTAssertEqual(first.fingerprint, second.fingerprint)
        let result = try await service.reclaim(session: created.session, manifest: created.manifest, samples: [first, second])
        XCTAssertEqual(result.manifest.editRevision, 1)
        XCTAssertEqual(result.record.fingerprint, try FileFingerprinter.fingerprint(of: created.workingCopyURL))

        do {
            _ = try await service.export(session: created.session, manifest: result.manifest,
                                         to: photos.appendingPathComponent("DSC0001_edit.jpg"))
            XCTFail("export into the photo folder must be refused")
        } catch {
            XCTAssertEqual(error as? ExportError, .rejected(.insideOriginalFolder))
        }

        let exported = try await service.export(session: created.session, manifest: result.manifest,
                                                to: exports.appendingPathComponent("DSC0001_edit.jpg"))
        XCTAssertEqual(try Data(contentsOf: exports.appendingPathComponent("DSC0001_edit.jpg")), Data("edited bytes".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: exported.record.requirementsPath))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path), ["DSC0001.jpg"])
        XCTAssertEqual(try FileFingerprinter.fingerprint(of: source), originalBefore)
    }
}
