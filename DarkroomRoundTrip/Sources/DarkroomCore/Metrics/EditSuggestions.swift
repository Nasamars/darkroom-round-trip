import Foundation

/// A hint derived from metrics. Hints never change a photo's culling mark.
public enum EditSuggestion: Equatable, Sendable {
    /// Blown highlights: pull highlights down. `fraction` of pixels clipped.
    case recoverHighlights(fraction: Double)
    /// Tilted horizon: rotate by `degrees` in `direction` to level it.
    case straighten(degrees: Double, direction: RotationDirection)
    /// Too soft: consider rejecting. `sharpness` is the measured value.
    case rejectCandidate(sharpness: Double)

    public enum RotationDirection: String, Equatable, Sendable {
        case clockwise, counterclockwise
    }
}

public struct SuggestionThresholds: Equatable, Sendable {
    /// Clipped-pixel fraction from which highlight recovery is suggested.
    public var highlightClipping: Double
    /// Smallest tilt (degrees) worth correcting.
    public var minimumTilt: Double
    /// Larger tilts are treated as intentional or unreliable and not suggested.
    public var maximumTilt: Double
    /// Sharpness below this suggests a reject candidate.
    public var minimumSharpness: Double

    public init(highlightClipping: Double, minimumTilt: Double, maximumTilt: Double, minimumSharpness: Double) {
        self.highlightClipping = highlightClipping
        self.minimumTilt = minimumTilt
        self.maximumTilt = maximumTilt
        self.minimumSharpness = minimumSharpness
    }

    /// Sharpness threshold calibrated on the integration fixtures at the 512 px analysis
    /// size: sharp detail ≈ 0.025, the same blurred by σ = 2 px ≈ 0.00017; 0.002 sits near
    /// the geometric midpoint. Low-texture scenes (clear sky, fog) also score low, so the
    /// result is only a hint. See `MetricsIntegrationTests`.
    public static let standard = SuggestionThresholds(
        highlightClipping: 0.02, minimumTilt: 1.0, maximumTilt: 15.0, minimumSharpness: 0.002
    )
}

/// Pure rules: metrics → suggestions, in a fixed order (highlights, straighten, reject).
public enum SuggestionRules {
    public static func suggestions(for metrics: PhotoMetrics,
                                   thresholds: SuggestionThresholds = .standard) -> [EditSuggestion] {
        var result: [EditSuggestion] = []
        if metrics.highlightClipping >= thresholds.highlightClipping {
            result.append(.recoverHighlights(fraction: metrics.highlightClipping))
        }
        if let tilt = metrics.horizonTilt, tilt.isFinite,
           abs(tilt) >= thresholds.minimumTilt, abs(tilt) <= thresholds.maximumTilt {
            // Horizon rises to the right (positive) → rotate clockwise to level it.
            result.append(.straighten(degrees: abs(tilt), direction: tilt > 0 ? .clockwise : .counterclockwise))
        }
        if metrics.sharpness < thresholds.minimumSharpness {
            result.append(.rejectCandidate(sharpness: metrics.sharpness))
        }
        return result
    }
}
