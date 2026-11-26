import CoreGraphics
import Foundation

/// Two rendering looks, written from scratch for this app.
///
/// - Leica: warm, soft micro-contrast, rolled-off highlights, slightly muted colour,
///   pronounced vignette.
/// - Zeiss: neutral-cool, crisp contrast and clarity, clean colour, light vignette.
///
/// These are Core Image approximations meant as previews and quick exports, not
/// replicas of any camera maker's processing or of a RAW developer's presets.
public enum LookStyle: String, CaseIterable, Codable, Equatable, Sendable {
    case leica
    case zeiss

    /// Used in exported file names: `<stem>_leica.jpg`.
    public var fileSuffix: String { rawValue }
}

/// One Core Image operation with its parameters. Pure description; `LookRenderer` applies it.
public enum FilterStep: Equatable, Sendable {
    /// `CIExposureAdjust`, EV.
    case exposure(ev: Double)
    /// `CITemperatureAndTint`: neutral 6500 K re-targeted to `kelvin`; above 6500 K warms.
    case temperature(kelvin: Double)
    /// `CIColorControls`.
    case colorControls(saturation: Double, contrast: Double, brightness: Double)
    /// `CIVibrance`, −1…1.
    case vibrance(amount: Double)
    /// `CIToneCurve`, five points from shadows to highlights.
    case toneCurve([CGPoint])
    /// `CIUnsharpMask`.
    case sharpen(radius: Double, intensity: Double)
    /// `CIVignette`.
    case vignette(intensity: Double, radius: Double)
}

/// The numbers behind a look. Every field has an identity value (no change).
public struct LookParameters: Equatable, Sendable {
    public var exposure: Double
    public var temperature: Double
    public var saturation: Double
    public var contrast: Double
    public var vibrance: Double
    /// Output values of the tone curve at inputs 0, 0.25, 0.5, 0.75, 1.
    public var curve: [Double]
    public var sharpenRadius: Double
    public var sharpenIntensity: Double
    public var vignetteIntensity: Double
    public var vignetteRadius: Double

    public static let curveInputs: [Double] = [0, 0.25, 0.5, 0.75, 1]
    public static let neutralKelvin = 6500.0

    public static let identity = LookParameters(
        exposure: 0, temperature: neutralKelvin, saturation: 1, contrast: 1, vibrance: 0,
        curve: curveInputs, sharpenRadius: 2.5, sharpenIntensity: 0, vignetteIntensity: 0, vignetteRadius: 1.5
    )

    /// Full-strength parameters of each look.
    public static func base(_ style: LookStyle) -> LookParameters {
        switch style {
        case .leica:
            LookParameters(
                exposure: 0.05, temperature: 7100, saturation: 0.9, contrast: 1.04, vibrance: 0.12,
                // Dense blacks, gentle mid lift, highlights rolled off below pure white.
                curve: [0.0, 0.21, 0.51, 0.77, 0.96],
                sharpenRadius: 2.0, sharpenIntensity: 0.15, vignetteIntensity: 0.45, vignetteRadius: 1.6
            )
        case .zeiss:
            LookParameters(
                exposure: 0.0, temperature: 6200, saturation: 1.03, contrast: 1.12, vibrance: 0.08,
                // Crisper S-curve, full highlight range.
                curve: [0.0, 0.2, 0.5, 0.81, 1.0],
                sharpenRadius: 2.5, sharpenIntensity: 0.5, vignetteIntensity: 0.15, vignetteRadius: 1.8
            )
        }
    }

    /// Linear blend from identity (0) to the full look (1); `strength` is clamped to 0…1.
    public static func blended(_ style: LookStyle, strength: Double) -> LookParameters {
        let t = strength.isFinite ? min(max(strength, 0), 1) : 0
        let a = identity, b = base(style)
        func mix(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
        return LookParameters(
            exposure: mix(a.exposure, b.exposure), temperature: mix(a.temperature, b.temperature),
            saturation: mix(a.saturation, b.saturation), contrast: mix(a.contrast, b.contrast),
            vibrance: mix(a.vibrance, b.vibrance), curve: zip(a.curve, b.curve).map(mix),
            sharpenRadius: mix(a.sharpenRadius, b.sharpenRadius), sharpenIntensity: mix(a.sharpenIntensity, b.sharpenIntensity),
            vignetteIntensity: mix(a.vignetteIntensity, b.vignetteIntensity), vignetteRadius: mix(a.vignetteRadius, b.vignetteRadius)
        )
    }

    /// True when every value is in a safe range and the curve is non-decreasing within 0…1.
    public var isValid: Bool {
        let values = [exposure, temperature, saturation, contrast, vibrance, sharpenRadius, sharpenIntensity,
                      vignetteIntensity, vignetteRadius] + curve
        guard values.allSatisfy(\.isFinite), curve.count == Self.curveInputs.count else { return false }
        return (-1...1).contains(exposure) && (4000...9000).contains(temperature)
            && (0...2).contains(saturation) && (0.5...1.5).contains(contrast) && (-1...1).contains(vibrance)
            && curve.allSatisfy { (0...1).contains($0) } && zip(curve, curve.dropFirst()).allSatisfy { $0 <= $1 }
            && (0...10).contains(sharpenRadius) && (0...2).contains(sharpenIntensity)
            && (0...1).contains(vignetteIntensity) && (0...3).contains(vignetteRadius)
    }
}

/// Pure: look → ordered filter chain. Steps that would not change anything are omitted.
public enum LookPipeline {
    public static let defaultStrength = 1.0

    public static func steps(for style: LookStyle, strength: Double = defaultStrength) -> [FilterStep] {
        steps(for: LookParameters.blended(style, strength: strength))
    }

    /// Order: exposure → white balance → colour → tone curve → sharpening → vignette.
    public static func steps(for p: LookParameters) -> [FilterStep] {
        let identity = LookParameters.identity
        var steps: [FilterStep] = []
        if p.exposure != identity.exposure { steps.append(.exposure(ev: p.exposure)) }
        if p.temperature != identity.temperature { steps.append(.temperature(kelvin: p.temperature)) }
        if p.saturation != identity.saturation || p.contrast != identity.contrast {
            steps.append(.colorControls(saturation: p.saturation, contrast: p.contrast, brightness: 0))
        }
        if p.vibrance != identity.vibrance { steps.append(.vibrance(amount: p.vibrance)) }
        if p.curve != identity.curve {
            steps.append(.toneCurve(zip(LookParameters.curveInputs, p.curve).map { CGPoint(x: $0, y: $1) }))
        }
        if p.sharpenIntensity > 0 { steps.append(.sharpen(radius: p.sharpenRadius, intensity: p.sharpenIntensity)) }
        if p.vignetteIntensity > 0 { steps.append(.vignette(intensity: p.vignetteIntensity, radius: p.vignetteRadius)) }
        return steps
    }
}
