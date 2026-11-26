import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

// MARK: - Selection set (pure)

final class PhotoSelectionSetTests: XCTestCase {
    private let photos = ["a", "b", "c", "d", "e"].map { URL(fileURLWithPath: "/p/\($0).jpg") }
    private func names(_ set: PhotoSelectionSet) -> [String] { set.ordered(in: photos).map(\.lastPathComponent) }

    func testPlainClickSelectsOnlyThatPhoto() {
        var set = PhotoSelectionSet()
        set.click(photos[1], modifier: .none, visible: photos)
        set.click(photos[3], modifier: .none, visible: photos)
        XCTAssertEqual(names(set), ["d.jpg"])
        XCTAssertEqual(set.primary, photos[3])
        XCTAssertEqual(set.anchor, photos[3])
    }

    func testCommandClickTogglesAndKeepsAPrimary() {
        var set = PhotoSelectionSet(single: photos[0])
        set.click(photos[2], modifier: .command, visible: photos)
        set.click(photos[4], modifier: .command, visible: photos)
        XCTAssertEqual(names(set), ["a.jpg", "c.jpg", "e.jpg"])
        XCTAssertEqual(set.primary, photos[4])

        set.click(photos[4], modifier: .command, visible: photos) // toggle off the primary
        XCTAssertEqual(names(set), ["a.jpg", "c.jpg"])
        XCTAssertEqual(set.primary, photos[2], "primary falls back to the last remaining photo")
        set.click(photos[0], modifier: .command, visible: photos)
        set.click(photos[2], modifier: .command, visible: photos)
        XCTAssertEqual(set.count, 0)
        XCTAssertNil(set.primary)
    }

    func testShiftClickSelectsTheRangeFromTheAnchorInEitherDirection() {
        var set = PhotoSelectionSet(single: photos[1])
        set.click(photos[3], modifier: .shift, visible: photos)
        XCTAssertEqual(names(set), ["b.jpg", "c.jpg", "d.jpg"])
        XCTAssertEqual(set.primary, photos[3])
        set.click(photos[0], modifier: .shift, visible: photos) // anchor stays at b, range is replaced
        XCTAssertEqual(names(set), ["a.jpg", "b.jpg"])
        XCTAssertEqual(set.anchor, photos[1])

        set.click(photos[4], modifier: .command, visible: photos) // ⌘ moves the anchor
        set.click(photos[2], modifier: .shift, visible: photos)
        XCTAssertEqual(names(set), ["c.jpg", "d.jpg", "e.jpg"])
    }

    func testShiftWithoutAnchorAndInvisiblePhotos() {
        var set = PhotoSelectionSet()
        set.click(photos[2], modifier: .shift, visible: photos)
        XCTAssertEqual(names(set), ["c.jpg"], "no anchor: acts like a plain click")
        set.click(URL(fileURLWithPath: "/elsewhere/x.jpg"), modifier: .command, visible: photos)
        XCTAssertEqual(names(set), ["c.jpg"], "photos not in the strip are ignored")
    }

    func testRestrictDropsHiddenPhotos() {
        var set = PhotoSelectionSet(single: photos[0])
        set.click(photos[3], modifier: .shift, visible: photos)
        set.restrict(to: [photos[0], photos[2]])
        XCTAssertEqual(set.ordered(in: photos).map(\.lastPathComponent), ["a.jpg", "c.jpg"])
        XCTAssertEqual(set.primary, photos[0], "hidden primary moves to the first visible member")
    }
}

// MARK: - Batch runner (logic with closures)

private struct Boom: LocalizedError {
    let errorDescription: String?
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _opened: [URL] = []
    private var _progress: [Int] = []
    var opened: [URL] { lock.withLock { _opened } }
    var progress: [Int] { lock.withLock { _progress } }
    func open(_ url: URL) { lock.withLock { _opened.append(url) } }
    func step(_ done: Int) { lock.withLock { _progress.append(done) } }
}

final class BatchCheckoutRunnerTests: XCTestCase {
    private let photos = ["a.jpg", "b.ARW", "c.jpg", "d.jpg"].map { URL(fileURLWithPath: "/p/\($0)") }

    private func created(_ url: URL) -> CreatedSession {
        makeCreatedSession(source: url, root: URL(fileURLWithPath: "/r"), sessionID: "s-\(url.lastPathComponent)")
    }

    private func run(failing: [String: String], openFailure: String? = nil, recorder: Recorder) async -> BatchReport {
        await BatchCheckout.run(
            sources: photos,
            editorID: "gimp",
            create: { url in
                if let reason = failing[url.lastPathComponent] { throw Boom(errorDescription: reason) }
                return self.created(url)
            },
            open: { created in
                recorder.open(created.session.sourceURL)
                if let openFailure { throw Boom(errorDescription: openFailure) }
            },
            progress: { done, _ in recorder.step(done) }
        )
    }

    func testAllSucceedOnlyTheFirstIsOpened() async {
        let recorder = Recorder()
        let report = await run(failing: [:], recorder: recorder)

        XCTAssertEqual(report.entries.map(\.outcome), [.opened, .checkedOut, .checkedOut, .checkedOut])
        XCTAssertEqual(recorder.opened, [photos[0]], "one editor window per batch")
        XCTAssertEqual(report.checkedOut, 4)
        XCTAssertEqual(report.opened?.source, photos[0])
        XCTAssertEqual(recorder.progress, [1, 2, 3, 4])
        XCTAssertTrue(report.entries.allSatisfy { $0.created?.session.sourceURL == $0.source })
    }

    func testFailuresDoNotStopTheBatchAndKeepTheirReasonsInOrder() async {
        let recorder = Recorder()
        let report = await run(failing: ["b.ARW": "Cannot read the image", "d.jpg": "Disk full"], recorder: recorder)

        XCTAssertEqual(report.entries.map(\.outcome), [
            .opened, .failed(reason: "Cannot read the image"), .checkedOut, .failed(reason: "Disk full")
        ])
        XCTAssertEqual(report.failures.map(\.source.lastPathComponent), ["b.ARW", "d.jpg"])
        XCTAssertEqual(report.checkedOut, 2)
        XCTAssertNil(report.failures.first?.created)
    }

    func testWhenTheFirstFailsTheFirstSuccessIsOpened() async {
        let recorder = Recorder()
        let report = await run(failing: ["a.jpg": "Unsupported format"], recorder: recorder)
        XCTAssertEqual(report.entries.map(\.outcome), [.failed(reason: "Unsupported format"), .opened, .checkedOut, .checkedOut])
        XCTAssertEqual(recorder.opened, [photos[1]])
    }

    func testEditorFailureKeepsTheCopyAndOpensNothingElse() async {
        let recorder = Recorder()
        let report = await run(failing: [:], openFailure: "The editor \"gimp\" is not installed.", recorder: recorder)
        XCTAssertEqual(report.entries.map(\.outcome), [
            .createdButNotOpened(reason: "The editor \"gimp\" is not installed."), .checkedOut, .checkedOut, .checkedOut
        ])
        XCTAssertEqual(recorder.opened.count, 1, "no cascade of launch attempts")
        XCTAssertNil(report.opened)
        XCTAssertEqual(report.checkedOut, 4)
    }

    func testEmptyBatch() async {
        let report = await BatchCheckout.run(sources: [], editorID: "preview", create: { _ in throw Boom(errorDescription: "x") },
                                             open: { _ in })
        XCTAssertEqual(report.entries, [])
        XCTAssertEqual(report.checkedOut, 0)
    }
}

// MARK: - View model

@MainActor
final class BatchViewModelTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomBatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg", "c.jpg", "d.jpg"] { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func model(_ fake: FakeCheckout, language: String = "en") async throws -> DarkroomViewModel {
        let vm = DarkroomViewModel(service: fake, strings: StatusStrings(bundle: try lprojBundle(language), timeZone: utc))
        await vm.open(folder: folder)
        return vm
    }

    func testClicksMaintainTheSetAndExternalSelectionCollapsesIt() async throws {
        let vm = try await model(FakeCheckout(result: .failure(Failure(errorDescription: "unused"))))
        XCTAssertEqual(vm.selectedPhotos.map(\.lastPathComponent), ["a.jpg"], "opening a folder selects the first photo")

        vm.click(vm.images[2], modifier: .shift)
        XCTAssertEqual(vm.selectedPhotos.map(\.lastPathComponent), ["a.jpg", "b.jpg", "c.jpg"])
        XCTAssertEqual(vm.selection, vm.images[2], "the clicked photo is shown")
        vm.click(vm.images[1], modifier: .command)
        XCTAssertEqual(vm.selectedPhotos.map(\.lastPathComponent), ["a.jpg", "c.jpg"])

        vm.selection = vm.images[3] // keyboard/sidebar selection
        XCTAssertEqual(vm.selectedPhotos.map(\.lastPathComponent), ["d.jpg"])
    }

    func testBatchCreatesAllOpensFirstAndListsFailures() async throws {
        let fake = FakeCheckout(result: .failure(Failure(errorDescription: "unused")))
        fake.createResults["b.jpg"] = .failure(Failure(errorDescription: "Unsupported photo format: .jpg"))
        let vm = try await model(fake)
        vm.editorID = "gimp"
        vm.click(vm.images[3], modifier: .shift) // a…d

        await vm.checkOutSelection()               // ⌘E with several selected → batch

        XCTAssertTrue(fake.calls.isEmpty, "the single check-out path is not used")
        XCTAssertEqual(fake.created.map(\.lastPathComponent), ["a.jpg", "b.jpg", "c.jpg", "d.jpg"])
        XCTAssertEqual(fake.reopened.map(\.0), ["batch-a.jpg"], "only the first photo's editor is opened")
        XCTAssertEqual(fake.reopened.map(\.1), ["gimp"])
        XCTAssertEqual(Set(vm.sessions.keys.map(\.lastPathComponent)), ["a.jpg", "c.jpg", "d.jpg"])
        XCTAssertFalse(vm.isBatchRunning)

        let report = try XCTUnwrap(vm.batchReport)
        XCTAssertEqual(vm.statusLines.primary, "Checked out 3 of 4 · opened a.jpg in GIMP · 1 failed")
        XCTAssertEqual(report.entries.map(vm.strings.batchEntryLine), [
            "a.jpg: opened in the editor",
            "b.jpg: failed: Unsupported photo format: .jpg",
            "c.jpg: checked out",
            "d.jpg: checked out"
        ])
        vm.dismissBatchReport()
        XCTAssertNil(vm.batchReport)
    }

    func testSingleSelectionStillUsesTheNormalCheckOut() async throws {
        let fake = FakeCheckout(result: .success(makeCreatedSession(source: folder.appendingPathComponent("a.jpg").standardizedFileURL,
                                                                     root: folder)))
        let vm = try await model(fake)
        await vm.checkOutSelection()
        XCTAssertEqual(fake.calls.count, 1)
        XCTAssertTrue(fake.created.isEmpty)
        XCTAssertNil(vm.batchReport)
    }

    func testEditorFailureIsReportedInChinese() async throws {
        let fake = FakeCheckout(result: .failure(Failure(errorDescription: "unused")))
        fake.reopenFailure = Failure(errorDescription: "编辑器未安装")
        let vm = try await model(fake, language: "zh-Hans")
        vm.click(vm.images[1], modifier: .shift)

        await vm.batchCheckOut()

        XCTAssertEqual(vm.statusLines.primary, "已检出 2/2 · 未打开编辑器")
        XCTAssertEqual(vm.batchReport?.entries.map(vm.strings.batchEntryLine),
                       ["a.jpg：已检出，但编辑器未能打开：编辑器未安装", "b.jpg：已检出"])
    }
}

// MARK: - Real RoundTripKit wiring

@MainActor
final class BatchWiringTests: XCTestCase {
    func testRealBatchCreatesCopiesOpensOneAndSurvivesABrokenRAW() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomBatchReal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        try ImportFixtures.write(.meadow(variant: 0), to: photos.appendingPathComponent("a.jpg"), exifDate: nil)
        try Data("not a raw file".utf8).write(to: photos.appendingPathComponent("b.ARW"))
        try ImportFixtures.write(.checkerboard(variant: 0), to: photos.appendingPathComponent("c.jpg"), exifDate: nil)
        let before = try ImageFolder.list(photos).map { try FileFingerprinter.fingerprint(of: $0) }
        let launcher = RecordingLauncher()
        let layout = RoundTripLayout(root: base.appendingPathComponent("AppSupport", isDirectory: true))
        let vm = DarkroomViewModel(
            service: RoundTripCheckoutService(layout: layout, launcher: launcher,
                                              resolveEditor: { _ in URL(fileURLWithPath: "/Applications/Fake.app") }),
            strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc)
        )
        await vm.open(folder: photos)
        vm.click(vm.images[2], modifier: .shift)

        await vm.checkOutSelection()

        let report = try XCTUnwrap(vm.batchReport)
        XCTAssertEqual(report.entries.map(\.source.lastPathComponent), ["a.jpg", "b.ARW", "c.jpg"])
        XCTAssertEqual(report.entries[0].outcome, .opened)
        guard case .failed = report.entries[1].outcome else { return XCTFail("broken RAW should fail: \(report.entries[1].outcome)") }
        XCTAssertEqual(report.entries[2].outcome, .checkedOut)
        XCTAssertEqual(launcher.opened, [try XCTUnwrap(report.entries[0].created?.workingCopyURL)])
        for entry in [report.entries[0], report.entries[2]] {
            let created = try XCTUnwrap(entry.created)
            XCTAssertTrue(FileManager.default.fileExists(atPath: created.workingCopyURL.path))
            XCTAssertEqual(try SessionManifestStore.read(from: created.session.directory), created.manifest)
        }
        XCTAssertEqual(try ImageFolder.list(photos).map { try FileFingerprinter.fingerprint(of: $0) }, before, "originals untouched")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: photos.path).sorted(), ["a.jpg", "b.ARW", "c.jpg"])
    }
}
