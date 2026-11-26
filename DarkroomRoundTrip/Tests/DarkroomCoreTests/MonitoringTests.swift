import Foundation
import RoundTripKit
import UniformTypeIdentifiers
import XCTest
@testable import DarkroomCore

/// Manually driven signal source.
final class FakeSignalSource: ChangeSignalSource, @unchecked Sendable {
    let events: AsyncStream<[String]>
    private let continuation: AsyncStream<[String]>.Continuation
    let failsToStart: Bool
    private(set) var started = false
    private(set) var stopped = false

    init(failsToStart: Bool = false) {
        self.failsToStart = failsToStart
        (events, continuation) = AsyncStream.makeStream(of: [String].self)
    }

    func start() throws {
        if failsToStart { throw DirectoryWatcherError.cannotStartStream }
        started = true
    }

    func stop() {
        stopped = true
        continuation.finish()
    }

    func send(_ paths: [String]) { continuation.yield(paths) }
}

/// Polls a condition on the main actor until it holds or the timeout passes.
@MainActor
func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}

final class MonitorScheduleTests: XCTestCase {
    func testDelayPrefersSignalThenFollowUpThenFallback() {
        XCTAssertEqual(MonitorSchedule.nextDelay(needsFollowUp: true, signalPending: true), 0)
        XCTAssertEqual(MonitorSchedule.nextDelay(needsFollowUp: true, signalPending: false), StabilityWindow.defaultWindow)
        XCTAssertEqual(MonitorSchedule.nextDelay(needsFollowUp: false, signalPending: false), MonitorSchedule.fallbackInterval)
        XCTAssertGreaterThan(MonitorSchedule.fallbackInterval, StabilityWindow.defaultWindow * 4, "fallback must be low-frequency")
    }

    func testFollowUpOnlyWhileTheFileMayStillSettle() {
        let fp = fingerprint("x")
        XCTAssertTrue(MonitorSchedule.needsFollowUp(.changing))
        XCTAssertTrue(MonitorSchedule.needsFollowUp(.awaitingStability(remaining: 0.2)))
        XCTAssertTrue(MonitorSchedule.needsFollowUp(.missing))
        XCTAssertFalse(MonitorSchedule.needsFollowUp(.unchanged))
        XCTAssertFalse(MonitorSchedule.needsFollowUp(.reclaimable(fp)))
    }
}

@MainActor
final class SignalDrivenMonitoringTests: XCTestCase {
    private var folder: URL!
    private var source: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomSignal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        source = folder.appendingPathComponent("DSC0001.jpg").standardizedFileURL
        try Data("x".utf8).write(to: source)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func checkedOut(_ fake: FakeCheckout, signals: FakeSignalSource) async throws -> DarkroomViewModel {
        let vm = DarkroomViewModel(service: fake, strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
                                   signalSource: signals)
        await vm.open(folder: folder)
        await vm.checkOut()
        return vm
    }

    func testOnlySignalsUnderATrackedSessionWakeTheSampler() async throws {
        let created = makeCreatedSession(source: source, root: folder)
        let fake = FakeCheckout(result: .success(created))
        fake.scriptedFingerprints = [fingerprint("baseline")] // unchanged copy: no follow-up
        let signals = FakeSignalSource()
        let vm = try await checkedOut(fake, signals: signals)

        vm.startMonitoring(window: 0.5, fallback: 60)
        defer { vm.stopMonitoring() }
        XCTAssertTrue(signals.started)
        XCTAssertTrue(vm.isSignalActive)
        let initialRound = await waitUntil { fake.sampleCount == 1 }
        XCTAssertTrue(initialRound)

        signals.send([folder.appendingPathComponent("unrelated.jpg").path, created.session.photoDirectory.path])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(fake.sampleCount, 1, "changes outside the session directory must not wake the sampler")

        signals.send([created.workingCopyURL.path])
        let woke = await waitUntil { fake.sampleCount == 2 }
        XCTAssertTrue(woke, "a change inside the session directory wakes the sampler at once")
    }

    func testSignalThenFollowUpAfterWindowReclaimsWithoutFurtherSignals() async throws {
        let created = makeCreatedSession(source: source, root: folder)
        let edited = fingerprint("edited")
        let fake = FakeCheckout(result: .success(created))
        fake.scriptedFingerprints = [fingerprint("baseline"), edited]
        fake.reclaimResult = .success(reclaimed(created, edited: edited, at: verifiedAt))
        let signals = FakeSignalSource()
        let vm = try await checkedOut(fake, signals: signals)

        vm.startMonitoring(window: 0.5, fallback: 60)
        defer { vm.stopMonitoring() }
        _ = await waitUntil { fake.sampleCount == 1 }

        signals.send([created.workingCopyURL.path]) // the editor saved
        let reclaimedEdit = await waitUntil(timeout: 3) { vm.canCompare }

        XCTAssertTrue(reclaimedEdit, "follow-up sample one window later must let ReclaimEvaluator accept the edit")
        XCTAssertEqual(fake.reclaimCalls, 1)
        XCTAssertGreaterThanOrEqual(fake.sampleCount, 3)
    }

    func testFallbackPollingRunsWhenSignalSourceFails() async throws {
        let fake = FakeCheckout(result: .success(makeCreatedSession(source: source, root: folder)))
        fake.scriptedFingerprints = [fingerprint("baseline")]
        let vm = try await checkedOut(fake, signals: FakeSignalSource(failsToStart: true))

        vm.startMonitoring(window: 0.5, fallback: 0.2)
        defer { vm.stopMonitoring() }

        XCTAssertFalse(vm.isSignalActive)
        let polled = await waitUntil { fake.sampleCount >= 3 }
        XCTAssertTrue(polled, "fallback polling alone keeps sampling")
    }

    func testStopMonitoringStopsSignalSourceAndSampling() async throws {
        let fake = FakeCheckout(result: .success(makeCreatedSession(source: source, root: folder)))
        fake.scriptedFingerprints = [fingerprint("baseline")]
        let signals = FakeSignalSource()
        let vm = try await checkedOut(fake, signals: signals)
        vm.startMonitoring(window: 0.5, fallback: 0.1)
        _ = await waitUntil { fake.sampleCount >= 1 }

        vm.stopMonitoring()
        let countAtStop = fake.sampleCount
        try await Task.sleep(nanoseconds: 400_000_000)

        XCTAssertTrue(signals.stopped)
        XCTAssertFalse(vm.isSignalActive)
        XCTAssertLessThanOrEqual(fake.sampleCount, countAtStop + 1, "at most an in-flight round may finish")
    }
}

/// Real FSEvents + real RoundTripKit: an editor save is reclaimed because of the signal,
/// with fallback polling set far beyond the test's timeout.
@MainActor
final class RealSignalEndToEndTests: XCTestCase {
    func testRealSaveIsReclaimedViaFSEventsSignal() async throws {
        if ProcessInfo.processInfo.environment["RTK_SKIP_FSEVENTS"] == "1" {
            throw XCTSkip("FSEvents integration tests skipped by RTK_SKIP_FSEVENTS=1")
        }
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DarkroomFSEvents-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        let source = photos.appendingPathComponent("DSC0001.jpg")
        try EndToEndSmokeTests.writeImage(to: source, type: .jpeg, seed: 7)
        let originalBefore = try FileFingerprinter.fingerprint(of: source)

        let layout = RoundTripLayout(root: base.appendingPathComponent("AppSupport", isDirectory: true))
        try FileManager.default.createDirectory(at: layout.roundTripDirectory, withIntermediateDirectories: true)
        let watcher = DirectoryWatcher(directories: [layout.roundTripDirectory], latency: 0.05)
        let service = RoundTripCheckoutService(
            layout: layout, launcher: RecordingLauncher(),
            resolveEditor: { _ in URL(fileURLWithPath: "/Applications/Preview.app") }
        )
        let vm = DarkroomViewModel(service: service, strings: StatusStrings(bundle: try lprojBundle("en"), timeZone: utc),
                                   signalSource: watcher)
        await vm.open(folder: photos)
        await vm.checkOut()
        let copy = try XCTUnwrap(vm.selectedSession?.workingCopyURL)

        vm.startMonitoring(window: StabilityWindow.defaultWindow, fallback: 600)
        defer { vm.stopMonitoring() }
        XCTAssertTrue(vm.isSignalActive)
        try await Task.sleep(nanoseconds: 300_000_000) // initial round done, now waiting 600 s

        try EndToEndSmokeTests.reencodeEdited(copy) // the "editor" saves (atomic replace)
        let reclaimedEdit = await waitUntil(timeout: 5) { vm.canCompare }

        XCTAssertTrue(reclaimedEdit, "the FSEvents signal (not the 600 s fallback) must trigger the reclaim")
        let manifest = try SessionManifestStore.read(from: try XCTUnwrap(vm.selectedSession?.session.directory))
        XCTAssertEqual(manifest.editRevision, 1)
        XCTAssertEqual(manifest.revisions.first?.fingerprint, try FileFingerprinter.fingerprint(of: copy))
        XCTAssertEqual(try FileFingerprinter.fingerprint(of: source), originalBefore)
    }
}
