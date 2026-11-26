import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import RoundTripKit
import UniformTypeIdentifiers

/// Applies a look's filter chain with Core Image. Reads the original only.
/// Blocking and memory-heavy: call off the main thread.
public struct LookRenderer: Sendable {
    public static let previewMaxPixelSize = 2048

    public init() {}

    /// The original, decoded with orientation applied (RAW through `CIRAWFilter`).
    public func loadImage(_ url: URL) -> CIImage? {
        if let kind = WorkingCopyPlan.sourceKind(for: url), kind == .raw {
            return CIRAWFilter(imageURL: url)?.outputImage
        }
        return CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
    }

    public func apply(_ steps: [FilterStep], to input: CIImage) -> CIImage {
        let extent = input.extent
        var image = input
        for step in steps {
            switch step {
            case let .exposure(ev):
                let filter = CIFilter.exposureAdjust()
                filter.inputImage = image
                filter.ev = Float(ev)
                image = filter.outputImage ?? image
            case let .temperature(kelvin):
                // Treat `kelvin` as the scene's white point and map it to 6500 K: a value
                // above 6500 K warms the image, below cools it. (Measured: the opposite
                // assignment, neutral 6500 → target 7100, cools.)
                let filter = CIFilter.temperatureAndTint()
                filter.inputImage = image
                filter.neutral = CIVector(x: kelvin, y: 0)
                filter.targetNeutral = CIVector(x: LookParameters.neutralKelvin, y: 0)
                image = filter.outputImage ?? image
            case let .colorControls(saturation, contrast, brightness):
                let filter = CIFilter.colorControls()
                filter.inputImage = image
                filter.saturation = Float(saturation)
                filter.contrast = Float(contrast)
                filter.brightness = Float(brightness)
                image = filter.outputImage ?? image
            case let .vibrance(amount):
                let filter = CIFilter.vibrance()
                filter.inputImage = image
                filter.amount = Float(amount)
                image = filter.outputImage ?? image
            case let .toneCurve(points) where points.count == 5:
                let filter = CIFilter.toneCurve()
                filter.inputImage = image
                filter.point0 = points[0]; filter.point1 = points[1]; filter.point2 = points[2]
                filter.point3 = points[3]; filter.point4 = points[4]
                image = filter.outputImage ?? image
            case .toneCurve:
                continue
            case let .sharpen(radius, intensity):
                let filter = CIFilter.unsharpMask()
                filter.inputImage = image.clampedToExtent()
                filter.radius = Float(radius)
                filter.intensity = Float(intensity)
                image = (filter.outputImage ?? image).cropped(to: extent)
            case let .vignette(intensity, radius):
                let filter = CIFilter.vignette()
                filter.inputImage = image
                filter.intensity = Float(intensity)
                filter.radius = Float(radius)
                image = filter.outputImage ?? image
            }
        }
        return image.cropped(to: extent)
    }

    /// Rendered preview no larger than `maxPixelSize` on its long side; `style == nil` = as shot.
    public func renderPreview(_ url: URL, style: LookStyle?, strength: Double = LookPipeline.defaultStrength,
                              maxPixelSize: Int = LookRenderer.previewMaxPixelSize) -> CGImage? {
        guard var image = loadImage(url) else { return nil }
        let longSide = max(image.extent.width, image.extent.height)
        if longSide > CGFloat(maxPixelSize) {
            let scale = CGFloat(maxPixelSize) / longSide
            let filter = CIFilter.lanczosScaleTransform()
            filter.inputImage = image
            filter.scale = Float(scale)
            filter.aspectRatio = 1
            image = filter.outputImage ?? image
        }
        if let style { image = apply(LookPipeline.steps(for: style, strength: strength), to: image) }
        return render(image)
    }

    /// Full-resolution rendering of the original with the look applied.
    public func renderFull(_ url: URL, style: LookStyle, strength: Double = LookPipeline.defaultStrength) -> CGImage? {
        guard let image = loadImage(url) else { return nil }
        return render(apply(LookPipeline.steps(for: style, strength: strength), to: image))
    }

    private func render(_ image: CIImage) -> CGImage? {
        let extent = image.extent.integral
        guard !extent.isEmpty, !extent.isInfinite, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(image, from: extent, format: .RGBA8, colorSpace: space)
    }
}

public protocol RenderedExporting: Sendable {
    /// Writes `<stem>_<style>.jpg` into `folder`; returns its URL. Blocking.
    func export(source: URL, style: LookStyle, to folder: URL) throws -> URL
}

/// Exports a rendered look of the original as JPEG behind RoundTripKit's export guardrail.
///
/// Guardrail (`ExportDestinationPolicy`) → refuse an existing file → render → write a hidden
/// `.rtk-partial` → check it decodes → rename → verify the original is unchanged.
/// Any failure removes the partial file; nothing is written next to the original.
public struct RenderedExportService: RenderedExporting {
    public static let jpegQuality = 0.92

    private let layout: RoundTripLayout
    private let renderer: LookRenderer

    public init(layout: RoundTripLayout, renderer: LookRenderer = LookRenderer()) {
        self.layout = layout
        self.renderer = renderer
    }

    public static func fileName(for source: URL, style: LookStyle) -> String {
        "\(RoundTripLayout.sanitizedStem(source.lastPathComponent))_\(style.fileSuffix).jpg"
    }

    public func export(source: URL, style: LookStyle, to folder: URL) throws -> URL {
        let fileManager = FileManager.default
        let source = source.standardizedFileURL
        let destination = folder.standardizedFileURL.appendingPathComponent(Self.fileName(for: source, style: style))
        // A rendered export has no session; this placeholder path never exists, so the
        // whole app storage is refused as "round-trip storage", not as a session folder.
        let context = ExportContext(
            sourcePaths: [source.path],
            sessionDirectory: layout.roundTripDirectory.appendingPathComponent(".no-session", isDirectory: true).path,
            roundTripDirectory: layout.roundTripDirectory.path
        )
        if case let .failure(rejection) = ExportDestinationPolicy.validate(destination: destination, context: context) {
            throw ExportError.rejected(rejection)
        }
        guard !fileManager.fileExists(atPath: destination.path) else { throw ExportError.destinationExists(destination.path) }
        let sourceBefore = try FileFingerprinter.fingerprint(of: source)
        guard let image = renderer.renderFull(source, style: style) else { throw RenderError.cannotDecode(source.path) }

        let partial = ExportService.partialURL(for: destination)
        try? fileManager.removeItem(at: partial)
        do {
            guard let writer = CGImageDestinationCreateWithURL(partial as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw RenderError.cannotEncode(partial.path)
            }
            CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: Self.jpegQuality] as CFDictionary)
            guard CGImageDestinationFinalize(writer), ImageDecodability.check(partial) else {
                throw RenderError.cannotEncode(partial.path)
            }
            try fileManager.moveItem(at: partial, to: destination)
        } catch {
            try? fileManager.removeItem(at: partial)
            throw error
        }
        guard try FileFingerprinter.fingerprint(of: source) == sourceBefore else {
            throw WorkingCopyError.sourceChangedDuringCopy(source.path)
        }
        return destination
    }
}
