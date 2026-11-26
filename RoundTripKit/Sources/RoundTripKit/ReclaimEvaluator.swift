import Foundation
import ImageIO

/// One fingerprint observation of the working copy. `fingerprint == nil` means the
/// file did not exist when sampled (for example in the middle of an atomic replace).
public struct FingerprintSample: Equatable, Sendable {
    public let fingerprint: FileFingerprint?
    public let takenAt: Date

    public init(fingerprint: FileFingerprint?, takenAt: Date) {
        self.fingerprint = fingerprint
        self.takenAt = takenAt
    }

    /// Reads a sample from disk. Blocking: call off the main thread.
    public static func take(of url: URL, at date: Date) -> FingerprintSample {
        FingerprintSample(fingerprint: try? FileFingerprinter.fingerprint(of: url), takenAt: date)
    }
}

public enum ReclaimVerdict: Equatable, Sendable {
    /// Content equals the checked-out reference (including timestamp-only touches).
    case unchanged
    /// The latest sample found no file.
    case missing
    /// The two latest samples differ, or there is only one sample of new content.
    case changing
    /// Two latest samples agree, but the content has not been stable for the window yet.
    case awaitingStability(remaining: TimeInterval)
    /// New content, identical in the last two samples, stable for at least the window.
    case reclaimable(FileFingerprint)
}

/// Pure decision of whether an edited working copy can be reclaimed.
///
/// FSEvents (or any other trigger) only tells the caller *when* to take a sample; this
/// function decides from samples alone, so it works with plain polling too.
/// The window is the step-1 constant `StabilityWindow.defaultWindow`.
public enum ReclaimEvaluator {
    /// - Parameters:
    ///   - samples: chronological fingerprint samples of the working copy.
    ///   - reference: content at check-out, or at the last reclaim (`manifest.lastAccepted`).
    public static func evaluate(
        _ samples: [FingerprintSample],
        reference: FileFingerprint,
        window: TimeInterval = StabilityWindow.defaultWindow
    ) -> ReclaimVerdict {
        guard let last = samples.last else { return .unchanged }
        guard let current = last.fingerprint else { return .missing }
        if current.hasSameContent(as: reference) { return .unchanged }
        guard samples.count >= 2, samples[samples.count - 2].fingerprint == current else {
            return .changing
        }
        // The last change happened at the first sample of the trailing run of identical samples.
        var lastChangeAt = last.takenAt
        for sample in samples.reversed() {
            guard sample.fingerprint == current else { break }
            lastChangeAt = sample.takenAt
        }
        let stableFor = last.takenAt.timeIntervalSince(lastChangeAt)
        guard stableFor >= window else { return .awaitingStability(remaining: window - stableFor) }
        return .reclaimable(current)
    }
}

/// Whether ImageIO can read a complete image from a file; guards against registering
/// a file that is complete on disk but not a usable image.
public enum ImageDecodability {
    public static let check: @Sendable (URL) -> Bool = { url in
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 0 && CGImageSourceGetStatus(source) == .statusComplete
    }
}

public enum ReclaimError: LocalizedError, Equatable {
    case notReclaimable(ReclaimVerdict)
    /// The file on disk no longer matches the sample that was judged stable.
    case workingCopyChangedSinceSample
    case notDecodable(String)
    /// The original's content differs from the fingerprint recorded at session creation.
    case sourceChanged(String)
    /// The original cannot be found at its recorded path; it cannot be verified.
    case sourceUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case let .notReclaimable(verdict): "The edit is not ready to reclaim (\(verdict))."
        case .workingCopyChangedSinceSample: "The working copy changed again; waiting for it to settle."
        case let .notDecodable(path): "The edited file is not a readable image: \(path)"
        case let .sourceChanged(path): "The original photo has changed: \(path)"
        case let .sourceUnavailable(path): "The original photo cannot be found to verify it: \(path)"
        }
    }
}

public struct ReclaimResult: Equatable, Sendable {
    public let manifest: SessionManifest
    public let record: RevisionRecord

    /// Public so host apps can build test doubles.
    public init(manifest: SessionManifest, record: RevisionRecord) {
        self.manifest = manifest
        self.record = record
    }
}

/// Registers a stable edit as a new revision in the manifest. Blocking: call off the main thread.
///
/// Order: verdict must be `.reclaimable` → working copy on disk must equal the judged
/// sample → must decode as an image → original verified unchanged → pre-write assertion
/// (quick metadata re-check of both files) → atomic manifest write. Any failed check
/// throws and leaves the manifest untouched.
public struct ReclaimService: Sendable {
    private let clock: @Sendable () -> Date
    private let isDecodable: @Sendable (URL) -> Bool

    public init(
        clock: @escaping @Sendable () -> Date = { Date() },
        isDecodable: @escaping @Sendable (URL) -> Bool = ImageDecodability.check
    ) {
        self.clock = clock
        self.isDecodable = isDecodable
    }

    public func reclaim(
        session: RoundTripSession,
        manifest: SessionManifest,
        samples: [FingerprintSample],
        window: TimeInterval = StabilityWindow.defaultWindow
    ) throws -> ReclaimResult {
        let verdict = ReclaimEvaluator.evaluate(samples, reference: manifest.lastAccepted, window: window)
        guard case let .reclaimable(judged) = verdict else { throw ReclaimError.notReclaimable(verdict) }

        let workingCopy = session.workingCopyURL(named: manifest.workingCopyName)
        let onDisk = try FileFingerprinter.fingerprint(of: workingCopy)
        guard onDisk == judged else { throw ReclaimError.workingCopyChangedSinceSample }
        guard isDecodable(workingCopy) else { throw ReclaimError.notDecodable(workingCopy.path) }

        let source = URL(fileURLWithPath: manifest.sourcePath)
        let sourceMetadata = try verifySourceUnchanged(source, recorded: manifest.sourceFingerprint)
        let now = clock()

        var updated = manifest
        let record = RevisionRecord(
            revision: manifest.editRevision + 1,
            fingerprint: onDisk,
            reclaimedAt: now,
            sourceVerifiedAt: now
        )
        updated.revisions.append(record)
        updated.editRevision = record.revision
        updated.lastAccepted = onDisk
        updated.lastChangeAt = now
        updated.lastSourceCheckAt = now

        // Pre-write assertion: nothing moved underneath us between the checks and the write.
        guard (try? FileFingerprinter.metadata(of: workingCopy)) == onDisk.metadata else {
            throw ReclaimError.workingCopyChangedSinceSample
        }
        guard (try? FileFingerprinter.metadata(of: source)) == sourceMetadata else {
            throw ReclaimError.sourceChanged(source.path)
        }

        try SessionManifestStore.write(updated, to: session.directory)
        return ReclaimResult(manifest: updated, record: record)
    }

    /// Metadata first; hash only when metadata differs. Returns the metadata seen.
    private func verifySourceUnchanged(_ source: URL, recorded: FileFingerprint) throws -> FileMetadata {
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw ReclaimError.sourceUnavailable(source.path)
        }
        let metadata = try FileFingerprinter.metadata(of: source)
        if metadata == recorded.metadata { return metadata }
        guard try FileFingerprinter.fingerprint(of: source).hasSameContent(as: recorded) else {
            throw ReclaimError.sourceChanged(source.path)
        }
        return metadata
    }
}
