import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

// MARK: - Pure model

final class CullModelTests: XCTestCase {
    private let photos = ["a.jpg", "b.jpg", "c.jpg", "d.jpg"].map { URL(fileURLWithPath: "/p/\($0)") }

    func testProgressCountsOnlyTheGivenPhotos() {
        let marks: [String: CullMark] = [
            "/p/a.jpg": .keep, "/p/b.jpg": .reject, "/p/c.jpg": .keep, "/elsewhere/x.jpg": .reject
        ]
        let progress = CullProgress(images: photos, marks: marks)
        XCTAssertEqual(progress, CullProgress(images: photos, marks: marks))
        XCTAssertEqual([progress.rated, progress.total, progress.kept, progress.rejected], [3, 4, 2, 1])
        XCTAssertEqual(CullProgress(images: [], marks: marks).total, 0)
    }

    func testFilterAndKey() {
        XCTAssertTrue(CullFilter.all.includes(nil))
        XCTAssertTrue(CullFilter.keep.includes(.keep))
        XCTAssertFalse(CullFilter.keep.includes(nil))
        XCTAssertFalse(CullFilter.reject.includes(.keep))
        XCTAssertEqual(CullKey.of(URL(fileURLWithPath: "/p/./sub/../a.jpg")), "/p/a.jpg")
    }

    func testProgressTextInEnglishAndChinese() throws {
        let progress = CullProgress(images: photos, marks: ["/p/a.jpg": .keep, "/p/b.jpg": .reject])
        XCTAssertEqual(StatusStrings(bundle: try lprojBundle("en")).progressLine(progress), "Rated 2/4 · keep 1 · alternate 0 · reject 1 · undecided 2")
        XCTAssertEqual(StatusStrings(bundle: try lprojBundle("zh-Hans")).progressLine(progress), "已评 2/4 · 保留 1 · 备选 0 · 淘汰 1 · 未定 2")
    }
}

// MARK: - Store

final class CullStoreTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomCullStore-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testMissingFileLoadsEmptyAndSaveRoundTrips() throws {
        let store = CullStore(appRoot: folder)
        XCTAssertEqual(store.fileURL.path, folder.appendingPathComponent("Culling/marks.json").path)
        XCTAssertEqual(try store.load(), [:])

        try store.save(["/p/a.jpg": .keep, "/p/b.jpg": .reject])
        XCTAssertEqual(try store.load(), ["/p/a.jpg": .keep, "/p/b.jpg": .reject])
        try store.save(["/p/a.jpg": .keep])
        XCTAssertEqual(try store.load(), ["/p/a.jpg": .keep])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.fileURL.deletingLastPathComponent().path), ["marks.json"])
    }

    func testDamagedFileIsBackedUpAndThrowsInsteadOfLoadingEmpty() throws {
        let store = CullStore(fileURL: folder.appendingPathComponent("marks.json"), clock: { verifiedAt })
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let damaged = Data(#"{"schemaVersion":1,"marks":{"/p/a.jpg":"ke"#.utf8)
        try damaged.write(to: store.fileURL)

        XCTAssertThrowsError(try store.load()) { error in
            guard case let .damaged(backupPath) = error as? CullStoreError else { return XCTFail("\(error)") }
            XCTAssertEqual(try? Data(contentsOf: URL(fileURLWithPath: backupPath)), damaged)
            XCTAssertTrue(backupPath.hasSuffix("marks.corrupt-\(Self.stamp(verifiedAt)).json"))
        }
        XCTAssertEqual(try Data(contentsOf: store.fileURL), damaged, "the damaged file stays in place")
    }

    func testNewerSchemaIsRefused() throws {
        let store = CullStore(fileURL: folder.appendingPathComponent("marks.json"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"schemaVersion":99,"marks":{}}"#.utf8).write(to: store.fileURL)
        XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? CullStoreError, .newerSchema(found: 99)) }
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}

// MARK: - View model

@MainActor
final class CullingViewModelTests: XCTestCase {
    private var base: URL!
    private var photos: URL!
    private var store: CullStore!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomCulling-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg", "c.jpg", "d.jpg"] {
            try Data(name.utf8).write(to: photos.appendingPathComponent(name))
        }
        store = CullStore(appRoot: base.appendingPathComponent("AppSupport", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

    /// One app launch: restore (which loads marks), then open the folder.
    private func launch() async throws -> DarkroomViewModel {
        let vm = DarkroomViewModel(
            service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
            strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
            recovery: SessionRecoveryService(layout: RoundTripLayout(root: base.appendingPathComponent("AppSupport"))),
            cullStore: store
        )
        await vm.restoreSessions()
        await vm.open(folder: photos)
        return vm
    }

    private func names(_ urls: [URL]) -> [String] { urls.map(\.lastPathComponent) }

    func testMarkingKeepRejectAndClearUpdatesProgress() async throws {
        let vm = try await launch()
        XCTAssertEqual(vm.cullProgress, CullProgress(images: vm.images, marks: [:]))
        XCTAssertEqual(vm.strings.progressLine(vm.cullProgress), "Rated 0/4 · keep 0 · alternate 0 · reject 0 · undecided 4")

        vm.selection = vm.images[0]
        vm.setMark(.keep)                                    // P
        vm.selection = vm.images[1]
        vm.setMark(.reject)                                  // X
        vm.selection = vm.images[2]
        vm.setMark(.keep)
        vm.setMark(nil)                                      // U clears
        XCTAssertNil(vm.selectedMark)

        XCTAssertEqual(vm.mark(of: vm.images[0]), .keep)
        XCTAssertEqual(vm.mark(of: vm.images[1]), .reject)
        XCTAssertEqual(vm.strings.progressLine(vm.cullProgress), "Rated 2/4 · keep 1 · alternate 0 · reject 1 · undecided 2")
    }

    func testMarkWithoutSelectionDoesNothing() async throws {
        let vm = try await launch()
        vm.selection = nil
        vm.setMark(.keep)
        await vm.waitForPendingCullSaves()
        XCTAssertTrue(vm.marks.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    func testFilmstripFilterAndSelectionStaysVisible() async throws {
        let vm = try await launch()
        vm.selection = vm.images[0]; vm.setMark(.keep)
        vm.selection = vm.images[1]; vm.setMark(.reject)
        vm.selection = vm.images[3]; vm.setMark(.keep)

        XCTAssertEqual(names(vm.visibleImages), ["a.jpg", "b.jpg", "c.jpg", "d.jpg"])
        vm.selection = vm.images[1] // b is rejected
        vm.filter = .keep
        XCTAssertEqual(names(vm.visibleImages), ["a.jpg", "d.jpg"])
        XCTAssertEqual(vm.selection?.lastPathComponent, "a.jpg", "a hidden selection moves to the first visible photo")
        vm.filter = .reject
        XCTAssertEqual(names(vm.visibleImages), ["b.jpg"])
        XCTAssertEqual(vm.selection?.lastPathComponent, "b.jpg")
        vm.filter = .all
        XCTAssertEqual(vm.visibleImages.count, 4)
        XCTAssertEqual(vm.selection?.lastPathComponent, "b.jpg", "a visible selection is kept")
    }

    func testMarksPersistByPersistencePathAndSurviveRestart() async throws {
        let first = try await launch()
        first.selection = first.images[0]; first.setMark(.keep)
        first.selection = first.images[2]; first.setMark(.reject)
        first.selection = first.images[3]; first.setMark(.keep)
        first.setMark(nil)
        await first.waitForPendingCullSaves()

        XCTAssertEqual(try store.load(), [
            CullKey.of(photos.appendingPathComponent("a.jpg")): .keep,
            CullKey.of(photos.appendingPathComponent("c.jpg")): .reject
        ])

        let second = try await launch() // simulated relaunch: new view model, same storage
        XCTAssertEqual(second.marks, first.marks)
        XCTAssertEqual(second.strings.progressLine(second.cullProgress), "Rated 2/4 · keep 1 · alternate 0 · reject 1 · undecided 2")
        second.filter = .reject
        XCTAssertEqual(names(second.visibleImages), ["c.jpg"])
    }

    func testRapidMarksAreSavedInOrder() async throws {
        let vm = try await launch()
        vm.selection = vm.images[0]
        for mark in [CullMark.keep, .reject, .keep, .reject, .keep] { vm.setMark(mark) }
        await vm.waitForPendingCullSaves()
        XCTAssertEqual(try store.load(), [CullKey.of(vm.images[0]): .keep], "the last mark wins on disk")
    }

    func testDamagedMarksFileIsReportedBackedUpAndNeverOverwritten() async throws {
        try FileManager.default.createDirectory(at: store.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data("not json".utf8)
        try damaged.write(to: store.fileURL)

        let vm = try await launch()
        let notice = try XCTUnwrap(vm.statusLines.notice)
        XCTAssertTrue(notice.hasPrefix("Culling marks not loaded, new marks are not saved: "), notice)
        XCTAssertTrue(notice.contains("marks.corrupt-"))

        vm.selection = vm.images[0]
        vm.setMark(.keep)
        await vm.waitForPendingCullSaves()
        XCTAssertEqual(vm.selectedMark, .keep, "marking still works in memory")
        XCTAssertEqual(try Data(contentsOf: store.fileURL), damaged, "the damaged file must not be overwritten")
        let backups = try FileManager.default.contentsOfDirectory(atPath: store.fileURL.deletingLastPathComponent().path)
            .filter { $0.hasPrefix("marks.corrupt-") }
        XCTAssertEqual(backups.count, 1)
    }
}
