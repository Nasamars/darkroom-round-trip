import Foundation
import ImageIO

/// One "label — value" line of the inspector's screening section.
public struct InspectorRow: Equatable, Sendable, Identifiable {
    public let label: String
    public let value: String
    public var id: String { label }

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// How a photo is shown after its EXIF orientation is applied.
public enum PhotoShape: String, Equatable, Sendable {
    case landscape, portrait, square

    /// Reads only the image header (size and orientation), never the pixels.
    public static func of(_ url: URL) -> PhotoShape? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return shape(width: width, height: height, exifOrientation: orientation)
    }

    /// EXIF orientations 5–8 swap width and height.
    public static func shape(width: Int, height: Int, exifOrientation: Int) -> PhotoShape {
        let (w, h) = (5...8).contains(exifOrientation) ? (height, width) : (width, height)
        return w == h ? .square : (w > h ? .landscape : .portrait)
    }
}

/// How a suggestion card is coloured: something to do, all fine, or worth a second look.
public enum SuggestionTone: Equatable, Sendable {
    case action, fine, attention
}

extension RequirementSuggestionKind {
    public var tone: SuggestionTone {
        switch self {
        case .evenSkinTone, .gentleSkinSmoothing, .recoverHighlights, .straighten: .action
        case .highlightsFine, .horizonLevel: .fine
        case .checkHorizonManually, .looksSoft: .attention
        }
    }

    /// SF Symbol shown on the card.
    public var symbolName: String {
        switch self {
        case .evenSkinTone: "face.smiling"
        case .gentleSkinSmoothing: "sparkles"
        case .recoverHighlights, .highlightsFine: "sun.max"
        case .straighten, .horizonLevel: "level"
        case .checkHorizonManually: "rotate.right"
        case .looksSoft: "camera.metering.unknown"
        }
    }
}
