import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Synthetic photos for the metric integration tests, written as real JPEG or PNG files.
enum MetricsFixtures {
    enum Scene {
        /// 16×16 black/white checkerboard on mid-grey: lots of hard edges.
        case sharpDetail
        /// The same detail blurred with a Gaussian of `radius` pixels.
        case blurredDetail(radius: Double)
        /// Mid-grey left half, pure white right half (half the pixels clipped).
        case halfWhite
        /// Soft grey gradient, no clipped pixels.
        case midtones
        /// Sky over ground split by a line rising to the right by `degrees` (CGContext y-up).
        case horizon(degrees: Double)
    }

    static func write(_ scene: Scene, to url: URL, type: UTType = .png, size: Int = 512) throws {
        let image = try XCTUnwrap(render(scene, size: size))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private static func render(_ scene: Scene, size: Int) -> CGImage? {
        switch scene {
        case .sharpDetail:
            return draw(size) { context, s in checkerboard(context, s) }
        case let .blurredDetail(radius):
            guard let sharp = draw(size, { context, s in checkerboard(context, s) }) else { return nil }
            let input = CIImage(cgImage: sharp).clampedToExtent()
            let blurred = input.applyingGaussianBlur(sigma: radius).cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
            return CIContext().createCGImage(blurred, from: blurred.extent, format: .RGBA8,
                                             colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        case .halfWhite:
            return draw(size) { context, s in
                context.setFillColor(gray(0.5)); context.fill(CGRect(x: 0, y: 0, width: s / 2, height: s))
                context.setFillColor(gray(1.0)); context.fill(CGRect(x: s / 2, y: 0, width: s / 2, height: s))
            }
        case .midtones:
            return draw(size) { context, s in
                for column in 0..<Int(s) {
                    context.setFillColor(gray(0.25 + 0.5 * Double(column) / Double(s)))
                    context.fill(CGRect(x: CGFloat(column), y: 0, width: 1, height: s))
                }
            }
        case let .horizon(degrees):
            return draw(size) { context, s in
                context.setFillColor(CGColor(red: 0.45, green: 0.65, blue: 0.95, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: s, height: s))
                let rise = tan(degrees * .pi / 180) * Double(s)
                let mid = Double(s) / 2
                let path = CGMutablePath()
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: 0, y: mid - rise / 2))
                path.addLine(to: CGPoint(x: Double(s), y: mid + rise / 2))
                path.addLine(to: CGPoint(x: Double(s), y: 0))
                path.closeSubpath()
                context.addPath(path)
                context.setFillColor(CGColor(red: 0.25, green: 0.4, blue: 0.2, alpha: 1))
                context.fillPath()
            }
        }
    }

    private static func gray(_ value: Double) -> CGColor { CGColor(red: value, green: value, blue: value, alpha: 1) }

    private static func checkerboard(_ context: CGContext, _ s: CGFloat) {
        context.setFillColor(gray(0.5)); context.fill(CGRect(x: 0, y: 0, width: s, height: s))
        let cell = s / 16
        for row in 0..<16 {
            for column in 0..<16 where (row + column) % 2 == 0 {
                context.setFillColor(gray(row % 2 == 0 ? 0.05 : 0.95))
                context.fill(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell))
            }
        }
    }

    private static func draw(_ size: Int, _ body: (CGContext, CGFloat) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        body(context, CGFloat(size))
        return context.makeImage()
    }
}
