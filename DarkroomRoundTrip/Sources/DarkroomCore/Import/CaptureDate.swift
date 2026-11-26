import Foundation
import ImageIO

/// When a photo was taken, plus the calendar day it belongs to.
///
/// `dayKey` ("yyyy-MM-dd") is the camera's local wall-clock day from EXIF, not a day
/// converted to the Mac's time zone, so a trip's evening shots never slip into the next day.
public struct CaptureTime: Equatable, Sendable, Comparable {
    public enum Source: String, Equatable, Sendable {
        case exifOriginal, tiffDateTime, fileModification
    }

    public let date: Date
    public let dayKey: String
    public let source: Source

    public init(date: Date, dayKey: String, source: Source) {
        self.date = date
        self.dayKey = dayKey
        self.source = source
    }

    public static func < (lhs: CaptureTime, rhs: CaptureTime) -> Bool { lhs.date < rhs.date }
}

/// Pure parsing of EXIF date strings ("yyyy:MM:dd HH:mm:ss", optional "+08:00" offset).
public enum CaptureDateParser {
    public static func parse(_ exif: String, offset: String? = nil, fallbackTimeZone: TimeZone,
                             source: CaptureTime.Source = .exifOriginal) -> CaptureTime? {
        let trimmed = exif.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == ":" }).map(String.init)
        guard parts.count == 6, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let hour = Int(parts[3]), let minute = Int(parts[4]), let second = Int(parts[5]),
              (1...9999).contains(year), (1...12).contains(month), (1...31).contains(day),
              (0...23).contains(hour), (0...59).contains(minute), (0...60).contains(second) else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = offset.flatMap(timeZone(fromOffset:)) ?? fallbackTimeZone
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard let date = calendar.date(from: components),
              calendar.component(.day, from: date) == day else { return nil } // rejects 2026:02:30
        return CaptureTime(date: date, dayKey: String(format: "%04d-%02d-%02d", year, month, day), source: source)
    }

    /// "+08:00" / "-05:30" / "Z" → time zone.
    public static func timeZone(fromOffset offset: String) -> TimeZone? {
        let value = offset.trimmingCharacters(in: .whitespaces)
        if value == "Z" { return TimeZone(secondsFromGMT: 0) }
        guard value.count == 6, let sign = value.first, sign == "+" || sign == "-",
              let hours = Int(value.dropFirst().prefix(2)), let minutes = Int(value.suffix(2)),
              value[value.index(value.startIndex, offsetBy: 3)] == ":", hours <= 14, minutes < 60 else { return nil }
        let seconds = (hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)
        return TimeZone(secondsFromGMT: seconds)
    }
}

/// Reads the capture time from ImageIO properties: EXIF DateTimeOriginal, then TIFF
/// DateTime, then the file's modification date (day in `timeZone`).
public enum CaptureDateReader {
    public static func read(properties: [CFString: Any]?, fileURL: URL, timeZone: TimeZone) -> CaptureTime {
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        if let original = exif?[kCGImagePropertyExifDateTimeOriginal] as? String,
           let parsed = CaptureDateParser.parse(original, offset: exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String,
                                               fallbackTimeZone: timeZone) {
            return parsed
        }
        let tiff = properties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        if let dateTime = tiff?[kCGImagePropertyTIFFDateTime] as? String,
           let parsed = CaptureDateParser.parse(dateTime, fallbackTimeZone: timeZone, source: .tiffDateTime) {
            return parsed
        }
        let modified = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        return CaptureTime(date: modified, dayKey: dayKey(of: modified, in: timeZone), source: .fileModification)
    }

    public static func dayKey(of date: Date, in timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
