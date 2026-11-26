import Foundation
import XCTest
@testable import RoundTripKit

final class ChangeSignalTests: XCTestCase {
    func testMatchesDirectoryAndDescendantsComponentWise() {
        let session = URL(fileURLWithPath: "/Users/demo/RoundTrip/DSC-abc/20261112_a", isDirectory: true)
        XCTAssertTrue(ChangeSignal.matches("/Users/demo/RoundTrip/DSC-abc/20261112_a", directory: session))
        XCTAssertTrue(ChangeSignal.matches("/Users/demo/RoundTrip/DSC-abc/20261112_a/DSC_edit.jpg", directory: session))
        XCTAssertFalse(ChangeSignal.matches("/Users/demo/RoundTrip/DSC-abc/20261112_ab/x.jpg", directory: session))
        XCTAssertFalse(ChangeSignal.matches("/Users/demo/RoundTrip/DSC-abc", directory: session))
        XCTAssertTrue(ChangeSignal.anyMatches(["/elsewhere", "/Users/demo/RoundTrip/DSC-abc/20261112_a/.tmp"], directory: session))
        XCTAssertFalse(ChangeSignal.anyMatches([], directory: session))
    }

    func testPrivateVarFormFromFSEventsMatchesVarURL() {
        let session = URL(fileURLWithPath: "/var/folders/xy/T/rtk/session", isDirectory: true)
        XCTAssertTrue(ChangeSignal.matches("/private/var/folders/xy/T/rtk/session/a.tif", directory: session))
    }
}

/// Real FSEvents on a temporary folder with real file writes.
/// Set `RTK_SKIP_FSEVENTS=1` to skip (cut-order step 3); the decision logic does not depend on these.
final class DirectoryWatcherTests: XCTestCase {
    private var folder: TemporaryFolder!
    private var watcher: DirectoryWatcher!

    override func setUpWithError() throws {
        if ProcessInfo.processInfo.environment["RTK_SKIP_FSEVENTS"] == "1" {
            throw XCTSkip("FSEvents integration tests skipped by RTK_SKIP_FSEVENTS=1")
        }
        folder = try TemporaryFolder("Watcher")
        watcher = DirectoryWatcher(directories: [folder.url], latency: 0.05)
    }

    override func tearDownWithError() throws {
        watcher?.stop()
        watcher = nil
        folder?.remove()
        folder = nil
    }

    /// Starts the watcher, performs `write`, and waits for a batch touching `expected`.
    private func expectSignal(for expected: URL, timeout: TimeInterval = 5, after write: () throws -> Void) async throws {
        try watcher.start()
        try await Task.sleep(nanoseconds: 200_000_000) // let the stream settle
        let received = expectation(description: "FSEvents batch for \(expected.lastPathComponent)")
        let events = watcher.events
        let listener = Task {
            for await batch in events where batch.contains(where: {
                ChangeSignal.matches($0, directory: expected.deletingLastPathComponent())
                    && URL(fileURLWithPath: $0).lastPathComponent == expected.lastPathComponent
            }) {
                received.fulfill()
                return
            }
        }
        try write()
        await fulfillment(of: [received], timeout: timeout)
        listener.cancel()
    }

    func testNewFileProducesSignal() async throws {
        let file = folder.url.appendingPathComponent("new.jpg")
        try await expectSignal(for: file) { try Data("hello".utf8).write(to: file) }
    }

    func testAtomicReplaceProducesSignalForFinalName() async throws {
        let file = folder.url.appendingPathComponent("DSC_edit.tif")
        try Data("v1".utf8).write(to: file)
        try await expectSignal(for: file) { try Data("v2".utf8).write(to: file, options: .atomic) }
    }

    func testInPlaceAppendProducesSignal() async throws {
        let file = folder.url.appendingPathComponent("inplace.png")
        try Data("v1".utf8).write(to: file)
        try await expectSignal(for: file) {
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(" more".utf8))
            try handle.close()
        }
    }

    func testNestedSessionDirectoryIsCovered() async throws {
        let session = folder.url.appendingPathComponent("DSC-abc/20261112_a", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        let file = session.appendingPathComponent("DSC_edit.jpg")
        try await expectSignal(for: file) { try Data("x".utf8).write(to: file) }
    }

    func testStopFinishesStreamAndDeliversNothingAfterwards() async throws {
        try watcher.start()
        XCTAssertTrue(watcher.isRunning)
        let events = watcher.events
        // Collects every path; the loop ends only when the stream finishes.
        // (FSEvents may still report changes from just before start, e.g. the folder's
        // own creation, so only the file written after stop() is checked.)
        let collected = Task { () -> [String] in
            var paths: [String] = []
            for await batch in events { paths += batch }
            return paths
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        watcher.stop()
        XCTAssertFalse(watcher.isRunning)
        try Data("after stop".utf8).write(to: folder.url.appendingPathComponent("late.jpg"))
        try await Task.sleep(nanoseconds: 500_000_000)

        let paths = await collected.value // returns, so the stream finished
        XCTAssertFalse(paths.contains { $0.hasSuffix("/late.jpg") }, "no change after stop() may be delivered")
        watcher.stop() // idempotent
    }
}
