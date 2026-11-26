import CoreGraphics
import Foundation

/// Three per-photo measurements, all taken on the same ≤ 512 px analysis thumbnail.
public struct PhotoMetrics: Equatable, Sendable {
    /// Variance of the 4-neighbour Laplacian of luminance (0…1 scale). Higher = sharper.
    /// Depends on the analysis size, which is fixed, so values are comparable between photos.
    public let sharpness: Double
    /// Fraction of pixels (0…1) with at least one channel at or above `clippingLevel`.
    public let highlightClipping: Double
    /// Horizon tilt in degrees; positive = the horizon rises to the right (as seen).
    /// `nil` when Vision detected no horizon (also the case for a perfectly level one).
    public let horizonTilt: Double?

    public init(sharpness: Double, highlightClipping: Double, horizonTilt: Double?) {
        self.sharpness = sharpness
        self.highlightClipping = highlightClipping
        self.horizonTilt = horizonTilt
    }
}

/// Luminance and clipping flags of an image. Pure value, built once per photo.
public struct PixelSample: Equatable, Sendable {
    /// 8-bit channel value treated as blown out.
    public static let clippingLevel: UInt8 = 250

    public let width: Int
    public let height: Int
    /// Rec. 709 luminance, 0…1, row-major.
    public let luma: [Float]
    /// True where any of R, G, B ≥ `clippingLevel`.
    public let clipped: [Bool]

    public init(width: Int, height: Int, luma: [Float], clipped: [Bool]) {
        precondition(luma.count == width * height && clipped.count == width * height)
        self.width = width
        self.height = height
        self.luma = luma
        self.clipped = clipped
    }

    /// Builds a sample from interleaved RGBA8 bytes.
    public init(width: Int, height: Int, rgba: [UInt8]) {
        var luma = [Float](repeating: 0, count: width * height)
        var clipped = [Bool](repeating: false, count: width * height)
        for index in 0..<(width * height) {
            let r = rgba[index * 4], g = rgba[index * 4 + 1], b = rgba[index * 4 + 2]
            luma[index] = (0.2126 * Float(r) + 0.7152 * Float(g) + 0.0722 * Float(b)) / 255
            clipped[index] = max(r, g, b) >= Self.clippingLevel
        }
        self.init(width: width, height: height, luma: luma, clipped: clipped)
    }

    /// Draws `image` into an sRGB RGBA8 buffer at its own size.
    public init?(image: CGImage) {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.init(width: width, height: height, rgba: bytes)
    }
}

/// Pure metric formulas.
public enum MetricsMath {
    /// Variance of `4·p − (left + right + up + down)` over interior pixels. Flat images give 0.
    public static func sharpness(_ sample: PixelSample) -> Double {
        let w = sample.width, h = sample.height
        guard w >= 3, h >= 3 else { return 0 }
        var sum = 0.0, sumSquares = 0.0
        var count = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                let value = Double(4 * sample.luma[i] - sample.luma[i - 1] - sample.luma[i + 1] - sample.luma[i - w] - sample.luma[i + w])
                sum += value
                sumSquares += value * value
                count += 1
            }
        }
        let mean = sum / count
        return max(sumSquares / count - mean * mean, 0)
    }

    public static func highlightClipping(_ sample: PixelSample) -> Double {
        guard !sample.clipped.isEmpty else { return 0 }
        return Double(sample.clipped.filter { $0 }.count) / Double(sample.clipped.count)
    }

    /// Vision's horizon angle (radians) → our tilt in degrees, positive = rises to the right.
    /// Measured on fixtures: a horizon drawn rising to the right by 5° comes back from
    /// Vision as −5°, so the sign is flipped here.
    public static func degrees(fromVisionAngle radians: Double) -> Double {
        -radians * 180 / .pi
    }
}
