import CoreGraphics
import Foundation
import ImageIO
import Vision

/// What import learns about one photo. The original is only read.
public struct PhotoAnalysis: Equatable, Sendable {
    public let url: URL
    public let capture: CaptureTime
    /// Vision face rectangles, normalized 0…1.
    public let faceBoxes: [CGRect]
    /// `nil` when the image could not be read or analyzed.
    public let label: SceneLabel?
    /// L2-normalized Vision feature print; `nil` when unavailable.
    public let feature: [Float]?
    /// Sharpness, highlight clipping, horizon tilt; `nil` when the image could not be read.
    public let metrics: PhotoMetrics?

    public init(url: URL, capture: CaptureTime, faceBoxes: [CGRect], label: SceneLabel?, feature: [Float]?,
                metrics: PhotoMetrics? = nil) {
        self.url = url
        self.capture = capture
        self.faceBoxes = faceBoxes
        self.label = label
        self.feature = feature
        self.metrics = metrics
    }

    public var suggestions: [EditSuggestion] { metrics.map { SuggestionRules.suggestions(for: $0) } ?? [] }
}

public protocol PhotoAnalyzing: Sendable {
    /// Blocking (decodes and runs Vision); call off the main actor.
    func analyze(_ url: URL) -> PhotoAnalysis
}

/// ImageIO thumbnail (orientation applied) → Vision face rectangles + feature print.
public struct VisionPhotoAnalyzer: PhotoAnalyzing {
    public static let maxPixelSize = 512
    private let timeZone: TimeZone

    public init(timeZone: TimeZone = .current) {
        self.timeZone = timeZone
    }

    public func analyze(_ url: URL) -> PhotoAnalysis {
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        let capture = CaptureDateReader.read(properties: properties, fileURL: url, timeZone: timeZone)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.maxPixelSize
        ]
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return PhotoAnalysis(url: url, capture: capture, faceBoxes: [], label: nil, feature: nil)
        }

        let pixels = PixelSample(image: image)
        let faces = VNDetectFaceRectanglesRequest()
        let featurePrint = VNGenerateImageFeaturePrintRequest()
        let horizon = VNDetectHorizonRequest()
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([faces, featurePrint, horizon])
        } catch {
            return PhotoAnalysis(url: url, capture: capture, faceBoxes: [], label: nil, feature: nil,
                                 metrics: pixels.map { Self.metrics($0, horizonRadians: nil) })
        }
        let boxes = (faces.results ?? []).map(\.boundingBox)
        let vector = featurePrint.results?.first.flatMap(Self.vector(from:)).flatMap(FeatureClustering.normalized)
        let tilt = horizon.results?.first.map { Double($0.angle) }
        return PhotoAnalysis(url: url, capture: capture, faceBoxes: boxes,
                             label: SceneClassifier.classify(faceBoxes: boxes), feature: vector,
                             metrics: pixels.map { Self.metrics($0, horizonRadians: tilt) })
    }

    static func metrics(_ pixels: PixelSample, horizonRadians: Double?) -> PhotoMetrics {
        PhotoMetrics(
            sharpness: MetricsMath.sharpness(pixels),
            highlightClipping: MetricsMath.highlightClipping(pixels),
            horizonTilt: horizonRadians.map(MetricsMath.degrees(fromVisionAngle:))
        )
    }

    /// Raw float values of a feature print (float or double elements).
    static func vector(from observation: VNFeaturePrintObservation) -> [Float]? {
        let data = observation.data
        switch observation.elementType {
        case .float:
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self).prefix(observation.elementCount)) }
        case .double:
            return data.withUnsafeBytes { $0.bindMemory(to: Double.self).prefix(observation.elementCount).map(Float.init) }
        default:
            return nil
        }
    }
}

/// Visually similar photos of one day.
public struct SimilarGroup: Equatable, Sendable, Identifiable {
    /// "<dayKey>#<n>", stable for the same input.
    public let id: String
    /// Ordered by capture time, then file name.
    public let photos: [URL]
    public let label: SceneLabel?
}

public struct ImportedDay: Equatable, Sendable, Identifiable {
    public let dayKey: String
    /// Ordered by their earliest photo.
    public let groups: [SimilarGroup]
    public var id: String { dayKey }
    public var photoCount: Int { groups.reduce(0) { $0 + $1.photos.count } }
}

/// Photos analyzed so far in a running import.
public struct ImportProgress: Equatable, Sendable {
    public let done: Int
    public let total: Int
    public init(done: Int, total: Int) {
        self.done = done
        self.total = total
    }
}

public struct ImportResult: Equatable, Sendable {
    public let days: [ImportedDay]
    public let analyses: [URL: PhotoAnalysis]
    public static let empty = ImportResult(days: [], analyses: [:])
}

/// Pure: capture day → similarity clusters within the day.
public enum PhotoGrouping {
    public static func build(_ analyses: [PhotoAnalysis], threshold: Float = FeatureClustering.defaultThreshold) -> [ImportedDay] {
        let byDay = Dictionary(grouping: analyses, by: \.capture.dayKey)
        return byDay.keys.sorted().map { dayKey in
            let photos = byDay[dayKey, default: []].sorted {
                $0.capture.date != $1.capture.date ? $0.capture.date < $1.capture.date
                    : $0.url.lastPathComponent < $1.url.lastPathComponent
            }
            let clusters = FeatureClustering.cluster(photos.map(\.feature), threshold: threshold)
            let groups = clusters.enumerated().map { index, members in
                SimilarGroup(
                    id: "\(dayKey)#\(index + 1)",
                    photos: members.map { photos[$0].url },
                    label: SceneClassifier.majority(members.map { photos[$0].label })
                )
            }
            return ImportedDay(dayKey: dayKey, groups: groups)
        }
    }
}

public protocol PhotoImporting: Sendable {
    /// Blocking, one photo after another (the reference behaviour).
    func importPhotos(_ urls: [URL]) -> ImportResult
    /// Same result as `importPhotos(_:)`, reporting `(done, total)` after each photo.
    /// Returns `nil` when the calling task was cancelled: a cancelled import produces nothing.
    func importPhotos(_ urls: [URL], progress: @escaping @Sendable (Int, Int) -> Void) async -> ImportResult?
}

extension PhotoImporting {
    /// Importers without their own parallel path (test doubles) run the blocking one.
    public func importPhotos(_ urls: [URL], progress: @escaping @Sendable (Int, Int) -> Void) async -> ImportResult? {
        let result = importPhotos(urls)
        guard !Task.isCancelled else { return nil }
        progress(urls.count, urls.count)
        return result
    }
}

/// Analyzes every photo (read-only), then groups by day and similarity.
public struct PhotoImporter: PhotoImporting {
    private let analyzer: PhotoAnalyzing
    private let threshold: Float

    public init(analyzer: PhotoAnalyzing = VisionPhotoAnalyzer(), threshold: Float = FeatureClustering.defaultThreshold) {
        self.analyzer = analyzer
        self.threshold = threshold
    }

    /// Photos analyzed at the same time: the CPU cores, at most 6 (Vision and ImageIO
    /// decoding use memory per photo, so more does not help).
    public static var defaultConcurrency: Int { max(1, min(ProcessInfo.processInfo.activeProcessorCount, 6)) }

    public func importPhotos(_ urls: [URL]) -> ImportResult {
        var analyses: [PhotoAnalysis] = []
        for url in urls {
            if Task.isCancelled { break }
            analyses.append(autoreleasepool { analyzer.analyze(url) })
        }
        return result(analyses)
    }

    /// Analyzes up to `concurrency` photos at once in a task group. Results are put back in
    /// input order, so grouping and analyses equal the one-by-one import exactly.
    public func importPhotos(_ urls: [URL], progress: @escaping @Sendable (Int, Int) -> Void) async -> ImportResult? {
        await importPhotos(urls, concurrency: Self.defaultConcurrency, progress: progress)
    }

    public func importPhotos(_ urls: [URL], concurrency: Int,
                             progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async -> ImportResult? {
        let analyzer = analyzer
        let width = max(1, concurrency)
        var slots = [PhotoAnalysis?](repeating: nil, count: urls.count)
        var done = 0
        let finished = await withTaskGroup(of: (Int, PhotoAnalysis)?.self, returning: Bool.self) { group in
            var next = 0
            func addNext() {
                guard next < urls.count else { return }
                let index = next, url = urls[index]
                next += 1
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    return (index, autoreleasepool { analyzer.analyze(url) })
                }
            }
            for _ in 0..<min(width, urls.count) { addNext() }
            while let item = await group.next() {
                guard let (index, analysis) = item, !Task.isCancelled else {
                    group.cancelAll()
                    return false
                }
                slots[index] = analysis
                done += 1
                progress(done, urls.count)
                addNext()
            }
            return !Task.isCancelled
        }
        guard finished else { return nil }
        return result(slots.compactMap { $0 })
    }

    private func result(_ analyses: [PhotoAnalysis]) -> ImportResult {
        ImportResult(
            days: PhotoGrouping.build(analyses, threshold: threshold),
            analyses: Dictionary(uniqueKeysWithValues: analyses.map { ($0.url, $0) })
        )
    }
}
