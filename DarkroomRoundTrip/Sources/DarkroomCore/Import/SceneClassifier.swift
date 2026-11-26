import CoreGraphics
import Foundation

/// Rough scene label from detected faces.
public enum SceneLabel: String, Codable, Equatable, Sendable, CaseIterable {
    /// Faces are the subject: portraits, close group shots.
    case people
    /// No meaningful face.
    case landscape
    /// People present but small in a wider scene.
    case mixed
}

/// Pure rules over Vision face rectangles (normalized 0…1 image coordinates).
///
/// 1. Faces smaller than `noiseArea` of the frame are ignored (false positives, far crowds).
/// 2. No remaining face → landscape.
/// 3. The largest face covers at least `portraitArea`, or at least `groupCount` faces
///    remain → people.
/// 4. Otherwise → mixed.
public enum SceneClassifier {
    public static let noiseArea = 0.002
    public static let portraitArea = 0.04
    public static let groupCount = 4

    public static func classify(faceBoxes: [CGRect]) -> SceneLabel {
        let areas = faceBoxes.map(area).filter { $0 >= noiseArea }
        guard let largest = areas.max() else { return .landscape }
        if largest >= portraitArea || areas.count >= groupCount { return .people }
        return .mixed
    }

    /// Area of the part of `box` inside the unit square.
    static func area(_ box: CGRect) -> Double {
        let clipped = box.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isNull else { return 0 }
        return Double(clipped.width * clipped.height)
    }

    /// Group label: the most common photo label; ties prefer people, then mixed, then
    /// landscape. `nil` when no photo in the group has a label (all unreadable).
    public static func majority(_ labels: [SceneLabel?]) -> SceneLabel? {
        let present = labels.compactMap { $0 }
        guard !present.isEmpty else { return nil }
        let order: [SceneLabel] = [.people, .mixed, .landscape]
        return order.max { lhs, rhs in
            let l = present.filter { $0 == lhs }.count, r = present.filter { $0 == rhs }.count
            return l != r ? l < r : order.firstIndex(of: lhs)! > order.firstIndex(of: rhs)!
        }
    }
}
