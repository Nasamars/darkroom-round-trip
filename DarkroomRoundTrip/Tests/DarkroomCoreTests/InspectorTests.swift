import CoreGraphics
import Foundation
import ImageIO
import RoundTripKit
import UniformTypeIdentifiers
import XCTest
@testable import DarkroomCore

/// Step 29: presentation helpers of the right-hand inspector. The requirement logic itself
/// is the one from step 25 and is tested in `RequirementTests`.
final class InspectorPresentationTests: XCTestCase {
    func testShapeFollowsTheEXIFOrientation() throws {
        XCTAssertEqual(PhotoShape.shape(width: 6000, height: 4000, exifOrientation: 1), .landscape)
        XCTAssertEqual(PhotoShape.shape(width: 6000, height: 4000, exifOrientation: 6), .portrait)
        XCTAssertEqual(PhotoShape.shape(width: 4000, height: 6000, exifOrientation: 8), .landscape)
        XCTAssertEqual(PhotoShape.shape(width: 100, height: 100, exifOrientation: 5), .square)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("inspector-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try XCTUnwrap(CGContext(data: nil, width: 120, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertEqual(PhotoShape.of(url), .portrait)
        XCTAssertNil(PhotoShape.of(URL(fileURLWithPath: "/nope.jpg")))
        XCTAssertEqual(StatusStrings(bundle: try lprojBundle("zh-Hans")).shapeTitle(.portrait), "竖拍")
    }

    func testEverySuggestionHasAToneAndAnIcon() {
        XCTAssertEqual(RequirementSuggestionKind.allCases.filter { $0.tone == .action },
                       [.evenSkinTone, .gentleSkinSmoothing, .recoverHighlights, .straighten])
        XCTAssertEqual(RequirementSuggestionKind.allCases.filter { $0.tone == .fine }, [.highlightsFine, .horizonLevel])
        XCTAssertEqual(RequirementSuggestionKind.allCases.filter { $0.tone == .attention }, [.checkHorizonManually, .looksSoft])
        XCTAssertTrue(RequirementSuggestionKind.allCases.allSatisfy { !$0.symbolName.isEmpty })
    }

    func testScreeningRowsAndStyleDescriptions() throws {
        let zh = StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc)
        let capture = CaptureTime(date: verifiedAt, dayKey: "2026-10-26", source: .exifOriginal)
        let face = CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1)
        let analysis = PhotoAnalysis(url: URL(fileURLWithPath: "/p/a.jpg"), capture: capture, faceBoxes: [face, face, face],
                                     label: .people, feature: nil,
                                     metrics: PhotoMetrics(sharpness: 0.0247, highlightClipping: 0.031, horizonTilt: -1.25))
        XCTAssertEqual(zh.screeningRows(analysis).map { "\($0.label)=\($0.value)" },
                       ["人物=3 人", "清晰度=89%", "高光占比=3.1 %", "水平倾斜=-1.2°"])
        let bare = PhotoAnalysis(url: analysis.url, capture: capture, faceBoxes: [], label: nil, feature: nil)
        XCTAssertEqual(zh.screeningRows(bare).map(\.value), ["未检测到"], "no metrics: only the people row")
        XCTAssertEqual(zh.screeningRows(nil), [])
        XCTAssertEqual(zh.inspectorDateLine(analysis), "2026-10-26 07:33")
        XCTAssertEqual(zh.styleDescription(.leica), "自然暖肤色、柔和微对比、保留环境氛围与轻微颗粒。")
        XCTAssertEqual(zh.styleDescription(.zeiss), "通透中性、层次清晰、细节扎实、色彩克制。")
        XCTAssertEqual(zh.text("Post-processing suggestions"), "后期建议")
        XCTAssertEqual(zh.text("Saved automatically"), "自动保存")
    }
}

@MainActor
final class InspectorViewModelTests: XCTestCase {
    private struct OneImporter: PhotoImporting {
        func importPhotos(_ urls: [URL]) -> ImportResult {
            let analyses = urls.map { url in
                PhotoAnalysis(url: url, capture: CaptureTime(date: verifiedAt, dayKey: "2026-10-26", source: .exifOriginal),
                              faceBoxes: [], label: url.lastPathComponent == "p.jpg" ? .people : .landscape, feature: nil)
            }
            return ImportResult(days: PhotoGrouping.build(analyses), analyses: Dictionary(uniqueKeysWithValues: analyses.map { ($0.url, $0) }))
        }
    }

    func testStyleButtonsKeepTheCategoryDefaultAndTheMergedRequirement() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("DarkroomInspector-\(UUID().uuidString)", isDirectory: true)
        defer { removeTree(base) }
        let photos = base.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for name in ["p.jpg", "s.jpg"] { try Data(name.utf8).write(to: photos.appendingPathComponent(name)) }
        let vm = DarkroomViewModel(service: FakeCheckout(result: .failure(Failure(errorDescription: "unused"))),
                                   strings: StatusStrings(bundle: try lprojBundle("zh-Hans"), timeZone: utc),
                                   importer: OneImporter(),
                                   requirementStore: PhotoRequirementStore(appRoot: base.appendingPathComponent("AppSupport")))
        await vm.open(folder: photos)
        await vm.waitForImport()
        let people = try XCTUnwrap(vm.images.first { $0.lastPathComponent == "p.jpg" })
        vm.selection = people
        XCTAssertEqual(vm.analysis(of: people)?.label, .people)
        XCTAssertEqual(vm.finalRequirement(of: people).style, .leica)

        vm.chooseStyle(.zeiss)
        XCTAssertEqual(vm.requirement(of: people).style, .zeiss, "the other style is a manual choice")
        XCTAssertFalse(vm.finalRequirement(of: people).styleIsDefault)
        vm.chooseStyle(.leica)
        XCTAssertNil(vm.requirement(of: people).style, "the category's own style puts it back on the default")
        XCTAssertTrue(vm.finalRequirement(of: people).styleIsDefault)
        XCTAssertEqual(vm.finalRequirement(of: people).text,
                       FinalRequirement.resolve(label: .people, suggestions: vm.requirementSuggestions(of: people),
                                                requirement: PhotoRequirement()).text, "same merged text as step 25")
        await vm.waitForPendingTaskStateSaves()
    }
}
