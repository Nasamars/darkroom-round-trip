import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// One line the developer may be asked to do. Requirement text only: nothing here edits an image.
public enum RequirementSuggestionKind: String, Codable, CaseIterable, Sendable {
    // Instructions (checked by default).
    case evenSkinTone
    case gentleSkinSmoothing
    case recoverHighlights
    case straighten
    case checkHorizonManually
    // Status notes (shown, never an instruction unless the user ticks them).
    case highlightsFine
    case horizonLevel
    case looksSoft

    public var isInstruction: Bool {
        switch self {
        case .evenSkinTone, .gentleSkinSmoothing, .recoverHighlights, .straighten, .checkHorizonManually: true
        case .highlightsFine, .horizonLevel, .looksSoft: false
        }
    }
}

public struct RequirementSuggestion: Equatable, Sendable, Identifiable {
    public let kind: RequirementSuggestionKind
    /// The requirement as written into the task (Chinese, like the rest of the task files).
    public let text: String

    public var id: String { kind.rawValue }
    /// Instructions start ticked; status notes start unticked.
    public var isCheckedByDefault: Bool { kind.isInstruction }
}

/// Rules from scene, faces and metrics to suggestions, in a fixed order:
/// skin (people only) → highlights → horizon → sharpness. Pure.
public enum RequirementSuggestionRules {
    public static func suggestions(label: SceneLabel?, hasFaces: Bool, metrics: PhotoMetrics?,
                                   thresholds: SuggestionThresholds = .standard) -> [RequirementSuggestion] {
        var result: [RequirementSuggestion] = []
        if hasFaces || label == .people || label == .mixed {
            result.append(.init(kind: .evenSkinTone, text: "均匀肤色：统一脸部、颈部和手部的色调，去掉局部偏红偏黄，保持自然肤色"))
            result.append(.init(kind: .gentleSkinSmoothing,
                                text: "轻度磨皮：只柔化瑕疵和细纹，保留毛孔与皮肤纹理，保持自然肤色，不要磨平"))
        }
        guard let metrics else { return result }
        if metrics.highlightClipping >= thresholds.highlightClipping {
            result.append(highlights(metrics.highlightClipping))
        } else {
            result.append(.init(kind: .highlightsFine, text: "高光基本正常（约 \(percent(metrics.highlightClipping))% 像素溢出）"))
        }
        if let tilt = metrics.horizonTilt, tilt.isFinite, abs(tilt) <= thresholds.maximumTilt {
            if abs(tilt) >= thresholds.minimumTilt {
                result.append(straighten(abs(tilt), tilt > 0 ? .clockwise : .counterclockwise))
            } else {
                result.append(.init(kind: .horizonLevel, text: "水平基本正常（倾斜 \(degrees(abs(tilt)))°）"))
            }
        } else {
            // No horizon found, or a tilt too large to trust: a person has to judge.
            result.append(.init(kind: .checkHorizonManually, text: "没有可靠的水平线，请人工确认水平和方向"))
        }
        if metrics.sharpness < thresholds.minimumSharpness {
            result.append(soft(metrics.sharpness))
        }
        return result
    }

    /// Same rules for items that only carry the older `EditSuggestion` list (no metrics).
    public static func suggestions(label: SceneLabel?, hasFaces: Bool, edits: [EditSuggestion]) -> [RequirementSuggestion] {
        var result = suggestions(label: label, hasFaces: hasFaces, metrics: nil)
        for edit in edits {
            switch edit {
            case let .recoverHighlights(fraction): result.append(highlights(fraction))
            case let .straighten(value, direction): result.append(straighten(value, direction))
            case let .rejectCandidate(sharpness): result.append(soft(sharpness))
            }
        }
        return result
    }

    /// People and mixed scenes → Leica look; landscapes and photos without a category → Zeiss look.
    public static func defaultStyle(for label: SceneLabel?) -> LookStyle {
        switch label {
        case .people, .mixed: .leica
        case .landscape, nil: .zeiss
        }
    }

    private static func highlights(_ fraction: Double) -> RequirementSuggestion {
        .init(kind: .recoverHighlights, text: "压低高光，恢复溢出区域细节（约 \(percent(fraction))% 像素溢出）")
    }

    private static func straighten(_ value: Double, _ direction: EditSuggestion.RotationDirection) -> RequirementSuggestion {
        .init(kind: .straighten, text: "\(direction == .clockwise ? "顺时针" : "逆时针")旋转 \(degrees(value))° 校正水平")
    }

    private static func soft(_ sharpness: Double) -> RequirementSuggestion {
        .init(kind: .looksSoft, text: "画面偏软（锐度 \(String(format: "%.4f", locale: posix, sharpness))），处理前请再确认是否保留")
    }

    private static let posix = Locale(identifier: "en_US_POSIX")
    private static func percent(_ fraction: Double) -> String { String(format: "%.1f", locale: posix, fraction * 100) }
    private static func degrees(_ value: Double) -> String { String(format: "%.1f", locale: posix, value) }
}

/// What the developer gets for one photo: style, then the ticked suggestions, then the user's note.
public struct FinalRequirement: Codable, Equatable, Sendable {
    public let style: LookStyle
    /// True when the style came from the category rule, not from a manual choice.
    public let styleIsDefault: Bool
    /// Ticked suggestions, in rule order.
    public let suggestions: [String]
    public let note: String?

    public init(style: LookStyle, styleIsDefault: Bool, suggestions: [String], note: String?) {
        self.style = style
        self.styleIsDefault = styleIsDefault
        self.suggestions = suggestions
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    /// Merges style + ticked suggestions + note. Unticked suggestions are left out.
    public static func resolve(label: SceneLabel?, suggestions: [RequirementSuggestion],
                               requirement: PhotoRequirement) -> FinalRequirement {
        FinalRequirement(
            style: requirement.style ?? RequirementSuggestionRules.defaultStyle(for: label),
            styleIsDefault: requirement.style == nil,
            suggestions: suggestions.filter { requirement.isChecked($0) }.map(\.text),
            note: requirement.note
        )
    }

    public static func styleName(_ style: LookStyle) -> String {
        switch style {
        case .leica: "莱卡感"
        case .zeiss: "蔡司感"
        }
    }

    /// One line, for `task.json` and the selected lists.
    public var line: String {
        [
            "风格：\(Self.styleName(style))",
            "建议：\(suggestions.isEmpty ? "无" : suggestions.joined(separator: "；"))",
            "我的想法：\(note ?? "无")",
        ].joined(separator: "；")
    }

    /// Several lines, for viewing and copying.
    public var text: String {
        var lines = ["风格：\(Self.styleName(style))\(styleIsDefault ? "（按类别默认）" : "")", "建议："]
        lines += suggestions.isEmpty ? ["（无）"] : suggestions.enumerated().map { "\($0.offset + 1). \($0.element)" }
        lines.append("我的想法：\(note ?? "无")")
        return lines.joined(separator: "\n")
    }
}

/// Puts text on the clipboard ("copy the final requirement").
public protocol ClipboardWriting: Sendable {
    @MainActor func write(_ text: String)
}

#if canImport(AppKit)
public struct SystemClipboard: ClipboardWriting {
    public init() {}
    @MainActor public func write(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
#endif
