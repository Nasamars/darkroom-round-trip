import Foundation
import XCTest
@testable import RoundTripKit

/// A real session on disk: an original in a photo folder, a published session
/// directory with a working copy and a manifest, all inside a temporary folder.
private struct ExportFixture {
    let base: URL
    let photoFolder: URL
    let source: URL
    let session: RoundTripSession
    let manifest: SessionManifest
    let workingCopy: URL
    let exportFolder: URL

    init(base: URL, requirements: String? = "肤色再暖一点\n  天空不要压暗  \n\n保留皮肤纹理") throws {
        self.base = base
        photoFolder = base.appendingPathComponent("Pictures/2026_11_02", isDirectory: true)
        exportFolder = base.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: photoFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
        source = photoFolder.appendingPathComponent("DSC0001.jpg")
        try Data("original bytes".utf8).write(to: source)

        let layout = RoundTripLayout(root: base.appendingPathComponent("AppSupport", isDirectory: true))
        session = RoundTripSession(
            layout: layout,
            persistencePath: source.path,
            sourceURL: source,
            sessionID: "20261112-063005_a1b2c3d4"
        )
        try FileManager.default.createDirectory(at: session.directory, withIntermediateDirectories: true)
        let name = session.workingCopyName(fileExtension: "jpg")
        workingCopy = session.workingCopyURL(named: name)
        try Data(repeating: 0xAB, count: 200_000).write(to: workingCopy)

        var manifest = SessionManifest(
            sessionID: session.sessionID,
            persistencePath: source.path,
            sourcePath: source.path,
            sourceFingerprint: try FileFingerprinter.fingerprint(of: source),
            workingCopyName: name,
            editorID: "preview",
            createdAt: Date(timeIntervalSince1970: 1_793_000_000),
            baseline: try FileFingerprinter.fingerprint(of: workingCopy),
            processingRequirements: requirements
        )
        manifest.editRevision = 2
        try SessionManifestStore.write(manifest, to: session.directory)
        self.manifest = manifest
    }

    var context: ExportContext { ExportContext(manifest: manifest, session: session) }

    func folderListing(_ url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }
}

final class ExportDestinationPolicyTests: XCTestCase {
    private var folder: TemporaryFolder!
    private var fixture: ExportFixture!

    override func setUpWithError() throws {
        folder = try TemporaryFolder("Policy")
        fixture = try ExportFixture(base: folder.url)
    }

    override func tearDownWithError() throws {
        folder.remove()
        folder = nil
        fixture = nil
    }

    func testOrdinaryFolderIsAllowed() {
        let destination = fixture.exportFolder.appendingPathComponent("DSC0001_edit.jpg")
        XCTAssertNoThrow(try ExportDestinationPolicy.validate(destination: destination, context: fixture.context).get())
    }

    func testTaskOutputIsRejected() {
        let taskRoot = folder.url.appendingPathComponent("精选_2026_11_02/任务_x", isDirectory: true)
        let context = ExportContext(manifest: fixture.manifest, session: fixture.session, taskRoot: taskRoot)

        let nested = taskRoot.appendingPathComponent("Output/Lightroom/v001/DSC0001_edit.jpg")
        XCTAssertEqual(validate(nested, context), .insideTaskOutput)
        XCTAssertEqual(validate(taskRoot.appendingPathComponent("Selection/RAW/x.jpg"), context), .insideTaskSelection)
        XCTAssertNil(validate(taskRoot.appendingPathComponent("Output2/x.jpg"), context))
        XCTAssertNil(validate(nested, fixture.context), "Without a task (form B) the Output rule does not apply")
    }

    func testOriginalPathIsRejected() {
        XCTAssertEqual(validate(fixture.source, fixture.context), .isOriginal)
        XCTAssertEqual(
            validate(fixture.photoFolder.appendingPathComponent("DSC0001_edit.jpg"), fixture.context),
            .insideOriginalFolder
        )
    }

    func testSessionWorkingDirectoryIsRejected() {
        XCTAssertEqual(validate(fixture.workingCopy, fixture.context), .insideSessionDirectory)
        XCTAssertEqual(
            validate(fixture.session.directory.appendingPathComponent("copy.jpg"), fixture.context),
            .insideSessionDirectory
        )
        let otherSession = fixture.session.layout.roundTripDirectory.appendingPathComponent("other/s/x.jpg")
        XCTAssertEqual(validate(otherSession, fixture.context), .insideRoundTripStorage)
    }

    func testSymlinkIntoOriginalFolderIsResolvedAndRejected() throws {
        let link = folder.url.appendingPathComponent("shortcut", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.photoFolder)

        XCTAssertEqual(validate(link.appendingPathComponent("DSC0001.jpg"), fixture.context), .isOriginal)
        XCTAssertEqual(validate(link.appendingPathComponent("new.jpg"), fixture.context), .insideOriginalFolder)
    }

    private func validate(_ url: URL, _ context: ExportContext) -> ExportRejection? {
        if case let .failure(rejection) = ExportDestinationPolicy.validate(destination: url, context: context) {
            return rejection
        }
        return nil
    }
}

final class ExportServiceTests: XCTestCase {
    private var folder: TemporaryFolder!
    private var fixture: ExportFixture!
    private let exportTime = Date(timeIntervalSince1970: 1_793_100_000)
    private let utc = TimeZone(identifier: "UTC")!

    override func setUpWithError() throws {
        folder = try TemporaryFolder("Export")
        fixture = try ExportFixture(base: folder.url)
    }

    override func tearDownWithError() throws {
        folder.remove()
        folder = nil
        fixture = nil
    }

    private func service(copier: ExportService.Copier? = nil) -> ExportService {
        let time = exportTime
        if let copier {
            return ExportService(copier: copier, clock: { time }, timeZone: utc)
        }
        return ExportService(clock: { time }, timeZone: utc)
    }

    func testSuccessfulExportMatchesWorkingCopyAndIsRecordedInManifest() throws {
        let destination = fixture.exportFolder.appendingPathComponent("DSC0001_edit.jpg")
        let sourceBefore = try Data(contentsOf: fixture.source)

        let result = try service().export(session: fixture.session, manifest: fixture.manifest, to: destination)

        XCTAssertEqual(try Data(contentsOf: destination), try Data(contentsOf: fixture.workingCopy))
        let workingHash = try FileFingerprinter.fingerprint(of: fixture.workingCopy).sha256
        XCTAssertEqual(result.record.fingerprint.sha256, workingHash)
        XCTAssertEqual(result.record.fingerprint, try FileFingerprinter.fingerprint(of: destination))
        XCTAssertEqual(result.record.exportedAt, exportTime)
        XCTAssertEqual(result.record.destinationPath, destination.path)
        XCTAssertEqual(result.record.revision, 2)

        let onDisk = try SessionManifestStore.read(from: fixture.session.directory)
        XCTAssertEqual(onDisk, result.manifest)
        XCTAssertEqual(onDisk.exports, [result.record])
        XCTAssertEqual(onDisk.exportDestination, destination.path)
        XCTAssertNil(onDisk.pendingExport)

        XCTAssertEqual(try fixture.folderListing(fixture.exportFolder), ["DSC0001_edit.jpg", "DSC0001_edit_处理要求.txt"])
        XCTAssertEqual(try Data(contentsOf: fixture.source), sourceBefore)
        XCTAssertEqual(try fixture.folderListing(fixture.photoFolder), ["DSC0001.jpg"])
    }

    func testRequirementsSheetIsWrittenWithKeyFields() throws {
        let destination = fixture.exportFolder.appendingPathComponent("DSC0001_edit.jpg")

        let result = try service().export(session: fixture.session, manifest: fixture.manifest, to: destination)

        let sheetURL = fixture.exportFolder.appendingPathComponent("DSC0001_edit_处理要求.txt")
        XCTAssertEqual(result.record.requirementsPath, sheetURL.path)
        let text = try String(contentsOf: sheetURL, encoding: .utf8)
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "处理要求")
        XCTAssertTrue(lines.contains("照片：DSC0001.jpg"))
        XCTAssertTrue(lines.contains("照片标识：\(fixture.source.path)"))
        XCTAssertTrue(lines.contains("会话：20261112-063005_a1b2c3d4"))
        XCTAssertTrue(lines.contains("编辑版：DSC0001_edit.jpg"))
        XCTAssertTrue(lines.contains("修改次数：2"))
        XCTAssertTrue(lines.contains("导出时间：2026-10-27 11:20:00 +00:00"))
        XCTAssertTrue(lines.contains("• 肤色再暖一点"))
        XCTAssertTrue(lines.contains("• 天空不要压暗"))
        XCTAssertTrue(lines.contains("• 保留皮肤纹理"))
        XCTAssertFalse(lines.contains("• "))
    }

    func testEmptyRequirementsAreStatedExplicitly() {
        var manifest = fixture.manifest
        manifest.processingRequirements = "  \n "

        let text = ProcessingRequirementsSheet.render(
            manifest: manifest, exportedFileName: "a.jpg", exportedAt: exportTime, timeZone: utc
        )

        XCTAssertTrue(text.contains(ProcessingRequirementsSheet.emptyRequirements))
        XCTAssertFalse(text.contains("•"))
    }

    func testCopyFailureLeavesNoHalfFinishedFiles() throws {
        let destination = fixture.exportFolder.appendingPathComponent("DSC0001_edit.jpg")
        struct DiskFull: Error {}
        let failing = service { _, partial in
            try Data("truncated".utf8).write(to: partial)
            throw DiskFull()
        }

        XCTAssertThrowsError(try failing.export(session: fixture.session, manifest: fixture.manifest, to: destination))

        XCTAssertEqual(try fixture.folderListing(fixture.exportFolder), [])
        let onDisk = try SessionManifestStore.read(from: fixture.session.directory)
        XCTAssertNil(onDisk.pendingExport)
        XCTAssertEqual(onDisk.exports, [])
        XCTAssertNil(onDisk.exportDestination)
    }

    func testContentMismatchIsRejectedAndLeavesNothing() throws {
        let destination = fixture.exportFolder.appendingPathComponent("DSC0001_edit.jpg")
        let corrupting = service { _, partial in
            try Data(repeating: 0x00, count: 200_000).write(to: partial)
        }

        XCTAssertThrowsError(try corrupting.export(session: fixture.session, manifest: fixture.manifest, to: destination)) {
            XCTAssertEqual($0 as? ExportError, .contentMismatch)
        }
        XCTAssertEqual(try fixture.folderListing(fixture.exportFolder), [])
        XCTAssertNil(try SessionManifestStore.read(from: fixture.session.directory).pendingExport)
    }

    func testRejectedDestinationWritesNothing() throws {
        let manifestBefore = try Data(contentsOf: fixture.session.manifestURL)
        let destination = fixture.photoFolder.appendingPathComponent("DSC0001_edit.jpg")

        XCTAssertThrowsError(try service().export(session: fixture.session, manifest: fixture.manifest, to: destination)) {
            XCTAssertEqual($0 as? ExportError, .rejected(.insideOriginalFolder))
        }
        XCTAssertEqual(try fixture.folderListing(fixture.photoFolder), ["DSC0001.jpg"])
        XCTAssertEqual(try Data(contentsOf: fixture.session.manifestURL), manifestBefore)
    }

    func testExistingDestinationIsNotOverwrittenWithoutConsent() throws {
        let destination = fixture.exportFolder.appendingPathComponent("DSC0001_edit.jpg")
        try Data("keep me".utf8).write(to: destination)

        XCTAssertThrowsError(try service().export(session: fixture.session, manifest: fixture.manifest, to: destination)) {
            XCTAssertEqual($0 as? ExportError, .destinationExists(destination.path))
        }
        XCTAssertEqual(try Data(contentsOf: destination), Data("keep me".utf8))
        XCTAssertEqual(try fixture.folderListing(fixture.exportFolder), ["DSC0001_edit.jpg"])

        let replaced = try service().export(
            session: fixture.session, manifest: fixture.manifest, to: destination, replaceExisting: true
        )
        XCTAssertEqual(try Data(contentsOf: destination), try Data(contentsOf: fixture.workingCopy))
        XCTAssertEqual(replaced.manifest.exports.count, 1)
    }

    func testManifestWithoutExportFieldsStillDecodes() throws {
        let data = try JSONEncoder().encode(fixture.manifest)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "exports")
        object.removeValue(forKey: "processingRequirements")

        let decoded = try JSONDecoder().decode(
            SessionManifest.self,
            from: JSONSerialization.data(withJSONObject: object)
        )

        XCTAssertEqual(decoded.exports, [])
        XCTAssertNil(decoded.processingRequirements)
    }
}
