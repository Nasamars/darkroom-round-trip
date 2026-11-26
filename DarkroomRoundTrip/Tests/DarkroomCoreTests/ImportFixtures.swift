import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Synthetic photos for Vision integration tests, written as real JPEGs with EXIF dates.
enum ImportFixtures {
    enum Scene {
        /// Blue sky over green ground with a sun; `variant` shifts brightness and moves the sun slightly.
        case meadow(variant: Int)
        /// Red/yellow checkerboard; `variant` shifts the hue slightly.
        case checkerboard(variant: Int)
        /// Dark diagonal stripes.
        case stripes
    }

    static func write(_ scene: Scene, to url: URL, exifDate: String?, size: Int = 320) throws {
        let image = try XCTUnwrap(render(scene, size: size))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        if let exifDate {
            properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: exifDate]
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private static func render(_ scene: Scene, size: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let s = CGFloat(size)
        switch scene {
        case let .meadow(variant):
            let shift = CGFloat(variant) * 0.04
            context.setFillColor(CGColor(red: 0.35 + shift, green: 0.6 + shift, blue: 0.95, alpha: 1))
            context.fill(CGRect(x: 0, y: s * 0.4, width: s, height: s * 0.6))
            context.setFillColor(CGColor(red: 0.2, green: 0.55 + shift, blue: 0.2, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: s, height: s * 0.4))
            context.setFillColor(CGColor(red: 1, green: 0.9, blue: 0.3, alpha: 1))
            context.fillEllipse(in: CGRect(x: s * (0.7 + shift), y: s * 0.72, width: s * 0.14, height: s * 0.14))
        case let .checkerboard(variant):
            let cell = s / 8
            for row in 0..<8 {
                for column in 0..<8 {
                    let even = (row + column) % 2 == 0
                    context.setFillColor(even
                        ? CGColor(red: 0.9, green: 0.15 + CGFloat(variant) * 0.03, blue: 0.1, alpha: 1)
                        : CGColor(red: 0.95, green: 0.85, blue: 0.1, alpha: 1))
                    context.fill(CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell))
                }
            }
        case .stripes:
            context.setFillColor(CGColor(red: 0.05, green: 0.05, blue: 0.1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: s, height: s))
            context.setStrokeColor(CGColor(red: 0.8, green: 0.8, blue: 0.85, alpha: 1))
            context.setLineWidth(s / 40)
            for offset in stride(from: -s, through: s, by: s / 10) {
                context.move(to: CGPoint(x: offset, y: 0))
                context.addLine(to: CGPoint(x: offset + s, y: s))
            }
            context.strokePath()
        }
        return context.makeImage()
    }
}
