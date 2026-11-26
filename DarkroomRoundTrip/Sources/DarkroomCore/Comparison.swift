import CoreGraphics
import Foundation

/// Before/after comparison state. Pure value; the view only renders `display`.
public struct ComparisonState: Equatable, Sendable {
    public enum Display: Equatable, Sendable {
        /// Normal single preview (comparison off).
        case preview
        /// Original on the left of the divider, edited on the right; `fraction` is the divider position.
        case slider(fraction: Double)
        /// Space held: the original is shown in full.
        case originalOnly
    }

    public private(set) var isActive = false
    /// 0 = divider at the left edge (all edited), 1 = right edge (all original).
    public private(set) var sliderFraction = 0.5
    public private(set) var isSpaceHeld = false

    public init() {}

    public var display: Display {
        guard isActive else { return .preview }
        return isSpaceHeld ? .originalOnly : .slider(fraction: sliderFraction)
    }

    public mutating func activate() { isActive = true }

    public mutating func deactivate() {
        isActive = false
        isSpaceHeld = false
    }

    public mutating func setSlider(_ fraction: Double) {
        guard fraction.isFinite else { return }
        sliderFraction = min(max(fraction, 0), 1)
    }

    /// Ignored while comparison is off, so Space keeps its normal meaning elsewhere.
    public mutating func pressSpace() {
        guard isActive else { return }
        isSpaceHeld = true
    }

    public mutating func releaseSpace() { isSpaceHeld = false }
}

/// Both images are drawn into the same rectangle, so they share size, scale and position.
public enum ComparisonGeometry {
    /// Aspect-fit rectangle of `imageSize` centred in `container`.
    public static func fittedRect(imageSize: CGSize, in container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: (container.width - size.width) / 2, y: (container.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// Divider fraction for a pointer x-coordinate, clamped to the image rectangle.
    public static func fraction(atX x: CGFloat, in rect: CGRect) -> Double {
        guard rect.width > 0 else { return 0.5 }
        return Double(min(max((x - rect.minX) / rect.width, 0), 1))
    }
}
