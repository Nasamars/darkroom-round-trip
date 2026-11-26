import Foundation

/// On-disk layout of all round-trip sessions under an injectable root.
///
/// ```text
/// <root>/RoundTrip/
/// └── <stem>-<sha256(persistencePath) first 12 hex>/   one folder per source photo
///     ├── .building_<sessionID>/                        staging, swept at launch
///     └── <sessionID>/                                  published session
///         ├── .roundtrip-session.json
///         └── <stem>_edit.<ext>
/// ```
public struct RoundTripLayout: Equatable, Sendable {
    public static let directoryName = "RoundTrip"
    public static let stagingPrefix = ".building_"
    public static let maxStemLength = 60

    /// Injectable root, for example `~/Library/Application Support/<App>` or a temp folder.
    public let root: URL

    public init(root: URL) {
        self.root = root.standardizedFileURL
    }

    public var roundTripDirectory: URL {
        root.appendingPathComponent(Self.directoryName, isDirectory: true)
    }

    public func photoDirectory(persistencePath: String, sourceFilename: String) -> URL {
        let stem = Self.sanitizedStem(sourceFilename)
        let folder = "\(stem)-\(Self.keyHash(persistencePath))"
        return roundTripDirectory.appendingPathComponent(folder, isDirectory: true)
    }

    /// Lowercase hex, first 12 characters of SHA-256 of the session key.
    public static func keyHash(_ persistencePath: String) -> String {
        String(FileFingerprinter.sha256Hex(Data(persistencePath.utf8)).prefix(12))
    }

    /// Filename without extension; `/`, `:` and control characters removed; at most 60 characters.
    public static func sanitizedStem(_ filename: String) -> String {
        let stem = (filename as NSString).deletingPathExtension
        let cleaned = stem.unicodeScalars.filter { scalar in
            scalar != "/" && scalar != ":" && !CharacterSet.controlCharacters.contains(scalar)
        }
        let result = String(String.UnicodeScalarView(cleaned))
            .trimmingCharacters(in: .whitespaces)
        let truncated = String(result.prefix(maxStemLength))
        return truncated.isEmpty ? "photo" : truncated
    }

    /// `yyyyMMdd-HHmmss_<8 hex>`, timestamp in UTC so IDs do not depend on time zone or DST.
    public static func makeSessionID(date: Date, suffix: String) -> String {
        "\(sessionTimestampFormatter.string(from: date))_\(suffix)"
    }

    public static func randomSuffix() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
    }

    private static let sessionTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()
}

/// Addresses of one round-trip session. Pure value: computing it touches no files.
public struct RoundTripSession: Equatable, Sendable, Identifiable {
    public let layout: RoundTripLayout
    /// Host-supplied session key. In form B this is the standardized source path.
    public let persistencePath: String
    public let sourceURL: URL
    public let sessionID: String

    public var id: String { sessionID }

    public init(layout: RoundTripLayout, persistencePath: String, sourceURL: URL, sessionID: String) {
        self.layout = layout
        self.persistencePath = persistencePath
        self.sourceURL = sourceURL.standardizedFileURL
        self.sessionID = sessionID
    }

    public var photoDirectory: URL {
        layout.photoDirectory(persistencePath: persistencePath, sourceFilename: sourceURL.lastPathComponent)
    }

    public var directory: URL {
        photoDirectory.appendingPathComponent(sessionID, isDirectory: true)
    }

    public var stagingDirectory: URL {
        photoDirectory.appendingPathComponent(RoundTripLayout.stagingPrefix + sessionID, isDirectory: true)
    }

    public var manifestURL: URL {
        directory.appendingPathComponent(SessionManifest.fileName)
    }

    /// `<stem>_edit.<ext>`; `ext` is the working copy's extension (for example `tif` for RAW).
    public func workingCopyName(fileExtension: String) -> String {
        let stem = RoundTripLayout.sanitizedStem(sourceURL.lastPathComponent)
        return fileExtension.isEmpty ? "\(stem)_edit" : "\(stem)_edit.\(fileExtension)"
    }

    public func workingCopyURL(named name: String) -> URL {
        directory.appendingPathComponent(name)
    }
}
