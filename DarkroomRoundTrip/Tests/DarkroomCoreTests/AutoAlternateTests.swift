import Foundation
import RoundTripKit
import XCTest
@testable import DarkroomCore

/// Design review item 6: alternates filled in by "keep this one" are real alternates in
/// marks.json, but a stack is decided only after the user has looked at them.
final class AutoAlternateRuleTests: XCTestCase {
    private let a = URL(fileURLWithPath: "/p/a.jpg"), b = URL(fileURLWithPath: "/p/b.jpg"), c = URL(fileURLWithPath: "/p/c.jpg")

    func testUnreviewedAlternatesKeepAStackUndecided() {
        let stack = PhotoStack(id: "s", photos: [a, b, c], dayKeys: [], label: nil, earliest: verifiedAt)
        let before: [String: CullMark] = [CullKey.of(c): .reject]
        let after = PhotoStacking.pick(a, in: stack, marks: before)
        let filled = PhotoStacking.autoFilled(before: before, after: after, in: stack)
        XCTAssertEqual(filled, [CullKey.of(b)], "only the photo that was undecided; the reject and the pick are not")
        XCTAssertTrue(PhotoStacking.isDecided(stack, marks: after))
        XCTAssertFalse(PhotoStacking.isDecided(stack, marks: after, unreviewed: filled))
        XCTAssertEqual(PhotoStacking.progress([stack], marks: after, unreviewed: filled).decidedStacks, 0)
        XCTAssertEqual(PhotoStacking.nextUndecided(after: nil, in: [stack], marks: after, unreviewed: filled)?.id, "s")
        let zh = StatusStrings(bundle: try! lprojBundle("zh-Hans"))
        XCTAssertEqual(zh.stackCardStatus(stack, marks: after, unreviewed: filled), "1 张自动备选待看")
        XCTAssertEqual(zh.stackCardStatus(stack, marks: after), "已完成")
    }

    func testStoreRoundTrip() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomAuto-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = AutoAlternateStore(appRoot: base, clock: { verifiedAt })
        XCTAssertEqual(try store.load(), [])
        try store.save(["/p/b.jpg", "/p/a.jpg"])
        XCTAssertEqual(try store.load(), ["/p/a.jpg", "/p/b.jpg"])
        XCTAssertEqual(store.fileURL.lastPathComponent, "auto-alternates.json")
    }
}

@MainActor
final class AutoAlternateViewModelTests: XCTestCase {
    private struct BurstImporter: PhotoImporting {
        func importPhotos(_ urls: [URL]) -> ImportResult {
            let analyses = urls.map { url in
                PhotoAnalysis(url: url, capture: CaptureTime(date: verifiedAt, dayKey: "2026-10-26", source: .exifOriginal),
                              faceBoxes: [], label: .landscape, feature: [1, 0])
            }
            return ImportResult(days: PhotoGrouping.build(analyses), analyses: Dictionary(uniqueKeysWithValues: analyses.map { ($0.url, $0) }))
        }
    }

    func testHandMarkOrFinishingConfirmsAndTheListSurvivesARelaunch() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomAutoVM-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["a.jpg", "b.jpg", "c.jpg"] { try Data(name.utf8).write(to: photos.appendingPathComponent(name)) }
        let appRoot = base.appendingPathComponent("AppSupport")
        func launch() async throws -> DarkroomViewModel {
            let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                       strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
                                       cullStore: CullStore(appRoot: appRoot), importer: BurstImporter(),
                                       autoAlternateStore: AutoAlternateStore(appRoot: appRoot))
            await vm.restoreSessions()
            await vm.open(folder: photos)
            await vm.waitForImport()
            return vm
        }
        var vm = try await launch()
        let stack = try XCTUnwrap(vm.stacks.first)
        let url = { (name: String) in vm.images.first { $0.lastPathComponent == name }! }
        vm.openStack(stack.id)
        vm.pick(url("a.jpg"))
        XCTAssertEqual(Set(vm.unreviewedAlternates.map { URL(fileURLWithPath: $0).lastPathComponent }), ["b.jpg", "c.jpg"])
        XCTAssertFalse(vm.isDecided(stack))
        vm.markInStack(url("b.jpg"), .alternate)
        XCTAssertFalse(vm.isUnreviewedAlternate(url("b.jpg")), "marked by hand → looked at")
        XCTAssertTrue(vm.isUnreviewedAlternate(url("c.jpg")))
        await vm.waitForPendingCullSaves()
        await vm.waitForPendingTaskStateSaves()

        vm = try await launch()
        XCTAssertEqual(vm.unreviewedAlternates.map { URL(fileURLWithPath: $0).lastPathComponent }, ["c.jpg"], "kept across a relaunch")
        XCTAssertEqual(vm.mark(of: url("c.jpg")), .alternate, "marks.json still holds the alternate")
        vm.openStack(stack.id)
        vm.finishStackAndAdvance()
        XCTAssertTrue(vm.unreviewedAlternates.isEmpty)
        XCTAssertTrue(vm.isDecided(try XCTUnwrap(vm.stacks.first)))
        await vm.waitForPendingTaskStateSaves()
    }
}
