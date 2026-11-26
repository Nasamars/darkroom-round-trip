import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

final class FourStateModelTests: XCTestCase {
    private let photos = ["a", "b", "c", "d", "e"].map { URL(fileURLWithPath: "/p/\($0).jpg") }

    func testFourStateCountsAndRated() {
        let marks: [String: CullMark] = ["/p/a.jpg": .keep, "/p/b.jpg": .alternate, "/p/c.jpg": .alternate,
                                         "/p/d.jpg": .reject, "/other/z.jpg": .keep]
        let progress = CullProgress(images: photos, marks: marks)

        XCTAssertEqual([progress.kept, progress.alternates, progress.rejected, progress.undecided], [1, 2, 1, 1])
        XCTAssertEqual(progress.rated, 4)
        XCTAssertEqual(progress.total, 5)
        XCTAssertEqual(progress.kept + progress.alternates + progress.rejected + progress.undecided, progress.total)
        XCTAssertEqual(CullFilter.allCases.map(progress.count(for:)), [5, 1, 2, 1, 1])
    }

    func testEachFilterMatchesExactlyItsState() {
        let states: [CullMark?] = [.keep, .alternate, .reject, nil]
        XCTAssertEqual(states.map(CullFilter.all.includes), [true, true, true, true])
        XCTAssertEqual(states.map(CullFilter.keep.includes), [true, false, false, false])
        XCTAssertEqual(states.map(CullFilter.alternate.includes), [false, true, false, false])
        XCTAssertEqual(states.map(CullFilter.reject.includes), [false, false, true, false])
        XCTAssertEqual(states.map(CullFilter.undecided.includes), [false, false, false, true])
    }

    func testFourStateTextInEnglishAndChinese() throws {
        let progress = CullProgress(images: photos, marks: ["/p/a.jpg": .keep, "/p/b.jpg": .alternate, "/p/c.jpg": .reject])
        let en = StatusStrings(bundle: try lprojBundle("en"))
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"))
        XCTAssertEqual(en.progressLine(progress), "Rated 3/5 · keep 1 · alternate 1 · reject 1 · undecided 2")
        XCTAssertEqual(zh.progressLine(progress), "已评 3/5 · 保留 1 · 备选 1 · 淘汰 1 · 未定 2")
        XCTAssertEqual([CullMark.keep, .alternate, .reject, nil].map(en.markTitle), ["Keep", "Alternate", "Reject", "Undecided"])
        XCTAssertEqual([CullMark.keep, .alternate, .reject, nil].map(zh.markTitle), ["保留", "备选", "淘汰", "未定"])
        XCTAssertEqual(zh.filterTitle(.alternate, count: 1), "备选 1")
        XCTAssertEqual(en.filterTitle(.undecided, count: 2), "Undecided 2")
    }
}

final class FourStateStoreTests: XCTestCase {
    private var folder: URL!
    private var store: CullStore!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomCull4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = CullStore(fileURL: folder.appendingPathComponent("marks.json"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testAlternateRoundTripsAndFileIsSchemaTwo() throws {
        try store.save(["/p/a.jpg": .keep, "/p/b.jpg": .alternate, "/p/c.jpg": .reject])

        XCTAssertEqual(try store.load(), ["/p/a.jpg": .keep, "/p/b.jpg": .alternate, "/p/c.jpg": .reject])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 2)
        XCTAssertEqual((object["marks"] as? [String: String])?["/p/b.jpg"], "alternate")
    }

    func testSchemaOneFileFromTheThreeStateBuildStillLoads() throws {
        try Data(#"{"schemaVersion":1,"marks":{"/p/a.jpg":"keep","/p/b.jpg":"reject"}}"#.utf8).write(to: store.fileURL)
        XCTAssertEqual(try store.load(), ["/p/a.jpg": .keep, "/p/b.jpg": .reject])
    }
}

@MainActor
final class FourStateViewModelTests: XCTestCase {
    private var base: URL!
    private var photos: URL!
    private var store: CullStore!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomCull4VM-\(UUID().uuidString)", isDirectory: true)
        photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg", "c.jpg", "d.jpg", "e.jpg"] {
            try Data(name.utf8).write(to: photos.appendingPathComponent(name))
        }
        store = CullStore(appRoot: base.appendingPathComponent("AppSupport", isDirectory: true))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: base)
    }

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

    /// Marks the photos by name: P / A / X, or U (`nil`).
    private func mark(_ vm: DarkroomViewModel, _ plan: [(String, CullMark?)]) {
        for (name, mark) in plan {
            vm.selection = photos.appendingPathComponent(name).standardizedFileURL
            vm.setMark(mark)
        }
    }

    func testPAXUSetAndClearFourStates() async throws {
        let vm = try await launch()
        mark(vm, [("a.jpg", .keep), ("b.jpg", .alternate), ("c.jpg", .reject), ("d.jpg", .alternate)])
        mark(vm, [("d.jpg", nil)]) // U back to undecided

        XCTAssertEqual(vm.images.map(vm.mark(of:)), [.keep, .alternate, .reject, nil, nil])
        XCTAssertEqual(vm.strings.progressLine(vm.cullProgress), "Rated 3/5 · keep 1 · alternate 1 · reject 1 · undecided 2")

        mark(vm, [("b.jpg", .keep)]) // changing a mark moves the count
        XCTAssertEqual([vm.cullProgress.kept, vm.cullProgress.alternates], [2, 0])
    }

    func testFilterByEachState() async throws {
        let vm = try await launch()
        mark(vm, [("a.jpg", .keep), ("b.jpg", .alternate), ("c.jpg", .reject), ("d.jpg", .alternate)])

        func visible(_ filter: CullFilter) -> [String] {
            vm.filter = filter
            return vm.visibleImages.map(\.lastPathComponent)
        }
        XCTAssertEqual(visible(.keep), ["a.jpg"])
        XCTAssertEqual(visible(.alternate), ["b.jpg", "d.jpg"])
        XCTAssertEqual(visible(.reject), ["c.jpg"])
        XCTAssertEqual(visible(.undecided), ["e.jpg"])
        XCTAssertEqual(vm.selection?.lastPathComponent, "e.jpg", "selection follows into the filtered strip")
        XCTAssertEqual(visible(.all).count, 5)
    }

    func testFourStatesPersistByPersistencePathAcrossRestart() async throws {
        let first = try await launch()
        mark(first, [("a.jpg", .keep), ("b.jpg", .alternate), ("c.jpg", .reject), ("d.jpg", .keep), ("d.jpg", nil)])
        await first.waitForPendingCullSaves()

        let key = { CullKey.of(self.photos.appendingPathComponent($0)) }
        XCTAssertEqual(try store.load(), [key("a.jpg"): .keep, key("b.jpg"): .alternate, key("c.jpg"): .reject])

        let second = try await launch()
        XCTAssertEqual(second.marks, first.marks)
        XCTAssertEqual(second.cullProgress, first.cullProgress)
        second.filter = .alternate
        XCTAssertEqual(second.visibleImages.map(\.lastPathComponent), ["b.jpg"])
    }
}
