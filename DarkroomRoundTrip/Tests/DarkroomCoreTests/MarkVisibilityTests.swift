import Foundation
import XCTest
@testable import DarkroomCore

/// Step 33: state → preview badge / thumbnail badge / border / button highlight, one test per state.
final class MarkVisibilityTests: XCTestCase {
    private let zh = StatusStrings(bundle: try! lprojBundle("zh-Hans"))
    private let all: [CullMark?] = [.keep, .alternate, .reject, nil]

    private func highlighted(for current: CullMark?) -> [Bool] {
        all.map { MarkTone.isHighlighted(button: $0, current: current) }
    }

    func testKeep() {
        let tone = MarkTone(.keep)
        XCTAssertEqual(zh.previewBadgeTitle(tone), "保留")
        XCTAssertTrue(tone.showsPreviewBadge)
        XCTAssertTrue(tone.showsThumbnailBadge)
        XCTAssertEqual(tone.badgeGlyph, "checkmark")
        XCTAssertGreaterThanOrEqual(tone.thumbnailBorderWidth, 2.5)
        XCTAssertEqual(highlighted(for: .keep), [true, false, false, false], "only 保留这张 / 保留·P is filled")
    }

    func testAlternate() {
        let tone = MarkTone(.alternate)
        XCTAssertEqual(zh.previewBadgeTitle(tone), "备选")
        XCTAssertTrue(tone.showsThumbnailBadge)
        XCTAssertEqual(tone.badgeGlyph, "star.fill")
        XCTAssertGreaterThanOrEqual(tone.thumbnailBorderWidth, 2.5)
        XCTAssertEqual(highlighted(for: .alternate), [false, true, false, false], "保留这张 is not filled on an alternate")
    }

    func testReject() {
        let tone = MarkTone(.reject)
        XCTAssertEqual(zh.previewBadgeTitle(tone), "淘汰")
        XCTAssertTrue(tone.showsThumbnailBadge)
        XCTAssertEqual(tone.badgeGlyph, "xmark")
        XCTAssertGreaterThanOrEqual(tone.thumbnailBorderWidth, 2.5)
        XCTAssertEqual(highlighted(for: .reject), [false, false, true, false])
    }

    func testUndecided() {
        let tone = MarkTone(nil)
        XCTAssertEqual(zh.previewBadgeTitle(tone), "未决定", "the large preview still says so")
        XCTAssertTrue(tone.showsPreviewBadge)
        XCTAssertFalse(tone.showsThumbnailBadge, "no badge on thumbnails")
        XCTAssertNil(tone.badgeGlyph)
        XCTAssertEqual(tone.thumbnailBorderWidth, 0)
        XCTAssertEqual(highlighted(for: nil), [false, false, false, true], "only 未定 / 未定·U is filled")
        XCTAssertGreaterThanOrEqual(MarkTone.thumbnailBadgeDiameter, 16)
    }
}
