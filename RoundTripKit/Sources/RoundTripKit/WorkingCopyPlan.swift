import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What kind of original a session was created from.
public enum SourceKind: String, Codable, Equatable, Sendable {
    /// Camera RAW: rendered with `CIRAWFilter`.
    case raw
    /// HEIC / HEIF: rendered, because several editors cannot save HEIC back.
    case heic
    /// JPEG, PNG, TIFF: every editor can open and save these, so they are byte-copied.
    case editable
}

public enum TIFFCompression: String, Codable, Equatable, Sendable {
    case lzw

    /// TIFF tag 259 value.
    public var tagValue: Int {
        switch self {
        case .lzw: 5
        }
    }
}

/// How a working copy is produced from its original. Pure mapping, unit-testable.
public enum WorkingCopyPlan: Codable, Equatable, Sendable {
    case byteCopy(fileExtension: String)
    case renderTIFF(bitsPerComponent: Int, compression: TIFFCompression)

    public static let rawExtensions: Set<String> = ["arw", "cr2", "cr3", "nef", "nrw", "dng", "raf", "orf", "rw2"]
    public static let heicExtensions: Set<String> = ["heic", "heif"]
    public static let editableExtensions: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff"]
    /// FINAL_PLAN §5: RAW and HEIC are rendered to 16-bit LZW TIFF.
    public static let renderedTIFF = WorkingCopyPlan.renderTIFF(bitsPerComponent: 16, compression: .lzw)

    public static func sourceKind(for url: URL) -> SourceKind? {
        let ext = url.pathExtension.lowercased()
        if rawExtensions.contains(ext) { return .raw }
        if heicExtensions.contains(ext) { return .heic }
        if editableExtensions.contains(ext) { return .editable }
        return nil
    }

    public static func plan(for kind: SourceKind, sourceExtension: String) -> WorkingCopyPlan {
        switch kind {
        case .raw, .heic: renderedTIFF
        case .editable: .byteCopy(fileExtension: sourceExtension)
        }
    }

    /// Extension of the working copy file.
    public var workingExtension: String {
        switch self {
        case let .byteCopy(fileExtension): fileExtension
        case .renderTIFF: "tif"
        }
    }
}

/// Parameters of one render. The destination is always a temporary file inside the
/// session's staging directory, never next to the original.
public struct RenderRequest: Equatable, Sendable {
    public let source: URL
    public let sourceKind: SourceKind
    public let destination: URL
    public let bitsPerComponent: Int
    public let compression: TIFFCompression

    public init(source: URL, sourceKind: SourceKind, destination: URL, bitsPerComponent: Int, compression: TIFFCompression) {
        self.source = source
        self.sourceKind = sourceKind
        self.destination = destination
        self.bitsPerComponent = bitsPerComponent
        self.compression = compression
    }
}

/// Render pipeline seam: tests inject a fake, production uses ImageIO / Core Image.
public protocol WorkingCopyRendering: Sendable {
    func render(_ request: RenderRequest) throws
}

public enum RenderError: LocalizedError, Equatable {
    case cannotDecode(String)
    case cannotEncode(String)
    case unsupportedBitDepth(Int)

    public var errorDescription: String? {
        switch self {
        case let .cannotDecode(path): "Cannot read the image: \(path)"
        case let .cannotEncode(path): "Cannot write the TIFF working copy: \(path)"
        case let .unsupportedBitDepth(bits): "Unsupported bit depth: \(bits)"
        }
    }
}

/// Production renderer. RAW via `CIRAWFilter` (default settings), HEIC via `CIImage`
/// with the orientation applied to pixels; output is TIFF with orientation 1, the
/// requested bit depth and compression, and an embedded Display P3 profile.
/// Blocking and memory-heavy: call off the main thread.
public struct ImageIOWorkingCopyRenderer: WorkingCopyRendering {
    public init() {}

    public func render(_ request: RenderRequest) throws {
        let format: CIFormat
        switch request.bitsPerComponent {
        case 16: format = .RGBA16
        case 8: format = .RGBA8
        default: throw RenderError.unsupportedBitDepth(request.bitsPerComponent)
        }

        let image: CIImage
        switch request.sourceKind {
        case .raw:
            guard let filter = CIRAWFilter(imageURL: request.source), let output = filter.outputImage else {
                throw RenderError.cannotDecode(request.source.path)
            }
            image = output
        case .heic, .editable:
            guard let decoded = CIImage(contentsOf: request.source, options: [.applyOrientationProperty: true]) else {
                throw RenderError.cannotDecode(request.source.path)
            }
            image = decoded
        }

        // CIRAWFilter can return a filter (and an image) for a file it cannot actually
        // decode; such images have an empty or infinite extent. Treat that as a decode failure.
        let extent = image.extent.integral
        guard !extent.isEmpty, !extent.isInfinite, extent.width >= 1, extent.height >= 1 else {
            throw RenderError.cannotDecode(request.source.path)
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) else {
            throw RenderError.cannotEncode(request.destination.path)
        }
        let context = CIContext(options: [.cacheIntermediates: false])
        guard let rendered = context.createCGImage(image, from: extent, format: format, colorSpace: colorSpace),
              let destination = CGImageDestinationCreateWithURL(
                  request.destination as CFURL, UTType.tiff.identifier as CFString, 1, nil
              ) else {
            throw RenderError.cannotEncode(request.destination.path)
        }
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 1,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFCompression: request.compression.tagValue,
                kCGImagePropertyTIFFOrientation: 1
            ]
        ]
        CGImageDestinationAddImage(destination, rendered, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw RenderError.cannotEncode(request.destination.path)
        }
    }
}
